#!/bin/sh
# Deletes what the proof on AWS itself made, and says what is left.
#
#   aws-proof/teardown.sh             # what the run $PROOF_RUN made: blood-aws-proof-$PROOF_RUN...
#   aws-proof/teardown.sh --all       # what any run made: blood-aws-proof-..., and what the
#                                     # examples make, blood-aws-example...
#   aws-proof/teardown.sh --all --check   # deletes nothing: lists what is there
#
# It finds everything by its name, in the account and the region of the credentials, so it
# works after a run that failed anywhere, after one that was cancelled, and twice. It asks
# every service a part of the proof uses, deletes what it finds with the prefix, waits for
# what is deleted slowly (a distribution of CloudFront, a database, a cache, a cluster, a
# Multi-Region Access Point), and then lists what is still there. It ends with the status 0
# when nothing is, and 1 when something is, which it names.
#
# A call that fails is said and does not stop the others: a role that may not ask a service
# is the same as a service with nothing in it, except in the last list, where a service
# that could not be asked is named as not checked.
#
# It needs AWS_REGION, the credentials of the role of aws-proof/role.yaml, the AWS CLI
# version 2 and jq.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)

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
else
  need_run
  P=$NAME
fi
# What the examples name, which only a sweep of everything looks for.
EXAMPLE=blood-aws-example

for tool in aws jq; do
  command -v "$tool" >/dev/null 2>&1 || die "no \`$tool\` command"
done

# try COMMAND...: runs it, and says so when it fails. Never ends the script.
try() {
  "$@" >/dev/null 2>"$OUT/teardown.err" || {
    warn "could not: $* ($(tr '\n' ' ' <"$OUT/teardown.err" | cut -c 1-300))"
    return 0
  }
}

# listed COMMAND...: the words the command prints, one a line; nothing when it fails, and
# the failure is kept for the last list.
NOT_ASKED=$OUT/teardown.not-asked
: >"$NOT_ASKED"
listed() {
  if listed_out=$("$@" 2>"$OUT/teardown.err"); then
    printf '%s\n' "$listed_out" | tr '\t' '\n' | grep -v -e '^None$' -e '^$' || :
  else
    echo "$* ($(tr '\n' ' ' <"$OUT/teardown.err" | cut -c 1-200))" >>"$NOT_ASKED"
  fi
}

# with_prefix: of the names on standard input, those of this teardown.
with_prefix() {
  grep -e "^$P" || :
}

# or_example: the same, and in a sweep of everything also what the examples name: a queue,
# a topic and a table, which is all that the examples of the part `examples` make outside
# Amazon S3.
or_example() {
  if [ "$ALL" = yes ]; then
    grep -e "^$P" -e "^$EXAMPLE" || :
  else
    grep -e "^$P" || :
  fi
}

# gone SECONDS COMMAND...: waits until the command, which lists, prints nothing.
gone() {
  gone_end=$(($(date +%s) + $1))
  shift
  while [ -n "$("$@")" ]; do
    if [ "$(date +%s)" -ge "$gone_end" ]; then
      warn "still there after the wait: $("$@" | tr '\n' ' ')"
      return 0
    fi
    sleep 20
  done
}

# --- what there is, one kind a function: each prints the names or ids it finds ----------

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
buckets() { listed aws s3api list-buckets --query 'Buckets[].Name' --output text | with_prefix; }
tables() { listed aws dynamodb list-tables --query 'TableNames[]' --output text | or_example; }
streams() { listed aws kinesis list-streams --query 'StreamNames[]' --output text | with_prefix; }
rules() { listed aws events list-rules --name-prefix "$P" --query 'Rules[].Name' --output text; }
schedules() { listed aws scheduler list-schedules --name-prefix "$P" --query 'Schedules[].Name' --output text; }
http_apis() {
  listed aws apigatewayv2 get-apis --query 'Items[].[ApiId,Name]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]' 2>/dev/null || :
}
sampling_rules() {
  listed aws xray get-sampling-rules --query 'SamplingRuleRecords[].SamplingRule.RuleName' --output text | with_prefix
}
distributions() {
  listed aws cloudfront list-distributions --query 'DistributionList.Items[].[Id,Comment]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]' 2>/dev/null || :
}
key_groups() {
  listed aws cloudfront list-key-groups --query 'KeyGroupList.Items[].KeyGroup.[Id,KeyGroupConfig.Name]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]' 2>/dev/null || :
}
public_keys() {
  listed aws cloudfront list-public-keys --query 'PublicKeyList.Items[].[Id,Name]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]' 2>/dev/null || :
}
origin_access_controls() {
  listed aws cloudfront list-origin-access-controls --query 'OriginAccessControlList.Items[].[Id,Name]' --output json | jq -r --arg p "$P" '.[]? | select(.[1] | startswith($p)) | .[0]' 2>/dev/null || :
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
access_points() {
  listed aws s3control list-multi-region-access-points --region us-west-2 --account-id "$(account)" --query 'AccessPoints[].Name' --output text | with_prefix
}

# --- deleting ---------------------------------------------------------------------------

# A distribution has to be disabled, and that deployed, before CloudFront deletes it.
disable_distribution() {
  aws cloudfront get-distribution-config --id "$1" >"$OUT/teardown.distribution.json" 2>/dev/null || return 0
  if [ "$(jq -r .DistributionConfig.Enabled "$OUT/teardown.distribution.json")" = true ]; then
    jq '.DistributionConfig | .Enabled = false' "$OUT/teardown.distribution.json" >"$OUT/teardown.distribution.config.json"
    try aws cloudfront update-distribution --id "$1" --if-match "$(jq -r .ETag "$OUT/teardown.distribution.json")" \
      --distribution-config "file://$OUT/teardown.distribution.config.json"
  fi
}

# delete_with_etag KIND ID: the kinds of CloudFront that are deleted with the ETag they
# were last read with.
delete_with_etag() {
  etag=$(aws cloudfront "get-$1" --id "$2" --query ETag --output text 2>/dev/null) || return 0
  try aws cloudfront "delete-$1" --id "$2" --if-match "$etag"
}

empty_bucket() {
  for upload in $(aws s3api list-multipart-uploads --bucket "$1" --query 'Uploads[].[Key,UploadId]' --output json 2>/dev/null | jq -r '.[]? | @base64'); do
    key=$(printf '%s' "$upload" | base64 -d | jq -r '.[0]')
    id=$(printf '%s' "$upload" | base64 -d | jq -r '.[1]')
    try aws s3api abort-multipart-upload --bucket "$1" --key "$key" --upload-id "$id"
  done
  try aws s3 rm "s3://$1" --recursive --only-show-errors
}

delete_everything() {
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
  for name in $(access_points); do
    say "delete the Multi-Region Access Point $name"
    try aws s3control delete-multi-region-access-point --region us-west-2 --account-id "$(account)" --details "Name=$name"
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

  # A bucket behind an access point is deleted after the access point.
  if [ -n "$(access_points)" ]; then
    say "wait until the Multi-Region Access Points are deleted"
    gone 1500 access_points
  fi
  for name in $(buckets); do
    say "delete the bucket $name"
    empty_bucket "$name"
    try aws s3api delete-bucket --bucket "$name"
  done

  if [ -n "$(distributions)" ]; then
    for id in $(distributions); do
      say "wait until the distribution $id is disabled everywhere"
      try aws cloudfront wait distribution-deployed --id "$id"
      delete_with_etag distribution "$id"
    done
  fi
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
    gone 1200 caches
  fi
  for name in $(cache_groups); do
    try aws elasticache delete-user-group --user-group-id "$name"
  done
  if [ -n "$(cache_groups)" ]; then
    gone 300 cache_groups
  fi
  for name in $(cache_users); do
    try aws elasticache delete-user --user-id "$name"
  done

  if [ -n "$(clusters)" ]; then
    say "wait until the clusters are deleted"
    gone 1800 clusters
  fi
  for name in $(cluster_acls); do
    try aws memorydb delete-acl --acl-name "$name"
  done
  if [ -n "$(cluster_acls)" ]; then
    gone 300 cluster_acls
  fi
  for name in $(cluster_users); do
    try aws memorydb delete-user --user-name "$name"
  done
  for name in $(cluster_subnets); do
    try aws memorydb delete-subnet-group --subnet-group-name "$name"
  done

  if [ -n "$(databases)" ]; then
    say "wait until the databases are deleted"
    gone 1500 databases
  fi

  # A security group goes when nothing stands in it any more: the database is deleted by
  # now, and Lambda lets go of the network interface of a function in a VPC some time
  # after the function, up to half an hour.
  if [ -n "$(security_groups)" ]; then
    say "delete the security groups"
    gone 2100 delete_security_groups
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

left() {
  left_any=0
  for kind in functions layers log_groups queues topics buckets tables streams rules schedules http_apis \
    sampling_rules distributions key_groups public_keys origin_access_controls caches cache_groups cache_users \
    clusters cluster_acls cluster_users cluster_subnets databases security_groups access_points; do
    found=$("$kind" | scrub | tr '\n' ' ')
    if [ -n "$found" ]; then
      warn "left, $kind: $found"
      record teardown "nothing left: $kind" FAILED "$found"
      left_any=1
    fi
  done
  if [ -s "$NOT_ASKED" ]; then
    warn "not checked, since these calls failed:"
    sort -u "$NOT_ASKED" | scrub >&2
  fi
  return "$left_any"
}

if [ "$CHECK_ONLY" = no ]; then
  say "delete what is named $P..."
  delete_everything
fi
: >"$NOT_ASKED"
say "what is left of $P..."
if left; then
  say "nothing is left"
  rm -f "$OUT"/teardown.*
  exit 0
fi
rm -f "$OUT"/teardown.err "$OUT"/teardown.distribution*.json
exit 1
