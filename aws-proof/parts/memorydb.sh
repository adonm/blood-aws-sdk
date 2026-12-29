#!/bin/sh
# Part `memorydb` of the proof on AWS itself, read by aws-proof/run.sh: a token of
# aws.tokens.memorydb, taken by Amazon MemoryDB as the password of a user that signs in
# with IAM.
#
# A MemoryDB cluster has no public endpoint: it is reached from inside its VPC. So the
# token is made on the machine of the run, and a function of AWS Lambda inside the VPC
# (aws-proof/redis_probe.py, Python, nothing of blood-aws) signs in with it. The run makes,
# in the default VPC: a user and an access control list, a subnet group of one subnet, a
# security group that lets its own members in, a cluster of one node (db.t4g.small) and the
# function.
# https://docs.aws.amazon.com/memorydb/latest/devguide/auth-iam.html
#
# It is the slowest part: a cluster takes a quarter of an hour to make and as long to
# delete, and Lambda holds the network interface of the function for up to half an hour
# after it, before which the security group cannot be deleted. Off unless it is asked for.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

CLUSTER=$NAME
PROBE=$NAME-probe
WORK=$OUT/memorydb
mkdir -p "$WORK"
build_programs tokens

cluster() {
  vpc=$(aws ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text)
  [ "$vpc" != None ] || {
    echo "$NO_DEFAULT_VPC" >&2
    return 1
  }
  # MemoryDB is not in every availability zone: the first subnet it takes is the one.
  subnet=''
  for candidate in $(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$vpc" --query 'Subnets[].SubnetId' --output text); do
    if aws memorydb create-subnet-group --subnet-group-name "$CLUSTER" --subnet-ids "$candidate" --query SubnetGroup.Name --output text; then
      subnet=$candidate
      break
    fi
  done
  [ -n "$subnet" ] || {
    echo "MemoryDB took no subnet of the default VPC" >&2
    return 1
  }
  group=$(aws ec2 create-security-group --group-name "$NAME-memorydb" --description "The cluster of the blood-aws proof" --vpc-id "$vpc" \
    --tag-specifications "ResourceType=security-group,Tags=[{Key=$PREFIX,Value=true},{Key=Name,Value=$NAME-memorydb}]" --query GroupId --output text)
  aws ec2 authorize-security-group-ingress --group-id "$group" --protocol tcp --port 6379 --source-group "$group" --query Return --output text
  echo "$subnet" >"$STATE/memorydb-subnet"
  echo "$group" >"$STATE/memorydb-group"

  aws memorydb create-user --user-name "$CLUSTER" --authentication-mode Type=iam --access-string 'on ~* +@all' --query User.Status --output text
  until_says 120 5 active aws memorydb describe-users --user-name "$CLUSTER" --query 'Users[0].Status' --output text
  aws memorydb create-acl --acl-name "$CLUSTER" --user-names "$CLUSTER" --query ACL.Status --output text
  until_says 300 5 active aws memorydb describe-acls --acl-name "$CLUSTER" --query 'ACLs[0].Status' --output text
  aws memorydb create-cluster --cluster-name "$CLUSTER" --engine valkey --node-type db.t4g.small \
    --num-shards 1 --num-replicas-per-shard 0 --acl-name "$CLUSTER" --subnet-group-name "$CLUSTER" \
    --security-group-ids "$group" --tls-enabled --snapshot-retention-limit 0 --query Cluster.Status --output text
  until_says 2400 30 available aws memorydb describe-clusters --cluster-name "$CLUSTER" --query 'Clusters[0].Status' --output text
  aws memorydb describe-clusters --cluster-name "$CLUSTER" --query 'Clusters[0].ClusterEndpoint.Address' --output text >"$STATE/memorydb-host"
  echo "the cluster answers at $(cat "$STATE/memorydb-host"), inside the VPC"
}

probe() {
  mkdir -p "$WORK/zip"
  cp "$ROOT/aws-proof/redis_probe.py" "$WORK/zip/redis_probe.py"
  chmod 644 "$WORK/zip/redis_probe.py"
  (cd "$WORK/zip" && zip -q -X ../probe.zip redis_probe.py)
  aws logs create-log-group --log-group-name "/aws/lambda/$PROBE"
  aws logs put-retention-policy --log-group-name "/aws/lambda/$PROBE" --retention-in-days 1
  aws lambda create-function --function-name "$PROBE" --runtime python3.13 --handler redis_probe.handler \
    --role "$(function_role)" --zip-file "fileb://$WORK/probe.zip" --timeout 30 --memory-size 128 \
    --vpc-config "SubnetIds=$(cat "$STATE/memorydb-subnet"),SecurityGroupIds=$(cat "$STATE/memorydb-group")" \
    --query State --output text
  function_ready "$PROBE"
}

# asked_with TOKEN_FILE: the function signs in with the token of the file; its answer is
# in $WORK/answer.json.
asked_with() {
  jq -n --arg host "$(cat "$STATE/memorydb-host")" --arg user "$CLUSTER" --rawfile token "$1" \
    '{host: $host, port: 6379, user: $user, token: ($token | rtrimstr("\n"))}' >"$WORK/payload.json"
  aws lambda invoke --function-name "$PROBE" --cli-binary-format raw-in-base64-out --payload "file://$WORK/payload.json" "$WORK/answer.json" >/dev/null
  rm -f "$WORK/payload.json"
  cat "$WORK/answer.json"
  echo
}

sign_in_once() {
  "$BIN/proof-tokens" memorydb "$CLUSTER" "$CLUSTER" >"$WORK/token"
  asked_with "$WORK/token"
  [ "$(jq -r .ok "$WORK/answer.json")" = true ]
}

sign_in() {
  retry 6 20 sign_in_once
}

refused() {
  "$BIN/proof-tokens" memorydb "$CLUSTER" "$CLUSTER" | sed -e 's/[^0]$/0/' -e t -e 's/0$/1/' >"$WORK/token.changed"
  asked_with "$WORK/token.changed"
  rm -f "$WORK/token" "$WORK/token.changed"
  [ "$(jq -r .ok "$WORK/answer.json")" = false ]
  jq -er '.auth | startswith("-")' "$WORK/answer.json" >/dev/null
}

# The cluster stands in the default VPC of the region. Where there is none, the first
# check says so, and how one is made: the part makes no network.
if without_default_vpc; then
  refuse "a user that signs in with IAM, its access control list, and a cluster of one node" "$NO_DEFAULT_VPC"
else
  check "a user that signs in with IAM, its access control list, and a cluster of one node" cluster
fi
if [ -s "$STATE/memorydb-host" ]; then
  check "a function inside the VPC, to sign in from" probe
  check "the token signs the user in: AUTH, then PING" sign_in
  check "a token that was changed is refused" refused
else
  skip "the token signs the user in: AUTH, then PING" "there is no cluster"
  skip "a token that was changed is refused" "there is no cluster"
fi
