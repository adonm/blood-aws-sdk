#!/bin/sh
# Part `credentials` of the proof on AWS itself, read by aws-proof/run.sh: every way a
# program of this library comes to its credentials, each answered by AWS.
#
# The library resolves credentials with the default chain of the AWS Common Runtime
# (aws.crt.Live): the environment, a profile of the shared files, a web identity token,
# the container endpoint, the instance metadata service, in that order, the first that
# answers. Each check below leaves the chain one way to go, runs `proof.creds.main --
# identity`, and holds the ARN STS answers with against the one that way has to give:
#
#   - the keys of the environment, with their session token;
#   - a profile with keys, in the shared credentials file and in the config file, named by
#     AWS_PROFILE and as `default`;
#   - a profile with `role_arn` and `source_profile`, an external id and a session name;
#     a second role assumed from the first, three profiles deep; a profile with the wrong
#     external id, which has to give no credentials;
#   - a profile with `credential_process`, whose process is this program again, printing
#     what it got from STS AssumeRole;
#   - a web identity token of GitHub, by the variables of the environment and by a profile
#     with `web_identity_token_file`;
#   - the container endpoint, in a build of AWS CodeBuild, which names it in
#     AWS_CONTAINER_CREDENTIALS_RELATIVE_URI; and a profile there with
#     `credential_source = EcsContainer`;
#   - the instance metadata service, on an EC2 instance that takes requests with a token
#     alone (IMDSv2) and lets the token travel one hop; and a profile there with
#     `credential_source = Ec2InstanceMetadata`.
#
# And of STS itself: session tags, by a role that only a tagged session may assume; the
# duration asked for; the refusals (a wrong external id, a duration the role does not
# allow, GetSessionToken asked by a session); the endpoint of the region and the one of
# old; a refusal of Amazon EC2 decoded by DecodeAuthorizationMessage; a clock that is
# wrong, which the library corrects by the answer of the service.
#
# What it does not do. Nobody signs in during a run, so a profile of IAM Identity Center
# or of `aws login` is not here (docs/guide/credentials.md says what was held against
# what). A function on AWS Lambda is not here either: the part `app` has functions that
# are linked to the CRT and call AWS with the credentials of their execution role. The
# quarter of an hour it takes to see the chain renew credentials, and credentials end, is
# the part `refresh`.
#
# The roles it assumes are made by the stack of aws-proof/role.yaml, like every role of
# the proof: blood-aws-proof-chain (trusts the role of the workflow, the role of the
# build and the role of the instance, each with the external id), blood-aws-proof-chain2
# (trusts the first), blood-aws-proof-tagged (trusts a session of the first that has the
# tag), blood-aws-proof-build and blood-aws-proof-instance. None of them may do anything
# but assume the next and ask who it is.
#
# The EC2 instance is given no credentials for Amazon S3: the program it runs is read
# through a URL this library presigned, and what it printed comes back through another.
# Both are good for a quarter of an hour and are in the user data of the instance, which
# whoever may describe instances in the account can read; the bucket is deleted with the
# run. The instance has no key pair and its security group lets nothing in. It shuts
# itself down, which terminates it, and is terminated by the check besides.
#
# Without a default VPC in the region the check of the instance is left out, and says how
# one is made (`aws ec2 create-default-vpc`): the part makes no network of its own.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

# The part `refresh` reads this file too, and runs its last section alone.
CREDS_ONLY=${CREDS_ONLY:-all}

WORK=$OUT/credentials
BUCKET=$NAME-creds
PROJECT=$NAME-build
BUILD_LOGS=$NAME-build
INSTANCE=$NAME-instance
# What the trust policy of blood-aws-proof-chain asks for. It is no secret: it is in the
# template, and it stands for the id a third party would be told.
EXTERNAL_ID=$PREFIX-external
# The program is linked on the runner, Ubuntu 24.04, and asks for the glibc of it (2.38 at
# least, in the fourth run): the image of a build has to be Ubuntu 24.04 as well, which AWS
# lists as standard:8.0. standard:7.0 is Ubuntu 22.04, glibc 2.35, and the program did not
# start there. https://docs.aws.amazon.com/codebuild/latest/userguide/ec2-compute-images.html
BUILD_IMAGE=${PROOF_BUILD_IMAGE:-aws/codebuild/standard:8.0}
INSTANCE_TYPE=t3.nano
AMI_PARAMETER=/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id
mkdir -p "$WORK"
build_programs creds

CHAIN=arn:aws:iam::$(account):role/$PREFIX-chain
CHAIN2=arn:aws:iam::$(account):role/$PREFIX-chain2
TAGGED=arn:aws:iam::$(account):role/$PREFIX-tagged

# The keys the part itself runs with have to be in the environment: they are written into
# the shared credentials file of the run, as the profile `base`. The workflow puts them
# there; a run by hand with a profile takes them from the AWS CLI.
if [ -z "${AWS_ACCESS_KEY_ID:-}" ]; then
  eval "$(aws configure export-credentials --format env)"
fi
[ -n "${AWS_ACCESS_KEY_ID:-}" ] || die "no credentials in the environment, and the AWS CLI exports none"

# Who the part runs as, without the account: `assumed-role/blood-aws-proof/SESSION` in the
# workflow. What the chain has to answer when it takes the keys of the environment.
ME=$(aws sts get-caller-identity --query Arn --output text | sed 's/^arn:[a-z-]*:[a-z]*::[0-9]*://')
[ -n "$ME" ] || die "STS does not say who the credentials are"

# files: the shared files of the run. They hold keys, and are in $WORK, of which nothing
# is kept.
files() {
  {
    echo "[base]"
    echo "aws_access_key_id = $AWS_ACCESS_KEY_ID"
    echo "aws_secret_access_key = $AWS_SECRET_ACCESS_KEY"
    if [ -n "${AWS_SESSION_TOKEN:-}" ]; then
      echo "aws_session_token = $AWS_SESSION_TOKEN"
    fi
  } >"$WORK/credentials"
  # The same keys as the profile `default`, in a file of its own.
  sed 's/^\[base\]$/[default]/' "$WORK/credentials" >"$WORK/credentials-default"
  {
    echo "[profile base]"
    echo "region = $AWS_REGION"
    echo
    echo "[profile in-config]"
    sed -n '2,$p' "$WORK/credentials"
    echo
    echo "[profile chain]"
    echo "role_arn = $CHAIN"
    echo "source_profile = base"
    echo "external_id = $EXTERNAL_ID"
    echo "role_session_name = $PREFIX-profile"
    echo
    echo "[profile third]"
    echo "role_arn = $CHAIN2"
    echo "source_profile = chain"
    echo "role_session_name = $PREFIX-third"
    echo
    echo "[profile wrong-id]"
    echo "role_arn = $CHAIN"
    echo "source_profile = base"
    echo "external_id = not-the-external-id"
    echo "role_session_name = $PREFIX-wrong-id"
    echo
    echo "[profile from-environment]"
    echo "role_arn = $CHAIN"
    echo "credential_source = Environment"
    echo "external_id = $EXTERNAL_ID"
    echo "role_session_name = $PREFIX-from-environment"
    echo
    # The process is this program, which asks STS with the keys of the profile `base`:
    # it inherits the two files, and is told the profile.
    echo "[profile process]"
    echo "credential_process = env AWS_PROFILE=base $BIN/proof-creds process $CHAIN $PREFIX-process $EXTERNAL_ID"
    if [ -n "${PROOF_WEB_IDENTITY_TOKEN_FILE:-}" ] && [ -n "${PROOF_ROLE_ARN:-}" ]; then
      echo
      echo "[profile web]"
      echo "role_arn = $PROOF_ROLE_ARN"
      echo "web_identity_token_file = $PROOF_WEB_IDENTITY_TOKEN_FILE"
      echo "role_session_name = $PREFIX-web-profile"
    fi
  } >"$WORK/config"
  # A config file whose one profile has a region and nothing else.
  printf '[default]\nregion = %s\n' "$AWS_REGION" >"$WORK/config-region"
  echo "wrote the shared files of the run: $(grep -c '^\[' "$WORK/config") profiles in the config file, 1 in each credentials file"
}

# bare COMMAND...: the command with nothing of AWS in its environment but the region and
# what follows `bare` as NAME=VALUE: no key, no profile, no token file, no container
# endpoint, and no instance metadata service, which a runner of GitHub does not have.
bare() {
  env -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY -u AWS_SESSION_TOKEN -u AWS_PROFILE -u AWS_DEFAULT_PROFILE \
    -u AWS_WEB_IDENTITY_TOKEN_FILE -u AWS_ROLE_ARN -u AWS_ROLE_SESSION_NAME -u AWS_ACCOUNT_ID \
    -u AWS_CONTAINER_CREDENTIALS_RELATIVE_URI -u AWS_CONTAINER_CREDENTIALS_FULL_URI -u AWS_CONTAINER_AUTHORIZATION_TOKEN \
    AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE="$WORK/config" AWS_SHARED_CREDENTIALS_FILE="$WORK/credentials" \
    "$@"
}

# by_profile PROFILE IN_ARN: the default chain with that profile and no key in the
# environment.
by_profile() {
  bare AWS_PROFILE="$1" PROOF_EXPECT_IN_ARN="$2" "$BIN/proof-creds" identity
}

by_default_profile() {
  bare AWS_SHARED_CREDENTIALS_FILE="$WORK/credentials-default" PROOF_EXPECT_IN_ARN="$ME" "$BIN/proof-creds" identity
}

web_by_environment() {
  bare AWS_WEB_IDENTITY_TOKEN_FILE="$PROOF_WEB_IDENTITY_TOKEN_FILE" AWS_ROLE_ARN="$PROOF_ROLE_ARN" \
    AWS_ROLE_SESSION_NAME="$PREFIX-web-environment" AWS_CONFIG_FILE="$WORK/none" AWS_SHARED_CREDENTIALS_FILE="$WORK/none" \
    PROOF_EXPECT_IN_ARN="assumed-role/$PREFIX/$PREFIX-web-environment" PROOF_EXPECT_KEY=ASIA "$BIN/proof-creds" identity
}

# fails_as CODE COMMAND...: the command has to end with a status that is not 0, and say
# CODE.
fails_as() {
  fails_code=$1
  shift
  fails_status=0
  "$@" >"$WORK/fails.out" 2>&1 || fails_status=$?
  cat "$WORK/fails.out"
  if [ "$fails_status" -eq 0 ]; then
    echo "it was to fail as $fails_code, and ended with the status 0" >&2
    return 1
  fi
  grep -q "$fails_code" "$WORK/fails.out" || {
    echo "it failed, and not as $fails_code" >&2
    return 1
  }
  echo "it failed as $fails_code, as it has to"
}

wrong_external_id() {
  # The chain finds the profile, asks STS, and is refused: there are no credentials, and
  # the program is told so by the code the guide names. Nothing is looked for further.
  fails_as "credentials error NoCredentials" by_profile wrong-id "assumed-role/$PREFIX-chain/"
}

environment_first() {
  # The keys of the environment, and a profile that would give another role: the chain
  # stops at the environment, as the chains of the AWS SDKs do. So a profile with
  # `credential_source = Environment` cannot be reached by AWS_PROFILE while the keys it
  # names are there, and without them it has nothing to assume the role with.
  env AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE="$WORK/config" AWS_SHARED_CREDENTIALS_FILE="$WORK/credentials" \
    AWS_PROFILE=from-environment PROOF_EXPECT_IN_ARN="$ME" "$BIN/proof-creds" identity
}

named_from_environment() {
  # The same profile, named by the program (aws.crt.Options.profile, which the program
  # takes from PROOF_PROFILE): it is asked before the keys of the environment, and
  # assumes its role with them. AWS_PROFILE names another profile, which is not read.
  env AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE="$WORK/config" AWS_SHARED_CREDENTIALS_FILE="$WORK/credentials" \
    AWS_PROFILE=base PROOF_PROFILE=from-environment \
    PROOF_EXPECT_IN_ARN="assumed-role/$PREFIX-chain/$PREFIX-from-environment" PROOF_EXPECT_KEY=ASIA "$BIN/proof-creds" identity
}

named_before_environment() {
  # A profile the program names comes before the keys of the environment, whatever it
  # holds: here a role over a source profile, with the keys of the caller in the
  # environment too.
  env AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE="$WORK/config" AWS_SHARED_CREDENTIALS_FILE="$WORK/credentials" \
    PROOF_PROFILE=chain PROOF_EXPECT_IN_ARN="assumed-role/$PREFIX-chain/$PREFIX-profile" PROOF_EXPECT_KEY=ASIA "$BIN/proof-creds" identity
}

profile_before_web_identity() {
  # A profile that gives a role, and the variables of a web identity: the profile is asked
  # first. The token file is one that holds no token, so the answer cannot be its.
  echo "not a token" >"$WORK/no-token"
  bare AWS_PROFILE=chain AWS_WEB_IDENTITY_TOKEN_FILE="$WORK/no-token" AWS_ROLE_ARN="$CHAIN2" \
    PROOF_EXPECT_IN_ARN="assumed-role/$PREFIX-chain/$PREFIX-profile" "$BIN/proof-creds" identity
}

nothing_to_find() {
  fails_as "credentials error NoCredentials" bare AWS_CONFIG_FILE="$WORK/none" AWS_SHARED_CREDENTIALS_FILE="$WORK/none" "$BIN/proof-creds" identity
}

region_of_a_profile() {
  # aws.crt.Options.config reads the region from AWS_REGION, from AWS_DEFAULT_REGION, and
  # then from the profile of the shared config file: a program whose region is in its
  # profile alone calls STS in that region, with the keys of the environment.
  env -u AWS_REGION -u AWS_DEFAULT_REGION -u AWS_PROFILE AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE="$WORK/config-region" \
    PROOF_EXPECT_IN_ARN="$ME" "$BIN/proof-creds" identity
}

region_nowhere() {
  # No region in the environment and none in the profile: NoRegion, before anything is
  # sent.
  fails_as "NoRegion" env -u AWS_REGION -u AWS_DEFAULT_REGION -u AWS_PROFILE AWS_CONFIG_FILE="$WORK/none" "$BIN/proof-creds" identity
}

# --- the container endpoint: a build of AWS CodeBuild ------------------------------------

bucket() {
  if [ "$AWS_REGION" = us-east-1 ]; then
    aws s3api create-bucket --bucket "$BUCKET" >/dev/null
  else
    aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
  fi
  aws s3api wait bucket-exists --bucket "$BUCKET"
  # What the program asks of the C library of the machine it runs on: the build and the
  # instance have to have at least that.
  if command -v objdump >/dev/null 2>&1; then
    echo "the program asks for glibc $(objdump -T "$BIN/proof-creds" | grep -o 'GLIBC_[0-9.]*' | sort -u -V | tail -n 1 | sed 's/GLIBC_//') at least"
  fi
  aws s3api put-object --bucket "$BUCKET" --key instance/proof-creds --body "$BIN/proof-creds" --query ETag --output text
  echo "the bucket $BUCKET holds the program"
}

has_bucket() {
  if ! aws s3api head-object --bucket "$BUCKET" --key instance/proof-creds >/dev/null 2>&1; then
    echo "not run: the check before did not put the program into the bucket $BUCKET" >&2
    return 1
  fi
}

# What the build and the instance read as their config file: one profile, whose role is
# assumed with the credentials of the place it runs in.
hop_config() {
  printf '[profile hop]\nrole_arn = %s\ncredential_source = %s\nexternal_id = %s\nrole_session_name = %s\n' \
    "$CHAIN" "$1" "$EXTERNAL_ID" "$2"
}

build() {
  has_bucket
  rm -rf "$WORK/build"
  mkdir -p "$WORK/build"
  cp "$BIN/proof-creds" "$WORK/build/proof-creds"
  hop_config EcsContainer "$PREFIX-from-build" >"$WORK/build/config"
  # Each command of a build is a line of its log, and a command that fails ends the build.
  cat >"$WORK/build/buildspec.yml" <<EOF
version: 0.2
phases:
  build:
    commands:
      - chmod +x proof-creds
      - echo "PROOF-BUILD the image has \$(ldd --version | head -n 1)"
      - if [ -n "\$AWS_CONTAINER_CREDENTIALS_RELATIVE_URI" ]; then echo "PROOF-BUILD the container endpoint is named"; else echo "PROOF-BUILD no AWS_CONTAINER_CREDENTIALS_RELATIVE_URI"; exit 1; fi
      - if [ -n "\$AWS_ACCESS_KEY_ID" ]; then echo "PROOF-BUILD there are keys in the environment"; exit 1; fi
      - PROOF_EXPECT_IN_ARN=assumed-role/$PREFIX-build/ PROOF_EXPECT_KEY=ASIA ./proof-creds identity
      - echo "PROOF-BUILD the default chain came to the container endpoint"
      - AWS_CONFIG_FILE=\$PWD/config AWS_PROFILE=hop PROOF_EXPECT_IN_ARN=assumed-role/$PREFIX-chain/$PREFIX-from-build ./proof-creds identity
      - echo "PROOF-BUILD a profile with credential_source EcsContainer gave its role"
EOF
  (cd "$WORK/build" && zip -q -X ../build.zip buildspec.yml proof-creds config)
  aws s3api put-object --bucket "$BUCKET" --key build/source.zip --body "$WORK/build.zip" --query ETag --output text
  aws logs create-log-group --log-group-name "$BUILD_LOGS"
  aws logs put-retention-policy --log-group-name "$BUILD_LOGS" --retention-in-days 1
  aws codebuild create-project --name "$PROJECT" \
    --source "type=S3,location=$BUCKET/build/source.zip" \
    --artifacts type=NO_ARTIFACTS \
    --environment "type=LINUX_CONTAINER,image=$BUILD_IMAGE,computeType=BUILD_GENERAL1_SMALL" \
    --service-role "arn:aws:iam::$(account):role/$PREFIX-build" \
    --logs-config "cloudWatchLogs={status=ENABLED,groupName=$BUILD_LOGS,streamName=build}" \
    --timeout-in-minutes 5 --query project.name --output text
  build_since=$(now_ms)
  build_id=$(aws codebuild start-build --project-name "$PROJECT" --query build.id --output text)
  echo "the build ${build_id#*:} is started, on $BUILD_IMAGE"
  # A build waits for its machine, most of a minute, and then runs for seconds.
  build_end=$(($(date +%s) + 420))
  while :; do
    build_status=$(aws codebuild batch-get-builds --ids "$build_id" --query 'builds[0].buildStatus' --output text)
    [ "$build_status" = IN_PROGRESS ] || break
    if [ "$(date +%s)" -ge "$build_end" ]; then
      aws codebuild stop-build --id "$build_id" --query build.buildStatus --output text || :
      echo "the build was still running after 7 minutes" >&2
      return 1
    fi
    sleep 10
  done
  aws codebuild batch-get-builds --ids "$build_id" \
    --query 'builds[0].phases[].[phaseType,phaseStatus,durationInSeconds]' --output text
  # The log of a build reaches CloudWatch Logs some seconds after its lines are written.
  # The last line of the two checks is waited for, so that the earlier one is there too.
  wait_for_log "$BUILD_LOGS" "$build_since" "PROOF-BUILD a profile" 60 >/dev/null || :
  # Every line of the group since the build began: no filter pattern, where `log_lines`
  # of lib.sh would send an empty one.
  build_said=$(aws logs filter-log-events --log-group-name "$BUILD_LOGS" --start-time "$build_since" \
    --query 'events[].message' --output json | jq -r '.[]' | grep -v '^$') || :
  printf '%s\n' "$build_said"
  [ "$build_status" = SUCCEEDED ] || {
    echo "the build ended as $build_status" >&2
    return 1
  }
  printf '%s\n' "$build_said" | grep -q 'PROOF-BUILD the default chain came to the container endpoint'
  printf '%s\n' "$build_said" | grep -q 'PROOF-BUILD a profile with credential_source EcsContainer gave its role'
  echo "the build succeeded, and both of its checks are in its log"
}

# --- the instance metadata service: an EC2 instance ---------------------------------------

instance() {
  has_bucket
  rm -rf "$WORK/instance"
  mkdir -p "$WORK/instance"
  # Two URLs, presigned by the library: the instance reads the program through the first
  # and puts what it printed through the second.
  "$BIN/proof-creds" presign "$BUCKET" instance/proof-creds instance/out.txt "$WORK/instance"
  hop_config Ec2InstanceMetadata "$PREFIX-from-instance" >"$WORK/instance/config"
  # What the instance runs as root at the end of its first start. It ends by shutting the
  # machine down, which terminates it; `shutdown -h +20` does that when nothing else did.
  {
    cat <<EOF
#!/bin/bash
shutdown -h +20
cd /root
export HOME=/root AWS_REGION=$AWS_REGION AWS_DEFAULT_REGION=$AWS_REGION
cat >get.curl <<'CURL'
EOF
    cat "$WORK/instance/get.curl"
    cat <<'EOF'
CURL
cat >put.curl <<'CURL'
EOF
    cat "$WORK/instance/put.curl"
    cat <<'EOF'
CURL
cat >config <<'CONFIG'
EOF
    cat "$WORK/instance/config"
    cat <<EOF
CONFIG
{
  echo "PROOF-INSTANCE \$(. /etc/os-release && echo "\$PRETTY_NAME"), \$(uname -m), \$(ldd --version | head -n 1)"
  # The instance takes requests with a token alone: one without is answered 401.
  echo "PROOF-INSTANCE a request to the metadata service without a token is answered \$(curl --silent --max-time 5 --output /dev/null --write-out '%{http_code}' http://169.254.169.254/latest/meta-data/instance-id)"
  curl --silent --show-error --fail --retry 5 --retry-all-errors --max-time 120 --output proof-creds --config get.curl
  echo "PROOF-INSTANCE the program was read through its URL: curl ended with \$?, \$(wc -c <proof-creds) bytes"
  chmod +x proof-creds
  PROOF_EXPECT_IN_ARN=assumed-role/$PREFIX-instance/i- PROOF_EXPECT_KEY=ASIA ./proof-creds identity
  echo "PROOF-INSTANCE default-chain status \$?"
  AWS_CONFIG_FILE=/root/config AWS_PROFILE=hop PROOF_EXPECT_IN_ARN=assumed-role/$PREFIX-chain/$PREFIX-from-instance ./proof-creds identity
  echo "PROOF-INSTANCE credential-source status \$?"
} >out.txt 2>&1
curl --silent --show-error --fail --retry 5 --retry-all-errors --max-time 60 --upload-file out.txt --config put.curl
shutdown -h now
EOF
  } >"$WORK/instance/user-data"
  ami=$(aws ssm get-parameter --name "$AMI_PARAMETER" --query Parameter.Value --output text)
  echo "the image of Ubuntu 24.04 for x86-64 in $AWS_REGION is $ami"
  # No subnet and no security group are named: the default ones of the default VPC, whose
  # group lets nothing in from outside. No key pair: nobody signs in. The token of the
  # metadata service is required, and may travel one hop: the program asks from the
  # instance itself.
  instance_id=$(aws ec2 run-instances --image-id "$ami" --instance-type "$INSTANCE_TYPE" --count 1 \
    --iam-instance-profile "Name=$PREFIX-instance" \
    --metadata-options "HttpTokens=required,HttpPutResponseHopLimit=1,HttpEndpoint=enabled" \
    --instance-initiated-shutdown-behavior terminate \
    --user-data "file://$WORK/instance/user-data" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=$PREFIX,Value=true},{Key=Name,Value=$INSTANCE}]" \
    --query 'Instances[0].InstanceId' --output text)
  echo "the instance $instance_id is started: $INSTANCE_TYPE, IMDSv2 alone, a hop limit of 1"
  # A machine starts, and runs its user data last: a minute or two.
  instance_end=$(($(date +%s) + 420))
  instance_status=0
  until aws s3api head-object --bucket "$BUCKET" --key instance/out.txt >/dev/null 2>&1; do
    if [ "$(date +%s)" -ge "$instance_end" ]; then
      echo "the instance put nothing into the bucket in 7 minutes; it is $(aws ec2 describe-instances --instance-ids "$instance_id" --query 'Reservations[0].Instances[0].State.Name' --output text)" >&2
      instance_status=1
      break
    fi
    sleep 10
  done
  aws ec2 terminate-instances --instance-ids "$instance_id" --query 'TerminatingInstances[0].CurrentState.Name' --output text
  [ "$instance_status" -eq 0 ] || return 1
  aws s3api get-object --bucket "$BUCKET" --key instance/out.txt "$WORK/instance/out.txt" >/dev/null
  cat "$WORK/instance/out.txt"
  grep -q '^PROOF-INSTANCE a request to the metadata service without a token is answered 401$' "$WORK/instance/out.txt"
  grep -q '^PROOF-INSTANCE default-chain status 0$' "$WORK/instance/out.txt"
  grep -q '^PROOF-INSTANCE credential-source status 0$' "$WORK/instance/out.txt"
  echo "on the instance the chain came to the metadata service, with a token, and a profile with credential_source Ec2InstanceMetadata gave its role"
}

# --- a quarter of an hour: the part `refresh` ---------------------------------------------

long() {
  # The default chain is the role of the profile `chain`, whose credentials last 900
  # seconds: the chain has to hand out new ones before they end. The session that is left
  # to end is one of the second role, which the first may assume.
  bare AWS_PROFILE=chain "$BIN/proof-creds" long "$CHAIN2"
}

check "the shared files of the run" files

if [ "$CREDS_ONLY" = refresh ]; then
  check "the chain renews the credentials of a role before they end, and credentials that ended are refused as ExpiredToken" long
  return 0
fi

# The token of GitHub is good for some minutes: these two come first.
if [ -n "${PROOF_WEB_IDENTITY_TOKEN_FILE:-}" ] && [ -n "${PROOF_ROLE_ARN:-}" ]; then
  check "a web identity token of GitHub, by the variables of the environment" web_by_environment
  check "a web identity token of GitHub, by a profile with web_identity_token_file" by_profile web "assumed-role/$PREFIX/$PREFIX-web-profile"
else
  skip "a web identity token of GitHub, by the variables of the environment" "no PROOF_WEB_IDENTITY_TOKEN_FILE and PROOF_ROLE_ARN: the workflow sets them"
  skip "a web identity token of GitHub, by a profile with web_identity_token_file" "no PROOF_WEB_IDENTITY_TOKEN_FILE and PROOF_ROLE_ARN: the workflow sets them"
fi

check "the keys of the environment" env AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE="$WORK/none" AWS_SHARED_CREDENTIALS_FILE="$WORK/none" PROOF_EXPECT_IN_ARN="$ME" "$BIN/proof-creds" identity
check "a profile of the shared credentials file, named by AWS_PROFILE" by_profile base "$ME"
check "the profile default, when none is named" by_default_profile
check "a profile with its keys in the config file" by_profile in-config "$ME"
check "a profile with role_arn and source_profile: an external id and a session name" by_profile chain "assumed-role/$PREFIX-chain/$PREFIX-profile"
check "a role assumed from a role assumed from a profile: three profiles deep" by_profile third "assumed-role/$PREFIX-chain2/$PREFIX-third"
check "a profile with the wrong external id gives no credentials" wrong_external_id
check "a profile with credential_process, whose process asks STS AssumeRole" by_profile process "assumed-role/$PREFIX-chain/$PREFIX-process"
check "the environment comes before a profile AWS_PROFILE names, one with credential_source Environment too" environment_first
check "a profile the program names, with credential_source Environment: its role, assumed with the keys of the environment" named_from_environment
check "a profile the program names comes before the keys of the environment" named_before_environment
check "a profile comes before a web identity" profile_before_web_identity
check "nothing to find: NoCredentials" nothing_to_find
check "the region of a profile, where the environment names none" region_of_a_profile
check "no region in the environment or in the profile: NoRegion" region_nowhere

check "AssumeRole with the wrong external id, and with none, is refused" "$BIN/proof-creds" refused "$CHAIN" "$EXTERNAL_ID"
check "session tags open a role that asks for them; a duration; a duration that is refused" "$BIN/proof-creds" tags "$CHAIN" "$EXTERNAL_ID" "$TAGGED"
check "GetSessionToken, as the kind of the caller has it" "$BIN/proof-creds" session-token
check "STS at the endpoint of the region, and at sts.amazonaws.com" "$BIN/proof-creds" endpoints
check "a refusal of Amazon EC2, decoded by STS DecodeAuthorizationMessage" "$BIN/proof-creds" decode
check "a clock half an hour ahead: RequestTimeTooSkewed once, then signed by the time of the service" "$BIN/proof-creds" skew 1800
check "a clock half an hour behind: RequestTimeTooSkewed once, then signed by the time of the service" "$BIN/proof-creds" skew -1800

check "a bucket with the program, for the build and the instance" bucket
check "AWS CodeBuild: the container endpoint, and a profile with credential_source EcsContainer" build
if without_default_vpc; then
  skip "an EC2 instance: the metadata service with a token (IMDSv2), and a profile with credential_source Ec2InstanceMetadata" "$NO_DEFAULT_VPC"
else
  check "an EC2 instance: the metadata service with a token (IMDSv2), and a profile with credential_source Ec2InstanceMetadata" instance
fi

skip "a profile of IAM Identity Center or of aws login" "a person has to sign in: no run can"
skip "a function on AWS Lambda calls a service with the credentials of its role" "the part app: its functions are linked to the CRT, and call AWS as their execution role"
skip "the chain renews credentials before they end; ExpiredToken" "a quarter of an hour: the part refresh"
