#!/bin/sh
# Part `lambda` of the proof on AWS itself, read by aws-proof/run.sh: the function and the
# extension of examples/, packaged by `baws lambda package` and run by AWS Lambda.
#
# What it shows that no emulator did (docs/project/limits.md, "Not verified against AWS
# itself"): that Lambda takes the archives, starts the programs on x86-64 and on arm64 and
# reads their answers; what a failure of the handler, an event it does not read and a
# function that cannot start look like to a caller; that Lambda passes a streamed answer
# on, through InvokeWithResponseStream and through a function URL, and what a stream that
# is cut ends with; that a throttled Invoke is sent again; and that Lambda starts an
# extension from a layer, sends it telemetry (platform.report with its metrics) and tells
# it of the shutdown.
#
# The function URL has the auth type NONE for the minutes of the run: whoever has its
# address is greeted by the function, which reads nothing and calls nothing.
# https://docs.aws.amazon.com/lambda/latest/dg/urls-auth.html
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

FN=$NAME-fn
FN_ARM=$NAME-fn-arm
FN_STREAM=$NAME-fn-stream
FN_BROKEN=$NAME-fn-broken
FN_EXT=$NAME-fn-ext
LAYER=$NAME-watcher
WORK=$OUT/lambda
mkdir -p "$WORK"

# The musl for arm64 on a machine that is x86-64: see scripts/check-lambda.sh.
ARM64=yes
ARM64_SYSROOT=${PROOF_ARM64_SYSROOT:-}
if [ "$(uname -m)" = x86_64 ] && [ -z "$ARM64_SYSROOT" ]; then
  ARM64=no
fi

package() {
  build_baws
  "$BIN/baws" lambda package examples.lambda_function.main --project "$ROOT" --arch x86_64 --out "$WORK/function-x86_64.zip"
  "$BIN/baws" lambda package examples.lambda_extension.main --project "$ROOT" --arch x86_64 --extension watcher --out "$WORK/extension-x86_64.zip"
  if [ "$ARM64" = yes ]; then
    if [ -n "$ARM64_SYSROOT" ]; then
      BLOOD_MUSL_SYSROOT=$ARM64_SYSROOT "$BIN/baws" lambda package examples.lambda_function.main --project "$ROOT" --arch arm64 --out "$WORK/function-arm64.zip"
    else
      "$BIN/baws" lambda package examples.lambda_function.main --project "$ROOT" --arch arm64 --out "$WORK/function-arm64.zip"
    fi
  fi
  ls -l "$WORK"
}

create() {
  create_function "$FN" "$WORK/function-x86_64.zip" x86_64 "GREETING=Hello"
  create_function "$FN_STREAM" "$WORK/function-x86_64.zip" x86_64 "GREETING=Hello,GREETING_MODE=stream"
  # No GREETING: the function tells Lambda that it cannot start.
  create_function "$FN_BROKEN" "$WORK/function-x86_64.zip" x86_64
  if [ "$ARM64" = yes ]; then
    create_function "$FN_ARM" "$WORK/function-arm64.zip" arm64 "GREETING=Hello"
  fi
  layer=$(aws lambda publish-layer-version --layer-name "$LAYER" --zip-file "fileb://$WORK/extension-x86_64.zip" \
    --compatible-runtimes provided.al2023 --compatible-architectures x86_64 --query LayerVersionArn --output text)
  create_function "$FN_EXT" "$WORK/function-x86_64.zip" x86_64 "GREETING=Hello,WATCHER_TELEMETRY=1" "$layer"

  url=$(aws lambda create-function-url-config --function-name "$FN_STREAM" --auth-type NONE \
    --invoke-mode RESPONSE_STREAM --query FunctionUrl --output text)
  # Both statements, as a function URL made since October 2025 needs them.
  aws lambda add-permission --function-name "$FN_STREAM" --statement-id url --action lambda:InvokeFunctionUrl \
    --principal '*' --function-url-auth-type NONE --query Statement --output text
  aws lambda add-permission --function-name "$FN_STREAM" --statement-id url-invoke --action lambda:InvokeFunction \
    --principal '*' --invoked-via-function-url --query Statement --output text
  printf '%s\n' "$url" >"$STATE/lambda-url"
  echo "the function URL is made"
}

# by_url PATH: asks the function URL with curl, which shows the answer as it arrives. The
# status is in $WORK/url.status, curl's own in $WORK/url.curl, the body in $WORK/url.body.
by_url() {
  url=$(cat "$STATE/lambda-url")
  curl_status=0
  curl --silent --show-error --no-buffer --max-time 60 --dump-header "$WORK/url.headers" \
    --output "$WORK/url.body" --write-out '%{http_code}' "${url%/}$1" >"$WORK/url.status" 2>"$WORK/url.err" || curl_status=$?
  echo "$curl_status" >"$WORK/url.curl"
  echo "curl ended with $curl_status, HTTP $(cat "$WORK/url.status"), $(wc -c <"$WORK/url.body") bytes:"
  cat "$WORK/url.body"
  echo
}

url_streams() {
  # The address of a new function URL is not known everywhere at once.
  retry 12 5 by_url_is_200 '/hello?name=Blood'
  grep -i '^content-type: text/plain' "$WORK/url.headers"
  grep -q '^Hello Blood$' "$WORK/url.body"
  grep -q '^this is ' "$WORK/url.body"
  # Lambda sends a streamed answer in chunks, with no length ahead of it.
  grep -i '^transfer-encoding: chunked' "$WORK/url.headers" || echo "(no Transfer-Encoding header: HTTP/2?)"
}

by_url_is_200() {
  by_url "$1"
  [ "$(cat "$WORK/url.status")" = 200 ]
}

url_fails() {
  # A failure before the first byte: the caller gets a status of Lambda's, 502.
  by_url '/fail'
  status=$(cat "$WORK/url.status")
  [ "$status" = 502 ] || {
    echo "a function that fails before it writes answered HTTP $status, and 502 was expected" >&2
    return 1
  }
}

url_is_cut() {
  # A failure after the first bytes: the status 200 went out with them, so the caller can
  # only be told by a stream that does not end as one has to. curl says so with a status
  # of its own (18: the transfer ended early; 92 and 56: the stream was reset).
  by_url '/cut?name=Blood'
  grep -q '^Hello ' "$WORK/url.body"
  if grep -q 'Blood' "$WORK/url.body"; then
    echo "what the function writes after its failure arrived" >&2
    return 1
  fi
  curl_said=$(cat "$WORK/url.curl")
  if [ "$curl_said" -eq 0 ]; then
    echo "curl took the stream that was cut for a whole answer: Lambda ended it as one" >&2
    return 1
  fi
  echo "curl was told that the stream was cut: its status $curl_said ($(cat "$WORK/url.err"))"
}

EXT_SINCE=$(now_ms)

extension_runs() {
  # Three invocations with a pause: Lambda sends the report of one invocation with the
  # next event, or when its buffer is due.
  for n in 1 2 3; do
    "$BIN/proof-invoke" buffered "$FN_EXT"
    sleep 3
    echo "invocation $n done"
  done
  # What an extension writes goes to the log of its function.
  wait_for_log "/aws/lambda/$FN_EXT" "$EXT_SINCE" "[watcher] registered beside" 90
}

extension_telemetry() {
  # 200 from the Telemetry API: Lambda delivers. 202 would be the emulator's "not here".
  wait_for_log "/aws/lambda/$FN_EXT" "$EXT_SINCE" "[watcher] telemetry: Lambda sends it to" 60
  # platform.report with its metrics, as the extension read them: `report ID: N ms, M MB of 128`.
  reports=$(wait_for_log "/aws/lambda/$FN_EXT" "$EXT_SINCE" "[watcher] report" 120)
  printf '%s\n' "$reports"
  printf '%s\n' "$reports" | grep -Eq '\[watcher\] report [0-9a-f-]{36}: [0-9.]+ ms, [1-9][0-9]* MB of 128'
}

extension_shutdown() {
  # Lambda ends an environment it no longer needs, and tells its extensions first. A
  # changed configuration makes the environments of the old one unneeded; when Lambda
  # ends them is its own business, so this waits for up to twelve minutes.
  aws lambda update-function-configuration --function-name "$FN_EXT" \
    --description "ended by the proof" --query LastUpdateStatus --output text
  wait_for_log "/aws/lambda/$FN_EXT" "$EXT_SINCE" "[watcher] shutdown (" 720
}

# Not a check: what AWS says to a subscription for telemetry over TCP is not known. AWS's
# reference of the Telemetry API names the protocol "TCP", marks `destination.URI` as
# required and shows no destination for TCP; this package sends the destination of the
# schema AWS publishes for the Logs API, `{"protocol":"TCP","port":N}`, which has no URI
# (docs/project/limits.md). The extension is set to ask for it, and the last line says
# what became of that: taken, with or without events read off the stream, or refused.
# https://docs.aws.amazon.com/lambda/latest/dg/telemetry-api-reference.html
telemetry_over_tcp() {
  tcp_since=$(now_ms)
  aws lambda update-function-configuration --function-name "$FN_EXT" \
    --environment "Variables={GREETING=Hello,WATCHER_TELEMETRY=tcp}" --query LastUpdateStatus --output text
  function_ready "$FN_EXT"
  # An extension Lambda refuses the subscription of ends, and the invocations fail with it.
  for n in 1 2 3; do
    "$BIN/proof-invoke" buffered "$FN_EXT" || echo "invocation $n failed"
    sleep 3
  done
  if taken=$(wait_for_log "/aws/lambda/$FN_EXT" "$tcp_since" "[watcher] telemetry: Lambda sends it to tcp://" 90); then
    printf '%s\n' "$taken"
    if reports=$(wait_for_log "/aws/lambda/$FN_EXT" "$tcp_since" "[watcher] report" 120); then
      printf '%s\n' "$reports"
      echo "AWS Lambda took the subscription over TCP, and the extension read $(printf '%s\n' "$reports" | wc -l | tr -d ' ') reports off the stream"
    else
      echo "AWS Lambda took the subscription over TCP, and the extension read no report off the stream in two minutes"
    fi
    return 0
  fi
  # What the extension and Lambda said instead.
  said=$(log_lines "/aws/lambda/$FN_EXT" "$tcp_since" "[watcher]" | tail -n 5)
  printf '%s\n' "$said"
  echo "AWS Lambda did not take the subscription over TCP: $(printf '%s\n' "$said" | tail -n 1 | cut -c1-300)"
}

check "package the function for x86-64 and arm64, and the extension" package
check "create the functions, the layer and the function URL" create

build_programs invoke
check "x86-64: an event of an HTTP API is answered" "$BIN/proof-invoke" buffered "$FN"
if [ "$ARM64" = yes ]; then
  check "arm64: an event of an HTTP API is answered" "$BIN/proof-invoke" buffered "$FN_ARM"
else
  skip "arm64: an event of an HTTP API is answered" "no musl for arm64 on this machine (PROOF_ARM64_SYSROOT)"
fi
check "an invocation the handler fails" "$BIN/proof-invoke" failure "$FN"
check "an event the handler does not read" "$BIN/proof-invoke" invalid "$FN"
check "the function answers after both" "$BIN/proof-invoke" buffered "$FN"
check "a function that cannot start" "$BIN/proof-invoke" init "$FN_BROKEN"

check "the extension of a layer is started beside the function, and registers" extension_runs
check "the extension is sent telemetry: platform.report with its metrics" extension_telemetry

check "a streamed answer, through InvokeWithResponseStream" "$BIN/proof-invoke" stream "$FN_STREAM"
check "a stream that is cut, through InvokeWithResponseStream" "$BIN/proof-invoke" stream-cut "$FN_STREAM"
check "a streamed answer, through the function URL" url_streams
check "a failure before the first byte, through the function URL" url_fails
check "a stream that is cut, through the function URL" url_is_cut
check "a throttled Invoke is sent three times" "$BIN/proof-invoke" throttle "$FN"

check "the extension is told of the shutdown" extension_shutdown
# Last, since it changes the function the checks above are about.
question "does AWS Lambda take a subscription for telemetry over TCP" telemetry_over_tcp
