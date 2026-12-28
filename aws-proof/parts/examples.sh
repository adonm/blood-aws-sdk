#!/bin/sh
# Part `examples` of the proof on AWS itself, read by aws-proof/run.sh: the examples of
# examples/ that need nothing but an account, each run as it is against AWS. An emulator
# answered them so far (scripts/integration.sh).
#
# They make and delete what their doc comments say, named blood-aws-example...; the
# buckets are named by BLOOD_AWS_EXAMPLE_BUCKET, since a bucket name is everybody's. Left
# out: the examples that make IAM roles or a VPC (iam, session, lambda, scheduler, ec2),
# for which the role of the proof has no permission and other parts stand in; bedrock,
# which needs access to a model; load, which is minutes of load.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

WORK=$OUT/examples
mkdir -p "$WORK/presigned"

example() {
  (cd "$ROOT" && blood run "examples.$1.main")
}

# by_curl NAME EXPECTED [CURL OPTION...]: the presigned request of presigned/NAME.curl.
by_curl() {
  curl_name=$1
  curl_expected=$2
  shift 2
  got=$(curl --silent --show-error --max-time 60 --config "$WORK/presigned/$curl_name.curl" \
    --output "$WORK/presigned/$curl_name.out" --write-out '%{http_code}' "$@")
  echo "curl with the presigned URL of $curl_name.curl: HTTP $got"
  [ "$got" = "$curl_expected" ]
}

presigned_by_curl() {
  printf 'put by curl with a presigned URL\n' >"$WORK/presigned/sent"
  (cd "$ROOT" && BLOOD_AWS_EXAMPLE_BUCKET=$NAME-urls blood run examples.s3checks.main -- urls "$WORK/presigned")
  by_curl put 200 --upload-file "$WORK/presigned/sent"
  by_curl get 200
  cmp "$WORK/presigned/sent" "$WORK/presigned/get.out"
  # expired.curl was good for one second.
  sleep 3
  by_curl expired 403
  grep -q AccessDenied "$WORK/presigned/expired.out"
  (cd "$ROOT" && BLOOD_AWS_EXAMPLE_BUCKET=$NAME-urls blood run examples.s3checks.main -- clean)
}

with_bucket() {
  (cd "$ROOT" && BLOOD_AWS_EXAMPLE_BUCKET=$NAME-$1 blood run "examples.$1.main")
}

check "examples.list: SQS ListQueues and DynamoDB ListTables" example list
check "examples.handwritten: AWS KMS, a client written by hand (awsJson1_1)" example handwritten
check "examples.sqs: a queue's life (awsJson1_0)" example sqs
check "examples.dynamodb: a table's life, its waiter (awsJson1_0)" example dynamodb
check "examples.sns: a topic that fans out to a queue (awsQuery)" example sns
check "examples.s3: objects, streams up and down, multipart (restXml)" with_bucket s3
check "examples.s3checks: the checksums of S3, an upload of unknown length" with_bucket s3checks
check "examples.s3checks: presigned URLs, sent by curl" presigned_by_curl
check "examples.signatures: what AWS makes of a signature that is wrong" with_bucket signatures
check "examples.eventbridgev2: an event bus's life (rpcv2Cbor)" example eventbridgev2
