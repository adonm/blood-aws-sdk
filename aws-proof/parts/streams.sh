#!/bin/sh
# Part `streams` of the proof on AWS itself, read by aws-proof/run.sh: the answers that come
# as a stream of events, and the calls that send events while they are answered, over
# HTTP/2. The library frames, checks and signs these messages itself, in Blood.
#
# What it shows that nothing did before: a call that goes both ways answered by a service
# at all (Amazon Transcribe: HTTP/2 over TLS, asked for in the handshake, and a chain of
# signed events that a service verified); Kinesis SubscribeToShard over HTTP/2, read as
# fast as it comes and read slowly; Bedrock's streams from a model and not from an
# emulator; a live tail of CloudWatch Logs, whose first message is the output of the call.
#
# It makes a stream of one shard, a log group and a bucket with one object, named
# $NAME-..., and deletes none of them: aws-proof/teardown.sh does, by the prefix, with the
# consumers of the stream. Bedrock, Amazon Polly and Amazon Transcribe keep nothing.
#
# PROOF_BEDROCK_MODEL names the model, or the inference profile, that is asked: by default
# Amazon Nova Micro through the inference profile of the region's part of the world.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

# shellcheck source-path=SCRIPTDIR/.. source=generated.sh
. "$ROOT/aws-proof/generated.sh"

WORK=$OUT/streams
mkdir -p "$WORK"
build_streams

STREAM=$NAME-subscribed
GROUP=$NAME-tail
BUCKET=$NAME-select

case $AWS_REGION in
  us-*) MODEL=us.amazon.nova-micro-v1:0 ;;
  eu-*) MODEL=eu.amazon.nova-micro-v1:0 ;;
  *) MODEL=apac.amazon.nova-micro-v1:0 ;;
esac
MODEL=${PROOF_BEDROCK_MODEL:-$MODEL}

streams() {
  "$BIN/proof-streams" "$@"
}

make_stream() {
  aws kinesis create-stream --stream-name "$STREAM" --shard-count 1
  aws kinesis wait stream-exists --stream-name "$STREAM"
  aws kinesis describe-stream-summary --stream-name "$STREAM" --query 'StreamDescriptionSummary.[StreamStatus,OpenShardCount]' --output text
}

has_stream() {
  if [ ! -e "$STATE/streams-stream" ]; then
    echo "not run: the stream $STREAM was not made" >&2
    return 1
  fi
}

subscribed() {
  has_stream
  streams kinesis "$STREAM" "$NAME-reader"
}

consumer_gone() {
  has_stream
  streams kinesis-gone "$STREAM" "$NAME-leaver"
}

live_tail() {
  aws logs create-log-group --log-group-name "$GROUP"
  aws logs put-retention-policy --log-group-name "$GROUP" --retention-in-days 1
  streams tail "arn:aws:logs:$AWS_REGION:$(account):log-group:$GROUP" "$GROUP"
}

select_content() {
  printf 'id,name\n1,one\n2,two\n3,three\n' >"$WORK/rows.csv"
  if [ "$AWS_REGION" = us-east-1 ]; then
    aws s3api create-bucket --bucket "$BUCKET" >/dev/null
  else
    aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
  fi
  aws s3api put-object --bucket "$BUCKET" --key rows.csv --body "$WORK/rows.csv" --content-type text/csv --query ETag --output text
  streams select "$BUCKET" rows.csv
}

# The model first, once: an account that may not call it leaves the checks of Bedrock out,
# with what Bedrock said. Any other failure of that call is a failure of the first check.
probe_status=0
streams probe "$MODEL" >"$WORK/probe.log" 2>&1 || probe_status=$?
scrub_file "$WORK/probe.log" || :
sed 's/^/   /' "$WORK/probe.log"
if [ "$probe_status" -eq 3 ]; then
  why=$(sed -n '$p' "$WORK/probe.log" | tr '\t' ' ' | cut -c 1-300)
  for left_out in "Bedrock Converse, answered whole" \
    "Bedrock ConverseStream: its events in order, the metadata last" \
    "Bedrock InvokeModelWithResponseStream: chunks of the model's own JSON" \
    "Bedrock: a request refused before its stream, with the error of the model" \
    "Bedrock: a stream closed in the middle, three times, and a call after it"; do
    skip "$left_out" "$why"
  done
else
  check "Bedrock Converse, answered whole" streams converse "$MODEL"
  check "Bedrock ConverseStream: its events in order, the metadata last" streams converse-stream "$MODEL"
  check "Bedrock InvokeModelWithResponseStream: chunks of the model's own JSON" streams invoke-stream "$MODEL"
  check "Bedrock: a request refused before its stream, with the error of the model" streams refused "$MODEL"
  check "Bedrock: a stream closed in the middle, three times, and a call after it" streams stop "$MODEL"
fi

check "Amazon Transcribe over HTTP/2: speech of Amazon Polly sent as signed events, its transcript read" streams transcribe
check "Amazon Transcribe: a call that goes both ways, refused" streams transcribe-refused
question "What does Amazon Transcribe say to a call that stops sending?" streams transcribe-quiet

rm -f "$STATE/streams-stream"
make_stream_kept() {
  make_stream
  : >"$STATE/streams-stream"
}
check "a Kinesis stream of one shard" make_stream_kept
check "Kinesis SubscribeToShard over HTTP/2: read at once, read slowly, read while records are put" subscribed
question "What does a subscription say when its consumer is deregistered?" consumer_gone

check "CloudWatch Logs StartLiveTail: a line written while the tail is open comes down it" live_tail
check "Amazon S3 SelectObjectContent: its events, or the refusal of an account that never had it" select_content
