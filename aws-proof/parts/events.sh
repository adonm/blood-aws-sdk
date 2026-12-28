#!/bin/sh
# Part `events` of the proof on AWS itself, read by aws-proof/run.sh: one real event of
# each source that is cheap to set up, sent to the function of aws-proof/events_function,
# which reads it with the structure aws.lambda_runtime has for it and writes it to its log
# as it came.
#
# For each source a check passes when the function was handed the event and its structure
# read it (the line PROOF-EVENT-TYPED of its log). The event as Lambda handed it over (the
# line PROOF-EVENT-RAW) is saved as $OUT/events/SOURCE.jsonl, one event a line, with the id
# of the account replaced: what AWS really sends, to become fixtures of the tests, which
# so far read samples AWS publishes (docs/project/limits.md).
#
# The sources: Amazon SQS, Amazon SNS, Amazon S3 notifications, DynamoDB Streams, Kinesis
# Data Streams, an EventBridge rule, EventBridge Scheduler, a CloudWatch Logs subscription,
# an HTTP API of API Gateway and a function URL. Left out, and why: an Application Load
# Balancer (it bills by the hour from its first minute, needs two subnets and takes minutes
# to come up) and a REST API of API Gateway (six calls to make one; the event of an HTTP
# API is the one the structures of 1.3.0 read).
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

EV=$NAME-ev
WORK=$OUT/events-work
mkdir -p "$WORK"
SINCE=$(now_ms)

package_events() {
  build_baws
  "$BIN/baws" lambda package proof.events_function.main --project "$ROOT" --arch x86_64 --out "$WORK/events.zip"
}

# function_for KIND: the function of one source, and its ARN on standard output.
function_for() {
  create_function "$EV-$1" "$WORK/events.zip" x86_64 "EVENT_KIND=$1" >"$WORK/$1.function"
  tail -n 1 "$WORK/$1.function"
}

# allow KIND PRINCIPAL SOURCE_ARN: lets a service invoke the function of a source, for
# events of that one resource.
allow() {
  aws lambda add-permission --function-name "$EV-$1" --statement-id "$1" --action lambda:InvokeFunction \
    --principal "$2" --source-arn "$3" --query Statement --output text >/dev/null
}

# mapped KIND SOURCE_ARN [OPTION...]: an event source mapping of one record a batch, and
# the wait until Lambda polls.
mapped() {
  mapped_kind=$1
  mapped_arn=$2
  shift 2
  uuid=$(aws lambda create-event-source-mapping --function-name "$EV-$mapped_kind" --event-source-arn "$mapped_arn" \
    --batch-size 1 "$@" --query UUID --output text)
  until_says 180 5 Enabled aws lambda get-event-source-mapping --uuid "$uuid" --query State --output text
}

# captured KIND SECONDS [EVENTS]: waits for the event in the log of the function, saves it
# and fails unless the structure read it. EVENTS is how many are expected at least.
captured() {
  group=/aws/lambda/$EV-$1
  wanted=${3:-1}
  end=$(($(date +%s) + $2))
  while :; do
    raw=$(log_lines "$group" "$SINCE" "PROOF-EVENT-RAW $1" | grep "PROOF-EVENT-RAW $1 " || :)
    count=$(printf '%s' "$raw" | grep -c . || :)
    if [ "$count" -ge "$wanted" ]; then
      break
    fi
    if [ "$(date +%s)" -ge "$end" ]; then
      echo "$count of $wanted events of $1 reached the function within $2 seconds" >&2
      [ "$count" -gt 0 ] || return 1
      break
    fi
    sleep 5
  done
  printf '%s\n' "$raw" | sed "s/^.*PROOF-EVENT-RAW $1 //" | scrub >"$OUT/events/$1.jsonl"
  # What was saved is JSON, one event a line.
  jq -c . <"$OUT/events/$1.jsonl" >/dev/null
  echo "saved $count events of $1 as events/$1.jsonl:"
  cut -c 1-400 <"$OUT/events/$1.jsonl"
  # The structure read each of them: one line of the handler for each event.
  typed=$(wait_for_log "$group" "$SINCE" "PROOF-EVENT-TYPED $1" 30 | grep "PROOF-EVENT-TYPED $1 " || :)
  printf '%s\n' "$typed" | scrub
  read_count=$(printf '%s' "$typed" | grep -c . || :)
  if [ "$read_count" -lt "$count" ]; then
    echo "the structure read $read_count of $count events of $1: the others are InvalidEvent in the log of the function" >&2
    log_lines "$group" "$SINCE" "InvalidEvent" | scrub >&2
    return 1
  fi
  [ "$count" -ge "$wanted" ]
}

ev_sqs() {
  function_for sqs
  url=$(aws sqs create-queue --queue-name "$EV" --query QueueUrl --output text)
  arn=$(aws sqs get-queue-attributes --queue-url "$url" --attribute-names QueueArn --query Attributes.QueueArn --output text)
  mapped sqs "$arn"
  aws sqs send-message --queue-url "$url" --message-body '{"proof":"sqs","text":"Hello from Blood"}' \
    --message-attributes '{"kind":{"DataType":"String","StringValue":"proof"},"count":{"DataType":"Number","StringValue":"1"},"bytes":{"DataType":"Binary","BinaryValue":"AAEC"}}' \
    --query MessageId --output text
  captured sqs 120
}

ev_sns() {
  fn=$(function_for sns)
  topic=$(aws sns create-topic --name "$EV" --query TopicArn --output text)
  allow sns sns.amazonaws.com "$topic"
  aws sns subscribe --topic-arn "$topic" --protocol lambda --notification-endpoint "$fn" --query SubscriptionArn --output text
  aws sns publish --topic-arn "$topic" --subject "A proof" --message '{"proof":"sns","text":"Hello from Blood"}' \
    --message-attributes '{"kind":{"DataType":"String","StringValue":"proof"},"bytes":{"DataType":"Binary","BinaryValue":"AAEC"}}' \
    --query MessageId --output text
  # A second one without a subject and without attributes: what SNS says for what is not there.
  aws sns publish --topic-arn "$topic" --message 'plain text' --query MessageId --output text
  captured sns 120 2
}

ev_s3() {
  fn=$(function_for s3)
  bucket=$EV
  if [ "$AWS_REGION" = us-east-1 ]; then
    aws s3api create-bucket --bucket "$bucket" >/dev/null
  else
    aws s3api create-bucket --bucket "$bucket" --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
  fi
  aws s3api wait bucket-exists --bucket "$bucket"
  allow s3 s3.amazonaws.com "arn:aws:s3:::$bucket"
  # S3 checks that it may invoke the function when the notification is set, and the
  # permission above takes a moment to hold.
  jq -nc --arg fn "$fn" '{LambdaFunctionConfigurations: [{Id: "proof", LambdaFunctionArn: $fn, Events: ["s3:ObjectCreated:*", "s3:ObjectRemoved:*"]}]}' >"$WORK/s3-notification.json"
  retry 6 5 aws s3api put-bucket-notification-configuration --bucket "$bucket" --notification-configuration "file://$WORK/s3-notification.json"
  printf 'Hello from Blood\n' >"$WORK/s3-object.txt"
  # A key with a space and a plus sign: S3 writes the key URL-encoded in its event.
  aws s3api put-object --bucket "$bucket" --key 'fixtures/hello world+plus.txt' --body "$WORK/s3-object.txt" --query ETag --output text
  sleep 2
  aws s3api delete-object --bucket "$bucket" --key 'fixtures/hello world+plus.txt'
  captured s3 120 2
}

ev_dynamodb() {
  function_for dynamodb
  stream=$(aws dynamodb create-table --table-name "$EV" --billing-mode PAY_PER_REQUEST \
    --attribute-definitions AttributeName=id,AttributeType=S --key-schema AttributeName=id,KeyType=HASH \
    --stream-specification StreamEnabled=true,StreamViewType=NEW_AND_OLD_IMAGES \
    --query TableDescription.LatestStreamArn --output text)
  aws dynamodb wait table-exists --table-name "$EV"
  mapped dynamodb "$stream" --starting-position TRIM_HORIZON
  # An insert, a change and a removal, with each type of attribute a stream record can hold.
  aws dynamodb put-item --table-name "$EV" --item \
    '{"id":{"S":"proof"},"n":{"N":"1.5"},"b":{"B":"AAEC"},"flag":{"BOOL":true},"none":{"NULL":true},"list":{"L":[{"S":"a"},{"N":"2"}]},"map":{"M":{"k":{"S":"v"}}},"ss":{"SS":["a","b"]},"ns":{"NS":["1","2"]},"bs":{"BS":["AAEC"]}}'
  aws dynamodb update-item --table-name "$EV" --key '{"id":{"S":"proof"}}' --update-expression 'SET n = :n' --expression-attribute-values '{":n":{"N":"2"}}'
  aws dynamodb delete-item --table-name "$EV" --key '{"id":{"S":"proof"}}'
  captured dynamodb 180 3
}

ev_kinesis() {
  function_for kinesis
  aws kinesis create-stream --stream-name "$EV" --shard-count 1
  aws kinesis wait stream-exists --stream-name "$EV"
  arn=$(aws kinesis describe-stream-summary --stream-name "$EV" --query StreamDescriptionSummary.StreamARN --output text)
  mapped kinesis "$arn" --starting-position TRIM_HORIZON
  # "Hello from Blood", as the Base64 the AWS CLI takes a blob in.
  aws kinesis put-record --stream-name "$EV" --partition-key proof --data SGVsbG8gZnJvbSBCbG9vZA== --query SequenceNumber --output text
  captured kinesis 180
}

ev_eventbridge() {
  fn=$(function_for eventbridge)
  rule=$(aws events put-rule --name "$EV" --event-pattern "{\"source\":[\"blood-aws.proof\"],\"detail-type\":[\"$EV\"]}" \
    --query RuleArn --output text)
  allow eventbridge events.amazonaws.com "$rule"
  aws events put-targets --rule "$EV" --targets "Id=proof,Arn=$fn" --query FailedEntryCount --output text
  # A new rule matches some seconds after it was put: the event is put until one arrives.
  jq -nc --arg type "$EV" --arg rule "$rule" \
    '[{Source: "blood-aws.proof", DetailType: $type, Detail: "{\"proof\":\"eventbridge\",\"nothing\":null,\"list\":[1,2]}", Resources: [$rule]}]' >"$WORK/eventbridge-entries.json"
  for _ in 1 2 3 4; do
    aws events put-events --entries "file://$WORK/eventbridge-entries.json" --query 'Entries[0].EventId' --output text
    sleep 20
    if [ -n "$(log_lines "/aws/lambda/$EV-eventbridge" "$SINCE" "PROOF-EVENT-RAW eventbridge")" ]; then
      break
    fi
  done
  captured eventbridge 60
}

ev_scheduler() {
  fn=$(function_for scheduler)
  # Once, a minute and a half from now: a schedule fires within its minute.
  at=$(date -u -d '+90 seconds' +%Y-%m-%dT%H:%M:%S)
  jq -nc --arg fn "$fn" --arg role "arn:aws:iam::$(account):role/$PREFIX-scheduler" '{Arn: $fn, RoleArn: $role}' >"$WORK/scheduler-target.json"
  aws scheduler create-schedule --name "$EV" --schedule-expression "at($at)" --schedule-expression-timezone UTC \
    --flexible-time-window Mode=OFF --action-after-completion DELETE \
    --target "file://$WORK/scheduler-target.json" --query ScheduleArn --output text
  captured scheduler 300
}

ev_logs() {
  fn=$(function_for logs)
  source_group=$EV-source
  aws logs create-log-group --log-group-name "$source_group"
  aws logs put-retention-policy --log-group-name "$source_group" --retention-in-days 1
  aws logs create-log-stream --log-group-name "$source_group" --log-stream-name proof
  allow logs logs.amazonaws.com "arn:aws:logs:$AWS_REGION:$(account):log-group:$source_group:*"
  retry 6 5 aws logs put-subscription-filter --log-group-name "$source_group" --filter-name proof --filter-pattern '' --destination-arn "$fn"
  # A subscription takes a moment to hold: what is written before that is not sent on.
  sleep 10
  jq -nc --argjson at "$(now_ms)" '[{timestamp: $at, message: "[INFO] Hello from Blood"}, {timestamp: $at, message: "{\"proof\":\"logs\"}"}]' >"$WORK/log-events.json"
  aws logs put-log-events --log-group-name "$source_group" --log-stream-name proof --log-events "file://$WORK/log-events.json" >/dev/null
  captured logs 180
}

ev_httpapi() {
  fn=$(function_for httpapi)
  # "Quick create": one call makes the API, a route for everything and a stage that deploys
  # itself, with the function behind it and the payload format 2.0.
  # https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-develop.html
  # The name is what the role is held to: it may make an API named blood-aws-proof-... and
  # delete one that is named so (aws-proof/role.yaml), and nothing else of API Gateway.
  aws apigatewayv2 create-api --name "$EV" --protocol-type HTTP --target "$fn" >"$WORK/httpapi.json"
  id=$(jq -r .ApiId "$WORK/httpapi.json")
  endpoint=$(jq -r .ApiEndpoint "$WORK/httpapi.json")
  allow httpapi apigateway.amazonaws.com "arn:aws:execute-api:$AWS_REGION:$(account):$id/*"
  retry 12 5 answered_200 "$endpoint/proof/path%20with%20space?name=Blood&name=again&empty=" --header 'Cookie: a=1; b=2' --header 'X-Proof: one' --header 'X-Proof: two'
  captured httpapi 60
}

ev_furl() {
  function_for furl
  url=$(aws lambda create-function-url-config --function-name "$EV-furl" --auth-type NONE --query FunctionUrl --output text)
  aws lambda add-permission --function-name "$EV-furl" --statement-id url --action lambda:InvokeFunctionUrl \
    --principal '*' --function-url-auth-type NONE --query Statement --output text >/dev/null
  aws lambda add-permission --function-name "$EV-furl" --statement-id url-invoke --action lambda:InvokeFunction \
    --principal '*' --invoked-via-function-url --query Statement --output text >/dev/null
  retry 12 5 answered_200 "${url%/}/proof/path?name=Blood" --request POST --header 'Content-Type: application/json' --data '{"proof":"furl"}'
  captured furl 60
}

# answered_200 URL [CURL OPTION...]: true when curl is answered with the status 200.
answered_200() {
  answered_url=$1
  shift
  status=$(curl --silent --show-error --max-time 30 --output "$WORK/http.body" --write-out '%{http_code}' "$@" "$answered_url") || status=none
  echo "HTTP $status"
  [ "$status" = 200 ]
}

check "package the function of the events" package_events
check "Amazon SQS" ev_sqs
check "Amazon SNS" ev_sns
check "Amazon S3 notifications" ev_s3
check "DynamoDB Streams" ev_dynamodb
check "Kinesis Data Streams" ev_kinesis
check "an EventBridge rule" ev_eventbridge
check "EventBridge Scheduler" ev_scheduler
check "a CloudWatch Logs subscription" ev_logs
check "an HTTP API of API Gateway" ev_httpapi
check "a function URL" ev_furl
skip "an Application Load Balancer" "not cheap to set up: it bills from its first minute, needs two subnets and takes minutes to come up"
skip "a REST API of API Gateway" "left out: six calls to make one"
