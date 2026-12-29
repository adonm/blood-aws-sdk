#!/bin/sh
# Deletes what the proof on AWS itself made, and says what is left.
#
#   aws-proof/teardown.sh             # what the run $PROOF_RUN made: blood-aws-proof-$PROOF_RUN...
#   aws-proof/teardown.sh --all       # what any run made: blood-aws-proof-..., and what the
#                                     # examples make, blood-aws-example...
#   aws-proof/teardown.sh --all --check   # deletes nothing: lists what is there
#
# It finds everything by its name, in the account of the credentials, so it works after a
# run that failed anywhere, after one that was cancelled, and twice. Without `--all` it
# looks in the region AWS_REGION, where the run worked. With `--all` it looks in every
# region a run may work in (PROOF_REGIONS of aws-proof/lib.sh, which has us-east-1 and
# us-west-2 among them), one after the other; what has no region (Amazon CloudFront, the
# buckets of Amazon S3, Multi-Region Access Points) is asked once. A region outside that
# list is never looked at: lib.sh refuses to run a part there.
#
# In each region it asks every service a part of the proof uses, deletes what it finds with
# the prefix, waits for what is deleted slowly or behind the answer of the call (a
# distribution of CloudFront, a database, a cache, a cluster, a Multi-Region Access Point,
# a table, a stream, a queue, an instance), and then lists what is still there.
#
# It ends with the status 0 only when it asked everything and found nothing. It ends with
# 1 when something is left, which it names, and also when a service could not be asked,
# which it names too, with what to look at by hand: a list that failed is not an empty
# list. Before anything else it asks STS whose credentials it has, and ends with the status
# 2 when STS does not say: with credentials that are missing or expired every list fails,
# and nothing could be said of the account.
#
# A call that fails while deleting is said and does not stop the others.
#
# It needs AWS_REGION, the credentials of the role of aws-proof/role.yaml, the AWS CLI
# version 2 and jq. `--all` also asks EventBridgeV2 for the event bus the example
# `examples.eventbridgev2` makes, through the program proof.buses.main: it is built when
# `blood` is there, and where it is not, those buses are named as not checked.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH

ALL=no
CHECK_ONLY=no
for arg in "$@"; do
  case $arg in
    --all) ALL=yes ;;
    --check) CHECK_ONLY=yes ;;
    *)
      echo "usage: teardown.sh [--all] [--check]" >&2
      exit 2
      ;;
  esac
done

PART=teardown
# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$ROOT/aws-proof/lib.sh"

if [ "$ALL" = yes ]; then
  P=$PREFIX-
  REGIONS=$PROOF_REGIONS
else
  need_run
  P=$NAME
  REGIONS=$AWS_REGION
fi
# What the examples name, which only a sweep of everything looks for.
EXAMPLE=blood-aws-example

for tool in aws jq; do
  command -v "$tool" >/dev/null 2>&1 || die "no \`$tool\` command"
done

# Whose credentials these are. Nothing below is believed without this answer.
need_account

# How long `gone` sleeps between two looks: seconds.
GONE_PAUSE=${PROOF_GONE_PAUSE:-10}

# try COMMAND...: runs it, and says so when it fails. Never ends the script.
try() {
  "$@" >/dev/null 2>"$OUT/teardown.err" || {
    warn "could not: $* ($(tr '\n' ' ' <"$OUT/teardown.err" | cut -c 1-300 | scrub))"
    return 0
  }
}

# listed COMMAND...: the words the command prints, one a line. When the command fails it
# prints nothing, says so, and writes the command into $NOT_ASKED: `asked` points that at a
# file of its own, to tell "nothing is there" from "could not ask".
NOT_ASKED=$OUT/teardown.not-asked
: >"$NOT_ASKED"
listed() {
  if listed_out=$("$@" 2>"$OUT/teardown.err.$$"); then
    rm -f "$OUT/teardown.err.$$"
    printf '%s\n' "$listed_out" | tr '\t' '\n' | grep -v -e '^None$' -e '^$' || :
  else
    listed_why=$(tr '\n' ' ' <"$OUT/teardown.err.$$" | cut -c 1-200 | scrub) || :
    rm -f "$OUT/teardown.err.$$"
    echo "$* ($listed_why)" >>"$NOT_ASKED"
    warn "could not ask: $* ($listed_why)"
  fi
}

# with_prefix: of the names on standard input, those of this teardown.
with_prefix() {
  grep -e "^$P" || :
}

# or_example: the same, and in a sweep of everything also what the examples name: a queue,
# a topic, a table and an event bus, which is all that the examples of the part `examples`
# make outside Amazon S3.
or_example() {
  if [ "$ALL" = yes ]; then
    grep -e "^$P" -e "^$EXAMPLE" || :
  else
    grep -e "^$P" || :
  fi
}

# asked KIND: what the kind lists, in $asked_found, one a line. The status is 1 when a
# call of it failed: $asked_failed then holds the calls, and $asked_found is not the whole
# of what is there.
asked() {
  asked_file=$OUT/teardown.asked
  : >"$asked_file"
  # shellcheck disable=SC2030  # for the calls of this kind alone: that is the point
  asked_found=$(
    NOT_ASKED=$asked_file
    "$1"
  ) || :
  if [ -s "$asked_file" ]; then
    asked_failed=$(sort -u "$asked_file" | tr '\n' ';')
    return 1
  fi
  asked_failed=''
  return 0
}

# gone SECONDS KIND: waits until the kind lists nothing, SECONDS at most. The status is 0
# when it is gone, and 1 when something is still there at the end of the wait or the
# service could not be asked: a list that fails is never taken for an empty one. A list
# that failed three times is not asked a fourth time: the wait is for AWS to delete, and
# not for credentials to come back.
gone() {
  gone_end=$(($(date +%s) + $1))
  gone_failures=0
  while :; do
    if asked "$2"; then
      [ -n "$asked_found" ] || return 0
      gone_said="still there after the wait, $2: $(printf '%s' "$asked_found" | tr '\n' ' ' | scrub)"
    else
      gone_failures=$((gone_failures + 1))
      gone_said="could not ask whether it is gone, $2: $asked_failed"
      if [ "$gone_failures" -ge 3 ]; then
        warn "$gone_said"
        return 1
      fi
    fi
    if [ "$(date +%s)" -ge "$gone_end" ]; then
      warn "$gone_said"
      return 1
    fi
    sleep "$GONE_PAUSE"
  done
}

# --- what there is, one kind a function: each prints the names or ids it finds ----------

# What has no region is asked in the first region of a sweep alone.
GLOBALS=yes
has_globals() { [ "$GLOBALS" = yes ]; }

functions() { listed aws lambda list-functions --query 'Functions[].FunctionName' --output text | with_prefix; }
layers() { listed aws lambda list-layers --query 'Layers[].LayerName' --output text | with_prefix; }
log_groups() {
  listed aws logs describe-log-groups --log-group-name-prefix "/aws/lambda/$P" --query 'logGroups[].logGroupName' --output text
  listed aws logs describe-log-groups --log-group-name-prefix "$P" --query 'logGroups[].logGroupName' --output text
}
queues() {
  listed aws sqs list-queues --queue-name-prefix "$P" --query 'QueueUrls[]' --output text
  if [ "$ALL" = yes ]; then
    listed aws sqs list-queues --queue-name-prefix "$EXAMPLE" --query 'QueueUrls[]' --output text
  fi
}
topics() {
  listed aws sns list-topics --query 'Topics[].TopicArn' --output text | while IFS= read -r arn; do
    if [ -n "$(printf '%s\n' "${arn##*:}" | or_example)" ]; then
      echo "$arn"
    fi
  done
}
buckets() {
  has_globals || return 0
  listed aws s3api list-buckets --query 'Buckets[].Name' --output text | with_prefix
}
tables() { listed aws dynamodb list-tables --query 'TableNames[]' --output text | or_example; }
streams() { listed aws kinesis list-streams --query 'StreamNames[]' --output text | with_prefix; }
rules() { listed aws events list-rules --name-prefix "$P" --query 'Rules[].Name' --output text; }
# The event buses the first EventBridge lists. No part makes one; the role may, so they
# are looked for.
buses() {
  listed aws events list-event-buses --name-prefix "$P" --query 'EventBuses[].Name' --output text
  if [ "$ALL" = yes ]; then
    listed aws events list-event-buses --name-prefix "$EXAMPLE" --query 'EventBuses[].Name' --output text
  fi
}
# The event buses of EventBridgeV2, by their ARNs: the one `examples.eventbridgev2` makes,
# which only a sweep of everything looks for. Asked through proof.buses.main.
buses_v2() {
  [ "$ALL" = yes ] || return 0
  if [ ! -x "$BIN/proof-buses" ]; then
    # shellcheck disable=SC2031  # the file `asked` names, when it is asked through it
    echo "proof.buses.main list (the program is not built: no \`blood\` on this machine, or its build failed)" >>"$NOT_ASKED"
    return 0
  fi
  listed "$BIN/proof-buses" list "$P"
  listed "$BIN/proof-buses" list "$EXAMPLE"
}
schedules() { listed aws scheduler list-schedules --name-prefix "$P" --query 'Schedules[].Name' --output text; }
http_apis() {
  listed aws apigatewayv2 get-apis --query 'Items[].[ApiId,Name]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]'
}
sampling_rules() {
  listed aws xray get-sampling-rules --query 'SamplingRuleRecords[].SamplingRule.RuleName' --output text | with_prefix
}
distributions() {
  has_globals || return 0
  listed aws cloudfront list-distributions --query 'DistributionList.Items[].[Id,Comment]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]'
}
key_groups() {
  has_globals || return 0
  listed aws cloudfront list-key-groups --query 'KeyGroupList.Items[].KeyGroup.[Id,KeyGroupConfig.Name]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]'
}
public_keys() {
  has_globals || return 0
  listed aws cloudfront list-public-keys --query 'PublicKeyList.Items[].[Id,Name]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]'
}
origin_access_controls() {
  has_globals || return 0
  listed aws cloudfront list-origin-access-controls --query 'OriginAccessControlList.Items[].[Id,Name]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]'
}
caches() { listed aws elasticache describe-serverless-caches --query 'ServerlessCaches[].ServerlessCacheName' --output text | with_prefix; }
cache_groups() { listed aws elasticache describe-user-groups --query 'UserGroups[].UserGroupId' --output text | with_prefix; }
cache_users() { listed aws elasticache describe-users --query 'Users[].UserId' --output text | with_prefix; }
clusters() { listed aws memorydb describe-clusters --query 'Clusters[].Name' --output text | with_prefix; }
cluster_acls() { listed aws memorydb describe-acls --query 'ACLs[].Name' --output text | with_prefix; }
cluster_users() { listed aws memorydb describe-users --query 'Users[].Name' --output text | with_prefix; }
cluster_subnets() { listed aws memorydb describe-subnet-groups --query 'SubnetGroups[].Name' --output text | with_prefix; }
databases() { listed aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier' --output text | with_prefix; }
security_groups() {
  listed aws ec2 describe-security-groups --filters "Name=tag:$PREFIX,Values=true" "Name=group-name,Values=$P*" --query 'SecurityGroups[].GroupId' --output text
}
build_projects() { listed aws codebuild list-projects --query 'projects[]' --output text | with_prefix; }
# The instances of the part `credentials` that are not on their way out: one that is
# shutting down is gone within the minute, and EC2 lists one that is terminated for an
# hour more.
instances() {
  listed aws ec2 describe-instances \
    --filters "Name=tag:$PREFIX,Values=true" "Name=tag:Name,Values=$P*" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId' --output text
}
# What the part `transfer` makes beside its buckets, each in the region of the run.
directory_buckets() { listed aws s3api list-directory-buckets --query 'Buckets[].Name' --output text | with_prefix; }
plain_access_points() { listed aws s3control list-access-points --account-id "$ACCOUNT" --query 'AccessPointList[].Name' --output text | with_prefix; }
access_points() {
  has_globals || return 0
  listed aws s3control list-multi-region-access-points --region us-west-2 --account-id "$ACCOUNT" --query 'AccessPoints[].Name' --output text | with_prefix
}

# The kinds, in the order the last list names them.
KINDS='functions layers log_groups queues topics buckets tables streams rules buses buses_v2 schedules http_apis
  sampling_rules distributions key_groups public_keys origin_access_controls caches cache_groups cache_users
  clusters cluster_acls cluster_users cluster_subnets databases security_groups access_points
  build_projects instances directory_buckets plain_access_points'

# by_hand KIND: where to look for a kind that could not be asked: the console, and the
# command that lists it. The names to look for begin with blood-aws-proof- (and, for a
# queue, a topic, a table and an event bus, with blood-aws-example).
by_hand() {
  case $1 in
    functions) echo "Lambda, Functions: aws lambda list-functions" ;;
    layers) echo "Lambda, Layers: aws lambda list-layers" ;;
    log_groups) echo "CloudWatch, Log groups: aws logs describe-log-groups" ;;
    queues) echo "Amazon SQS, Queues: aws sqs list-queues" ;;
    topics) echo "Amazon SNS, Topics: aws sns list-topics" ;;
    buckets) echo "Amazon S3, Buckets (every region): aws s3api list-buckets" ;;
    tables) echo "DynamoDB, Tables: aws dynamodb list-tables" ;;
    streams) echo "Kinesis, Data streams: aws kinesis list-streams" ;;
    rules) echo "EventBridge, Rules: aws events list-rules" ;;
    buses) echo "EventBridge, Event buses: aws events list-event-buses" ;;
    buses_v2) echo "EventBridge, Event buses, for one named blood-aws-example (EventBridgeV2)" ;;
    schedules) echo "EventBridge Scheduler, Schedules: aws scheduler list-schedules" ;;
    http_apis) echo "API Gateway, APIs: aws apigatewayv2 get-apis" ;;
    sampling_rules) echo "X-Ray, Sampling rules: aws xray get-sampling-rules" ;;
    distributions) echo "CloudFront, Distributions (no region; they cost nothing while idle): aws cloudfront list-distributions" ;;
    key_groups) echo "CloudFront, Key groups: aws cloudfront list-key-groups" ;;
    public_keys) echo "CloudFront, Public keys: aws cloudfront list-public-keys" ;;
    origin_access_controls) echo "CloudFront, Origin access: aws cloudfront list-origin-access-controls" ;;
    caches) echo "ElastiCache, Serverless caches (BILLED while they exist): aws elasticache describe-serverless-caches" ;;
    cache_groups) echo "ElastiCache, User groups: aws elasticache describe-user-groups" ;;
    cache_users) echo "ElastiCache, Users: aws elasticache describe-users" ;;
    clusters) echo "MemoryDB, Clusters (BILLED while they exist): aws memorydb describe-clusters" ;;
    cluster_acls) echo "MemoryDB, ACLs: aws memorydb describe-acls" ;;
    cluster_users) echo "MemoryDB, Users: aws memorydb describe-users" ;;
    cluster_subnets) echo "MemoryDB, Subnet groups: aws memorydb describe-subnet-groups" ;;
    databases) echo "RDS, Databases (BILLED while they exist): aws rds describe-db-instances" ;;
    security_groups) echo "EC2, Security groups, tag blood-aws-proof: aws ec2 describe-security-groups" ;;
    access_points) echo "Amazon S3, Multi-Region Access Points: aws s3control list-multi-region-access-points --region us-west-2 --account-id ACCOUNT" ;;
    directory_buckets) echo "Amazon S3, Directory buckets: aws s3api list-directory-buckets" ;;
    plain_access_points) echo "Amazon S3, Access Points: aws s3control list-access-points --account-id ACCOUNT" ;;
    build_projects) echo "CodeBuild, Build projects: aws codebuild list-projects" ;;
    instances) echo "EC2, Instances, tag blood-aws-proof (BILLED while they run): aws ec2 describe-instances" ;;
    *) echo "$1" ;;
  esac
}

# --- deleting ---------------------------------------------------------------------------

# A distribution has to be disabled, and that deployed, before CloudFront deletes it.
disable_distribution() {
  aws cloudfront get-distribution-config --id "$1" >"$OUT/teardown.distribution.json" 2>"$OUT/teardown.err" || {
    warn "could not read the distribution $1 ($(tr '\n' ' ' <"$OUT/teardown.err" | cut -c 1-300 | scrub))"
    return 0
  }
  if [ "$(jq -r .DistributionConfig.Enabled "$OUT/teardown.distribution.json")" = true ]; then
    jq '.DistributionConfig | .Enabled = false' "$OUT/teardown.distribution.json" >"$OUT/teardown.distribution.config.json"
    try aws cloudfront update-distribution --id "$1" --if-match "$(jq -r .ETag "$OUT/teardown.distribution.json")" \
      --distribution-config "file://$OUT/teardown.distribution.config.json"
  fi
}

# delete_with_etag KIND ID: the kinds of CloudFront that are deleted with the ETag they
# were last read with.
delete_with_etag() {
  etag=$(aws cloudfront "get-$1" --id "$2" --query ETag --output text 2>"$OUT/teardown.err") || {
    warn "could not read the $1 $2 ($(tr '\n' ' ' <"$OUT/teardown.err" | cut -c 1-300 | scrub))"
    return 0
  }
  try aws cloudfront "delete-$1" --id "$2" --if-match "$etag"
}

empty_bucket() {
  for upload in $(aws s3api list-multipart-uploads --bucket "$1" --query 'Uploads[].[Key,UploadId]' --output json 2>/dev/null | jq -r '.[]? | @base64'); do
    key=$(printf '%s' "$upload" | base64 -d | jq -r '.[0]')
    id=$(printf '%s' "$upload" | base64 -d | jq -r '.[1]')
    try aws s3api abort-multipart-upload --bucket "$1" --key "$key" --upload-id "$id"
  done
  try aws s3 rm "s3://$1" --recursive --only-show-errors
  # A bucket that keeps versions (the part `transfer`): every version and delete marker, a
  # thousand to a request, twenty thousand at most: the part leaves a few hundred. A bucket
  # that keeps none, and a directory bucket, list nothing.
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    versions=$(aws s3api list-object-versions --bucket "$1" --max-items 1000 --output json 2>/dev/null |
      jq -c '{Objects: ([.Versions[]?, .DeleteMarkers[]?] | map({Key, VersionId})), Quiet: true}' 2>/dev/null) || break
    [ -n "$versions" ] || break
    [ "$(printf '%s' "$versions" | jq '.Objects | length')" -gt 0 ] || break
    aws s3api delete-objects --bucket "$1" --delete "$versions" >/dev/null 2>"$OUT/teardown.err" || {
      warn "could not delete the versions of $1 ($(tr '\n' ' ' <"$OUT/teardown.err" | cut -c 1-300 | scrub))"
      break
    }
  done
}

# close_function_urls: a function URL of the proof has the auth type NONE, so it is the one
# thing of a run that anybody can reach. It goes first, before anything that is waited for:
# whatever fails or runs out of time further down, no address of the run answers any more.
# A function without one answers ResourceNotFoundException, which is no failure here.
close_function_urls() {
  for name in $(functions); do
    if aws lambda delete-function-url-config --function-name "$name" >/dev/null 2>"$OUT/teardown.err"; then
      say "closed the function URL of $name"
    elif ! grep -q ResourceNotFoundException "$OUT/teardown.err"; then
      warn "could not close the function URL of $name ($(tr '\n' ' ' <"$OUT/teardown.err" | cut -c 1-300 | scrub))"
    fi
  done
}

delete_everything() {
  close_function_urls

  # What takes long is asked for first, and waited for last.
  for id in $(distributions); do
    say "disable the distribution $id"
    disable_distribution "$id"
  done
  for name in $(databases); do
    say "delete the database $name"
    try aws rds delete-db-instance --db-instance-identifier "$name" --skip-final-snapshot --delete-automated-backups
  done
  for name in $(caches); do
    say "delete the cache $name"
    try aws elasticache delete-serverless-cache --serverless-cache-name "$name"
  done
  for name in $(clusters); do
    say "delete the cluster $name"
    try aws memorydb delete-cluster --cluster-name "$name"
  done
  for id in $(instances); do
    say "terminate the instance $id"
    try aws ec2 terminate-instances --instance-ids "$id"
  done
  for name in $(build_projects); do
    say "delete the build project $name"
    try aws codebuild delete-project --name "$name"
  done
  for name in $(access_points); do
    say "delete the Multi-Region Access Point $name"
    try aws s3control delete-multi-region-access-point --region us-west-2 --account-id "$ACCOUNT" --details "Name=$name"
  done

  docker rm --force "$PREFIX-collector" >/dev/null 2>&1 || :

  for name in $(functions); do
    for uuid in $(listed aws lambda list-event-source-mappings --function-name "$name" --query 'EventSourceMappings[].UUID' --output text); do
      try aws lambda delete-event-source-mapping --uuid "$uuid"
    done
    say "delete the function $name"
    try aws lambda delete-function --function-name "$name"
  done
  for name in $(layers); do
    for version in $(listed aws lambda list-layer-versions --layer-name "$name" --query 'LayerVersions[].Version' --output text); do
      try aws lambda delete-layer-version --layer-name "$name" --version-number "$version"
    done
  done
  for id in $(http_apis); do
    try aws apigatewayv2 delete-api --api-id "$id"
  done
  for name in $(schedules); do
    try aws scheduler delete-schedule --name "$name"
  done
  for name in $(rules); do
    targets=$(listed aws events list-targets-by-rule --rule "$name" --query 'Targets[].Id' --output text | tr '\n' ' ')
    if [ -n "$targets" ]; then
      # shellcheck disable=SC2086  # the ids of the targets are words of their own
      try aws events remove-targets --rule "$name" --ids $targets
    fi
    try aws events delete-rule --name "$name"
  done
  for name in $(buses); do
    say "delete the event bus $name"
    try aws events delete-event-bus --name "$name"
  done
  for arn in $(buses_v2); do
    say "delete the event bus $arn"
    try "$BIN/proof-buses" delete "$arn"
  done
  for arn in $(topics); do
    try aws sns delete-topic --topic-arn "$arn"
  done
  for url in $(queues); do
    try aws sqs delete-queue --queue-url "$url"
  done
  for name in $(streams); do
    try aws kinesis delete-stream --stream-name "$name" --enforce-consumer-deletion
  done
  for name in $(tables); do
    try aws dynamodb delete-table --table-name "$name"
  done
  for name in $(sampling_rules); do
    try aws xray delete-sampling-rule --rule-name "$name"
  done
  for name in $(log_groups); do
    try aws logs delete-log-group --log-group-name "$name"
  done

  # A table, a stream and a queue are deleted after the call that asks for it was answered:
  # each is listed until it is gone, and Amazon SQS may list a queue for a minute after it
  # was deleted. Without this wait the last list would name what is on its way out.
  # https://docs.aws.amazon.com/AWSSimpleQueueService/latest/APIReference/API_DeleteQueue.html
  gone 300 tables || :
  gone 300 streams || :
  gone 120 queues || :
  # An instance that was told to end is listed as running for some seconds more.
  gone 300 instances || :
  if [ -x "$BIN/proof-buses" ]; then
    gone 120 buses_v2 || :
  fi

  # AWS Lambda writes the last lines of a function after the function is deleted, and makes
  # the log group anew when it is gone: the run of 2026-12-29 left one that way. The log
  # groups are deleted again, until none came back for half a minute, for two minutes at most.
  quiet=0
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    again=$(log_groups)
    if [ -z "$again" ]; then
      quiet=$((quiet + 1))
      if [ "$quiet" -ge 3 ]; then break; fi
    else
      quiet=0
      for name in $again; do
        try aws logs delete-log-group --log-group-name "$name"
      done
    fi
    sleep "$GONE_PAUSE"
  done

  # A bucket behind an access point is deleted after the access point.
  if [ -n "$(access_points)" ]; then
    say "wait until the Multi-Region Access Points are deleted"
    gone 1500 access_points || :
  fi
  # An access point goes before its bucket.
  for name in $(plain_access_points); do
    say "delete the access point $name"
    try aws s3control delete-access-point --account-id "$ACCOUNT" --name "$name"
  done
  for name in $(directory_buckets); do
    say "delete the directory bucket $name"
    empty_bucket "$name"
    try aws s3api delete-bucket --bucket "$name"
  done
  for name in $(buckets); do
    say "delete the bucket $name"
    empty_bucket "$name"
    try aws s3api delete-bucket --bucket "$name"
  done

  for id in $(distributions); do
    say "wait until the distribution $id is disabled everywhere"
    try aws cloudfront wait distribution-deployed --id "$id"
    delete_with_etag distribution "$id"
  done
  for id in $(key_groups); do
    delete_with_etag key-group "$id"
  done
  for id in $(public_keys); do
    delete_with_etag public-key "$id"
  done
  for id in $(origin_access_controls); do
    delete_with_etag origin-access-control "$id"
  done

  if [ -n "$(caches)" ]; then
    say "wait until the caches are deleted"
    gone 1200 caches || :
  fi
  for name in $(cache_groups); do
    try aws elasticache delete-user-group --user-group-id "$name"
  done
  if [ -n "$(cache_groups)" ]; then
    gone 300 cache_groups || :
  fi
  for name in $(cache_users); do
    try aws elasticache delete-user --user-id "$name"
  done
  # A user is listed while it is being deleted: the run of 2026-12-29 found it there
  # right after the call.
  if [ -n "$(cache_users)" ]; then
    gone 300 cache_users || :
  fi

  if [ -n "$(clusters)" ]; then
    say "wait until the clusters are deleted"
    gone 1800 clusters || :
  fi
  for name in $(cluster_acls); do
    try aws memorydb delete-acl --acl-name "$name"
  done
  if [ -n "$(cluster_acls)" ]; then
    gone 300 cluster_acls || :
  fi
  for name in $(cluster_users); do
    try aws memorydb delete-user --user-name "$name"
  done
  if [ -n "$(cluster_users)" ]; then
    gone 300 cluster_users || :
  fi
  for name in $(cluster_subnets); do
    try aws memorydb delete-subnet-group --subnet-group-name "$name"
  done

  if [ -n "$(databases)" ]; then
    say "wait until the databases are deleted"
    gone 1500 databases || :
  fi

  # A security group goes when nothing stands in it any more: the database is deleted by
  # now, and Lambda lets go of the network interface of a function in a VPC some time
  # after the function, up to half an hour.
  if [ -n "$(security_groups)" ]; then
    say "delete the security groups"
    gone 2100 delete_security_groups || :
  fi
}

# delete_security_groups: tries each, and prints those that are still there.
# shellcheck disable=SC2317  # called by name, through `gone`
delete_security_groups() {
  for id in $(security_groups); do
    aws ec2 delete-security-group --group-id "$id" >/dev/null 2>&1 || :
  done
  security_groups
}

# --- what is left -----------------------------------------------------------------------

# left REGION: asks every kind once more. Sets LEFT_ANY when something is there, and adds
# to $UNCHECKED every kind that could not be asked, which is as red as something left.
LEFT_ANY=0
UNCHECKED=$OUT/teardown.unchecked
: >"$UNCHECKED"
left() {
  for kind in $KINDS; do
    if asked "$kind"; then
      found=$(printf '%s' "$asked_found" | tr '\n' ' ' | scrub)
      if [ -n "$found" ]; then
        warn "left in $1, $kind: $found"
        record teardown "nothing left in $1: $kind" FAILED "$found"
        LEFT_ANY=1
      fi
    else
      warn "NOT CHECKED in $1, $kind: $asked_failed"
      record teardown "nothing left in $1: $kind" FAILED "not checked: the call failed. By hand: $(by_hand "$kind")"
      printf '%s\t%s\n' "$1" "$kind" >>"$UNCHECKED"
    fi
  done
}

# A sweep of everything asks EventBridgeV2 through a program of the proof.
if [ "$ALL" = yes ] && [ ! -x "$BIN/proof-buses" ] && command -v blood >/dev/null 2>&1; then
  build_programs buses || warn "proof.buses.main was not built: the event buses of EventBridgeV2 will be named as not checked"
fi

HOME_REGION=$AWS_REGION
for region in $REGIONS; do
  in_region "$region"
  if [ "$CHECK_ONLY" = no ]; then
    say "delete what is named $P... in $region"
    delete_everything
  fi
  say "what is left of $P... in $region"
  left "$region"
  GLOBALS=no
done
in_region "$HOME_REGION"

rm -f "$OUT"/teardown.err "$OUT"/teardown.err.* "$OUT"/teardown.asked "$OUT"/teardown.not-asked "$OUT"/teardown.distribution*.json

if [ -s "$UNCHECKED" ]; then
  warn "THE ACCOUNT IS NOT KNOWN TO BE CLEAN: these could not be asked, so something of the proof may still be there, and may cost."
  warn "Look at each by hand, in the console or with the command, for names that begin with $PREFIX- (and $EXAMPLE):"
  while IFS='	' read -r unchecked_region unchecked_kind; do
    warn "  $unchecked_region: $(by_hand "$unchecked_kind")"
  done <"$UNCHECKED"
  warn "Then run this again with credentials that may list them: an administrator's, or the role of aws-proof/role.yaml."
  rm -f "$UNCHECKED"
  exit 1
fi
rm -f "$UNCHECKED"
if [ "$LEFT_ANY" -ne 0 ]; then
  warn "something of $P... is left: see the lines above"
  exit 1
fi
say "nothing is left: every list was answered, in $(printf '%s' "$REGIONS" | tr -s ' \n' ' ')"
exit 0
