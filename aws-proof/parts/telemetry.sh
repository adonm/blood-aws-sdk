#!/bin/sh
# Part `telemetry` of the proof on AWS itself, read by aws-proof/run.sh: the sampler of
# aws.xray_sampler against AWS X-Ray, and a trace of aws.otel read back from X-Ray.
#
# The run makes a sampling rule of its own, which matches the service blood-aws-example
# and nothing else. proof.xray.main then drives the sampler: it has to fetch the rules of
# the account, decide by the new one, report what it decided and take the quota X-Ray
# answers with. The program of the guide's page on telemetry (telemetry.example.main) then
# asks the sampler the same way, lists the queues of Amazon SQS under a span and sends the
# trace over OTLP to a collector on this machine: the AWS Distro for OpenTelemetry
# Collector, which hands it to X-Ray (PutTraceSegments). The trace is then read back with
# GetTraceSummaries and BatchGetTraces.
# https://docs.aws.amazon.com/xray/latest/devguide/xray-api-sendingdata.html says that
# X-Ray takes a trace id of the W3C's form, which is what aws.otel makes.
#
# The collector runs in Docker, and gets the credentials of the run in its environment.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

RULE=$NAME
SERVICE=blood-aws-example
WORK=$OUT/telemetry
COLLECTOR=$PREFIX-collector
# https://github.com/aws-observability/aws-otel-collector/releases
COLLECTOR_IMAGE=${PROOF_COLLECTOR_IMAGE:-public.ecr.aws/aws-observability/aws-otel-collector:v0.52.0}
mkdir -p "$WORK"
build_programs xray

build_example() {
  "$ROOT/scripts/telemetry.sh" pkg fetch
  "$ROOT/scripts/telemetry.sh" build telemetry.example.main -o "$BIN/telemetry-example"
}

collector_up() {
  mkdir -p "$WORK/collector"
  sed "s/@REGION@/$AWS_REGION/" "$ROOT/aws-proof/collector.yaml" >"$WORK/collector/config.yaml"
  # The collector of the image runs as a user of its own.
  chmod 755 "$OUT" "$WORK" "$WORK/collector"
  chmod 644 "$WORK/collector/config.yaml"
  docker rm --force "$COLLECTOR" >/dev/null 2>&1 || :
  docker run --detach --name "$COLLECTOR" --publish 127.0.0.1:4318:4318 \
    --env AWS_REGION --env AWS_ACCESS_KEY_ID --env AWS_SECRET_ACCESS_KEY --env AWS_SESSION_TOKEN \
    --volume "$WORK/collector:/etc/proof:ro" "$COLLECTOR_IMAGE" --config /etc/proof/config.yaml
  # Its OTLP receiver answers a GET with 405: it listens.
  retry 30 2 collector_listens || {
    docker logs "$COLLECTOR" >&2 || :
    return 1
  }
}

collector_listens() {
  code=$(curl --silent --noproxy '*' --max-time 2 --output /dev/null --write-out '%{http_code}' http://127.0.0.1:4318/v1/traces) || return 1
  [ "$code" != 000 ]
}

traced() {
  OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318 "$BIN/telemetry-example" >"$WORK/example.out" 2>&1 || {
    cat "$WORK/example.out"
    return 1
  }
  head -n 12 "$WORK/example.out"
  grep -q "the trace is recorded, by the rule $RULE" "$WORK/example.out"
  grep -Eq 'the collector took [1-9][0-9]* spans' "$WORK/example.out"
  # The collector sends what it has every two seconds. What its log says of X-Ray is shown
  # here and decides nothing: the next check reads the trace back.
  sleep 15
  docker logs "$COLLECTOR" >"$OUT/logs/telemetry-collector.log" 2>&1 || :
  grep -Ei 'error|refused|dropp' "$OUT/logs/telemetry-collector.log" | head -n 20 || :
}

collector_down() {
  docker logs "$COLLECTOR" >"$OUT/logs/telemetry-collector.log" 2>&1 || :
  docker rm --force "$COLLECTOR"
}

check "build the program of the guide's page on telemetry" build_example
check "a sampling rule of the run" "$BIN/proof-xray" create-rule "$RULE" "$SERVICE"
check "the sampler: the rules of the account, a report, a quota" "$BIN/proof-xray" sample "$RULE" "$SERVICE"
if command -v docker >/dev/null 2>&1; then
  check "the AWS Distro for OpenTelemetry Collector, on this machine" collector_up
  check "a trace, sampled by the rule and sent to the collector" traced
  check "the trace, read back from X-Ray with BatchGetTraces" "$BIN/proof-xray" traces "$SERVICE"
  check "stop the collector" collector_down
else
  skip "a trace sent through a collector and read back from X-Ray" "no docker on this machine"
fi
check "delete the sampling rule" "$BIN/proof-xray" delete-rule "$RULE"
