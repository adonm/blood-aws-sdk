#!/bin/sh
# Part `rds` of the proof on AWS itself, read by aws-proof/run.sh: a token of
# aws.tokens.rds, taken by Amazon RDS as the password of a database user.
#
# The run makes the smallest PostgreSQL instance RDS has (db.t4g.micro, 20 GB), in the
# default VPC and with a public address, behind a security group that lets in the address
# of this machine alone. With the password of the instance, which is made here and never
# leaves this machine, it makes the database user blood_aws_proof, which signs in with IAM
# (`GRANT rds_iam`). Then psql signs in as that user with the token for a password, over
# TLS that is verified against the certificates of RDS, and has to be refused with a token
# that was changed.
# https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.IAMDBAuth.DBAccounts.html
#
# An instance takes five to ten minutes to make and as long to delete.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

DB=$NAME-pg
DB_USER=blood_aws_proof
WORK=$OUT/rds
mkdir -p "$WORK"
build_programs tokens

instance() {
  command -v psql >/dev/null 2>&1 || {
    echo "no psql command" >&2
    return 1
  }
  vpc=$(aws ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text)
  [ "$vpc" != None ] || {
    echo "$NO_DEFAULT_VPC" >&2
    return 1
  }
  here=$(curl --silent --show-error --fail --max-time 20 https://checkip.amazonaws.com)
  group=$(aws ec2 create-security-group --group-name "$NAME-rds" --description "The database of the blood-aws proof" --vpc-id "$vpc" \
    --tag-specifications "ResourceType=security-group,Tags=[{Key=$PREFIX,Value=true},{Key=Name,Value=$NAME-rds}]" --query GroupId --output text)
  aws ec2 authorize-security-group-ingress --group-id "$group" --protocol tcp --port 5432 --cidr "$here/32" --query Return --output text
  openssl rand -hex 20 >"$WORK/password"
  jq -n --arg id "$DB" --arg group "$group" --rawfile password "$WORK/password" '{
      DBInstanceIdentifier: $id,
      Engine: "postgres",
      DBInstanceClass: "db.t4g.micro",
      AllocatedStorage: 20,
      MasterUsername: "proofadmin",
      MasterUserPassword: ($password | rtrimstr("\n")),
      VpcSecurityGroupIds: [$group],
      PubliclyAccessible: true,
      EnableIAMDatabaseAuthentication: true,
      BackupRetentionPeriod: 0,
      MultiAZ: false,
      DeletionProtection: false
    }' >"$WORK/instance.json"
  aws rds create-db-instance --cli-input-json "file://$WORK/instance.json" --query DBInstance.DBInstanceStatus --output text
  rm -f "$WORK/instance.json"
  # The waiter of the AWS CLI asks every 30 seconds, 60 times.
  aws rds wait db-instance-available --db-instance-identifier "$DB"
  aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].Endpoint.Address' --output text >"$STATE/rds-host"
  curl --silent --show-error --fail --max-time 60 --output "$WORK/rds-ca.pem" https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
  echo "the instance answers at $(cat "$STATE/rds-host")"
}

# as_user USER SQL: psql over verified TLS, with the password of PGPASSWORD.
as_user() {
  psql "host=$(cat "$STATE/rds-host") port=5432 dbname=postgres user=$1 sslmode=verify-full sslrootcert=$WORK/rds-ca.pem connect_timeout=20" \
    --no-psqlrc --tuples-only --no-align --set ON_ERROR_STOP=1 --command "$2"
}

database_user() {
  PGPASSWORD=$(cat "$WORK/password") retry 6 10 as_user proofadmin "CREATE USER $DB_USER; GRANT rds_iam TO $DB_USER;"
}

sign_in() {
  # The token is made anew for each try: what lets the role connect holds after a moment.
  retry 6 15 sign_in_once
}

sign_in_once() {
  token=$("$BIN/proof-tokens" rds "$(cat "$STATE/rds-host")" 5432 "$DB_USER")
  who=$(PGPASSWORD=$token as_user "$DB_USER" 'select current_user')
  echo "signed in as $who"
  [ "$who" = "$DB_USER" ]
}

refused() {
  token=$("$BIN/proof-tokens" rds "$(cat "$STATE/rds-host")" 5432 "$DB_USER" | sed 's/.$//')
  if PGPASSWORD=${token}0 as_user "$DB_USER" 'select current_user' >"$WORK/refused.out" 2>&1 &&
    PGPASSWORD=${token}1 as_user "$DB_USER" 'select current_user' >"$WORK/refused.out" 2>&1; then
    echo "the database took a token that was changed" >&2
    return 1
  fi
  cat "$WORK/refused.out"
  grep -q 'PAM authentication failed' "$WORK/refused.out"
}

# The instance stands in the default VPC of the region. Where there is none, the first
# check says so, and how one is made: the part makes no network.
if without_default_vpc; then
  refuse "a PostgreSQL instance with IAM authentication" "$NO_DEFAULT_VPC"
else
  check "a PostgreSQL instance with IAM authentication" instance
fi
if [ -s "$STATE/rds-host" ]; then
  check "a database user that signs in with IAM" database_user
  check "the token signs the user in, over verified TLS" sign_in
  check "a token that was changed is refused" refused
else
  skip "the token signs the user in, over verified TLS" "there is no instance"
fi
rm -f "$WORK/password"
