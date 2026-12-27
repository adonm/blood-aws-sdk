#!/bin/sh
# Runs a function written with aws.lambda_runtime the way AWS Lambda runs one, as far as
# that goes without an account: under aws-lambda-rie, the emulator of the Lambda Runtime
# API that AWS publishes (https://github.com/aws/aws-lambda-runtime-interface-emulator).
#
#   scripts/check-lambda.sh             # the function for this machine's processor
#   scripts/check-lambda.sh --arm64     # on x86-64: the arm64 function as well, or fail
#
# The function is examples/lambda_function. The script builds baws, has `baws lambda
# package` write the archive, unpacks it as Lambda does, and starts the emulator on the
# `bootstrap` in it, directly: no Docker, no image. Then it sends events to the emulator as
# `aws lambda invoke` would, and holds each answer against what the function has to say:
#
#   - an event of an HTTP API is answered, twice, by the same process;
#   - an invocation the handler fails is an error of that invocation, and so is an event
#     that is not what the handler reads; the function goes on after both;
#   - an event of several KB and one of about 1 MB are read whole and answered with all
#     that was in them: the emulator hands an event of more than about 2 KB to the
#     function in chunks (`Transfer-Encoding: chunked`), which a small one does not show;
#   - a SIGTERM, which the script sends the function while it waits, ends it with the
#     status 0 (where there is a pgrep to find the function with);
#   - a function that cannot start (no GREETING) tells Lambda why, and ends;
#   - the same function set to stream its answer (GREETING_MODE=stream, response streaming,
#     new in 1.4.0) sends the head of an HTTP answer, eight bytes of 0 and the body, which
#     the emulator takes and hands over whole; a failure before the first byte is the
#     error of its invocation; a stream that fails after its first bytes ends with the
#     trailers that say so, and the function serves the next event on the same
#     connection. The emulator hands over what was written before the failure and says
#     nothing of the trailers: that Lambda reads them is not checked here.
#
# This is the emulator, not the service: nothing here runs on AWS Lambda. What the emulator
# does not have - the sandbox of Lambda, its freezing of a function between invocations,
# the limits of the service - is not checked here, and the SIGTERM is this script's.
#
# The emulator is one program, fetched from the release $RIE_TAG below into a temporary
# directory and held against the SHA-256 written here before it is run. AWS_LAMBDA_RIE
# names a copy that is on the machine already; it is held against the same sum.
#
# The function is a program that needs no C library, which Blood links with the musl of
# the machine: the package musl-dev on Debian and Ubuntu, or the directory
# BLOOD_MUSL_SYSROOT names.
#
# On x86-64 the function for arm64 is checked too when there is a way to: it is built with
# the musl for aarch64 under the directory LAMBDA_CHECK_ARM64_SYSROOT names (one that has
# usr/lib/aarch64-linux-musl/crt1.o: the unpacked musl-dev of Debian or Ubuntu for arm64),
# given to that one build as its BLOOD_MUSL_SYSROOT, and run by qemu-aarch64-static or
# qemu-aarch64 under the same emulator. Without one of the two that part is left out, and
# said; with --arm64 it has to run. The link also needs the compiler's files for arm64
# (crtbeginT.o, libgcc): libgcc-13-dev-arm64-cross on Ubuntu 24.04.
#
# It needs Linux, blood on PATH or in ~/.blood/bin, curl, unzip, awk, sed, tr and cmp. LAMBDA_CHECK_PORT
# (default 9871) and the port after it must be free on 127.0.0.1.
set -eu

RIE_TAG=v1.38
RIE_SHA256_x86_64=5ccd1df155e92aa3eb055e60fba492afdebf424626a7983b13a39aa5c2b71616
RIE_SHA256_arm64=65ade4687c22c308ff7acac6974d088d8aafaadea59e61985a083bad86f921d2
RIE_URL=https://github.com/aws/aws-lambda-runtime-interface-emulator/releases/download

need_arm64=no
case $# in
  0) ;;
  1)
    if [ "$1" != --arm64 ]; then
      echo "usage: check-lambda.sh [--arm64]" >&2
      exit 2
    fi
    need_arm64=yes
    ;;
  *)
    echo "usage: check-lambda.sh [--arm64]" >&2
    exit 2
    ;;
esac

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH
PORT=${LAMBDA_CHECK_PORT:-9871}
API_PORT=$((PORT + 1))
ENTRY=examples.lambda_function.main

say() { printf '== %s\n' "$*"; }
fail() {
  echo "check-lambda.sh: $*" >&2
  exit 1
}

case "$(uname -sm)" in
  "Linux x86_64") host=x86_64 rie_sum=$RIE_SHA256_x86_64 ;;
  "Linux aarch64") host=arm64 rie_sum=$RIE_SHA256_arm64 ;;
  *) fail "AWS publishes its emulator for Linux on x86-64 and arm64, and this is $(uname -sm)" ;;
esac
for tool in blood curl unzip awk sed tr cmp; do
  command -v "$tool" >/dev/null 2>&1 || fail "no \`$tool\` command"
done
if command -v sha256sum >/dev/null 2>&1; then
  SUM=sha256sum
elif command -v shasum >/dev/null 2>&1; then
  SUM='shasum -a 256'
else
  fail "no \`sha256sum\` and no \`shasum\`: the emulator is not run without its sum being checked"
fi

# taken PORT: true when something answers on that port of this machine.
taken() {
  code=0
  curl --silent --noproxy '*' --max-time 2 --output /dev/null "http://127.0.0.1:$1/" || code=$?
  # 7 is curl's "could not connect": nothing listens there.
  [ "$code" -ne 7 ]
}
for port in "$PORT" "$API_PORT"; do
  if taken "$port"; then
    fail "something listens on 127.0.0.1:$port already: name another port in LAMBDA_CHECK_PORT"
  fi
done

work=$(mktemp -d "${TMPDIR:-/tmp}/aws-lambda-check.XXXXXX")
emulator=''
# stop_emulator: ends the emulator this script started, and with it the function.
stop_emulator() {
  if [ -n "$emulator" ]; then
    kill "$emulator" 2>/dev/null || :
    wait "$emulator" 2>/dev/null || :
    emulator=''
  fi
}
trap 'stop_emulator; rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

if [ -n "${AWS_LAMBDA_RIE:-}" ]; then
  [ -f "$AWS_LAMBDA_RIE" ] || fail "AWS_LAMBDA_RIE names \`$AWS_LAMBDA_RIE\`, which is no file"
  say "the emulator at $AWS_LAMBDA_RIE"
  cp "$AWS_LAMBDA_RIE" "$work/aws-lambda-rie"
else
  say "the emulator of the release $RIE_TAG, for $host"
  curl -q --proto '=https' --proto-redir '=https' --tlsv1.2 --silent --show-error --fail --location \
    --retry 3 --max-time 300 --output "$work/aws-lambda-rie" "$RIE_URL/$RIE_TAG/aws-lambda-rie-$host" ||
    fail "could not fetch $RIE_URL/$RIE_TAG/aws-lambda-rie-$host (see curl's message above)"
fi
got=$($SUM "$work/aws-lambda-rie" | sed 's/ .*//')
if [ "$got" != "$rie_sum" ]; then
  fail "the emulator has the SHA-256 $got, and the one of $RIE_TAG for $host is $rie_sum: it is not run"
fi
chmod 755 "$work/aws-lambda-rie"

say "baws, from this checkout"
(cd "$ROOT" && blood build baws.main --release -o "$work/baws") >"$work/baws.log" 2>&1 || {
  cat "$work/baws.log" >&2
  fail "baws could not be built"
}

# package ARCH [NAME=value]: the archive of the function for ARCH, unpacked into
# $work/ARCH/task; built with that variable when one is given.
package() {
  mkdir "$work/$1"
  env ${2:+"$2"} "$work/baws" lambda package "$ENTRY" --project "$ROOT" --arch "$1" --out "$work/$1/function.zip"
  # As Lambda unpacks it: one program, named bootstrap, that may be run.
  listing=$(unzip -Z "$work/$1/function.zip")
  case "$listing" in
    *"-rwxr-xr-x"*" bootstrap"*"1 file, "*) ;;
    *)
      printf '%s\n' "$listing" >&2
      fail "the archive for $1 is not one program named bootstrap with the mode 0755"
      ;;
  esac
  unzip -q "$work/$1/function.zip" -d "$work/$1/task"
  [ -x "$work/$1/task/bootstrap" ] || fail "the bootstrap unpacked for $1 is not a program that may be run"
  # A program that needs no C library asks for no interpreter.
  if command -v readelf >/dev/null 2>&1 && readelf -l "$work/$1/task/bootstrap" | grep -q INTERP; then
    fail "the bootstrap for $1 asks for a dynamic loader: it was to need no C library"
  fi
}

# start BOOTSTRAP [NAME=value...]: the emulator on that program, with those variables for
# it. The emulator starts the program at the first event it is sent.
start() {
  bootstrap=$1
  shift
  env "$@" "$work/aws-lambda-rie" --log-level warn --runtime-api-address "127.0.0.1:$API_PORT" \
    --runtime-interface-emulator-address "127.0.0.1:$PORT" "$bootstrap" >>"$work/emulator.log" 2>&1 &
  emulator=$!
  tries=0
  until taken "$PORT"; do
    tries=$((tries + 1))
    if [ "$tries" -gt 50 ] || ! kill -0 "$emulator" 2>/dev/null; then
      cat "$work/emulator.log" >&2
      fail "the emulator did not start"
    fi
    sleep 0.2
  done
}

# invoke EVENT: sends the event as an invocation, and leaves the answer in $answer.
invoke() {
  answer=$(curl --silent --show-error --noproxy '*' --max-time 60 --data "$1" \
    "http://127.0.0.1:$PORT/2015-03-31/functions/function/invocations") || {
    cat "$work/emulator.log" >&2
    fail "the emulator did not answer the event $1"
  }
}

# invoke_large WHAT BYTES: sends an event whose `name` is BYTES bytes that say where in it
# they stand, and holds the answer against all of them: the greeting has to give the name
# back, byte for byte. The event goes by a file: it is more than a command line takes.
invoke_large() {
  awk -v n="$2" 'BEGIN { s = ""; for (i = 0; length(s) < n; i++) s = s i "-"; printf "%s", substr(s, 1, n) }' >"$work/name.sent"
  {
    printf '{"version":"2.0","rawPath":"/large","queryStringParameters":{"name":"'
    cat "$work/name.sent"
    printf '"},"isBase64Encoded":false}'
  } >"$work/event.json"
  curl --silent --show-error --noproxy '*' --max-time 120 --header 'Content-Type: application/json' \
    --data-binary "@$work/event.json" --output "$work/answer.json" \
    "http://127.0.0.1:$PORT/2015-03-31/functions/function/invocations" || {
    cat "$work/emulator.log" >&2
    fail "$1: the emulator did not answer an event of $(wc -c <"$work/event.json") bytes"
  }
  # The name as the answer has it, between `hello ` and the quote that ends the greeting.
  sed -n 's/^{"statusCode":200,.*\\"message\\":\\"hello \([0-9-]*\)\\",\\"requestId\\":.*$/\1/p' "$work/answer.json" | tr -d '\n' >"$work/name.got"
  if [ "$(wc -c <"$work/name.sent")" -ne "$2" ] || ! cmp -s "$work/name.sent" "$work/name.got"; then
    echo "the answer starts: $(head -c 300 "$work/answer.json")" >&2
    cat "$work/emulator.log" >&2
    fail "$1: the answer does not give back the $2 bytes the event named (it has $(wc -c <"$work/name.got"))"
  fi
  say "$1 ($(wc -c <"$work/event.json") bytes)"
}

# invoke_stream WHAT EVENT BODY [whole]: sends the event to the function that streams, and
# holds the bytes of the answer against the head of an HTTP answer as JSON, eight bytes of
# 0, and BODY: the answer has to start with them, or with `whole` to be them and no more.
# The answer goes by a file: it has bytes of 0, which no variable of a shell holds.
invoke_stream() {
  curl --silent --show-error --noproxy '*' --max-time 60 --data "$2" --output "$work/stream.got" \
    "http://127.0.0.1:$PORT/2015-03-31/functions/function/invocations" || {
    cat "$work/emulator.log" >&2
    fail "$1: the emulator did not answer the event $2"
  }
  {
    printf '{"statusCode":200,"headers":{"content-type":"text/plain"},"cookies":[]}'
    printf '\0\0\0\0\0\0\0\0'
    printf '%s' "$3"
  } >"$work/stream.want"
  want=$(wc -c <"$work/stream.want")
  if [ "${4:-}" = whole ]; then
    cp "$work/stream.got" "$work/stream.head"
  else
    head -c "$want" "$work/stream.got" >"$work/stream.head"
  fi
  if ! cmp -s "$work/stream.want" "$work/stream.head"; then
    echo "the answer, with its bytes of 0 as dots: $(tr '\000' '.' <"$work/stream.got" | head -c 400)" >&2
    cat "$work/emulator.log" >&2
    fail "$1: the answer is not the HTTP head, eight bytes of 0 and \`$3\` ($(wc -c <"$work/stream.got") bytes, and $want were to match)"
  fi
  say "$1"
}

# expect WHAT TEXT...: the last answer has every TEXT in it.
expect() {
  what=$1
  shift
  for text in "$@"; do
    case "$answer" in
      *"$text"*) ;;
      *)
        echo "the answer: $answer" >&2
        cat "$work/emulator.log" >&2
        fail "$what: the answer does not have \`$text\`"
        ;;
    esac
  done
  say "$what"
}

# runtime_pid: the process of the function, the one child of the emulator.
runtime_pid() {
  pgrep -P "$emulator" 2>/dev/null | head -n 1
}

# An event as an HTTP API of API Gateway sends it (payload format 2.0), cut to what matters.
http_event() {
  # shellcheck disable=SC2016
  printf '{"version":"2.0","routeKey":"$default","rawPath":"%s","rawQueryString":"%s","headers":{"host":"example.invalid"},%s"requestContext":{"accountId":"123456789012","apiId":"api-id","domainName":"example.invalid","http":{"method":"GET","path":"%s","protocol":"HTTP/1.1","sourceIp":"192.0.2.1","userAgent":"curl"},"requestId":"id","routeKey":"$default","stage":"$default","time":"12/Mar/2020:19:03:58 +0000","timeEpoch":1583348638390},"isBase64Encoded":false}' \
    "$1" "$2" "$3" "$1"
}

# check_function ARCH BOOTSTRAP: everything the head of this file lists, on that program.
check_function() {
  start "$2" GREETING=hello
  invoke "$(http_event /hello name=Ada '"queryStringParameters":{"name":"Ada"},')"
  expect "$1: an event of an HTTP API is answered" '"statusCode":200' 'hello Ada' '\"requestId\":\"' '"content-type":"application/json"'
  case "$answer" in
    *'\"remainingMs\":0}'* | *'\"remainingMs\":-'*)
      fail "$1: the function was told no time is left: the deadline of the invocation was not read"
      ;;
  esac
  first=$(runtime_pid)
  invoke "$(http_event /fail '' '')"
  expect "$1: a failure of the handler is the error of its invocation" '"errorType":"AskedToFail"' '"errorMessage":"config error AskedToFail: the path /fail fails"'
  invoke '[1, 2, 3]'
  expect "$1: an event the handler does not read is the error of its invocation" '"errorType":"InvalidEvent"'
  invoke "$(http_event / '' '')"
  expect "$1: the function goes on after both" '"statusCode":200' 'hello world'
  invoke_large "$1: an event of several KB is read whole and answered" 8000
  invoke_large "$1: an event of about 1 MB is read whole and answered" 1000000
  if command -v pgrep >/dev/null 2>&1; then
    last=$(runtime_pid)
    if [ -z "$first" ] || [ "$first" != "$last" ]; then
      cat "$work/emulator.log" >&2
      fail "$1: the six events were not answered by one process (first $first, then $last)"
    fi
    say "$1: all six by the same process"
    # Lambda ends a function with SIGTERM; the emulator sends none, so this does. The
    # function waits for its next event: it has to end in order, with the status 0. A
    # program the signal killed is one the emulator says ended by a signal.
    kill -TERM "$last"
    tries=0
    while kill -0 "$last" 2>/dev/null; do
      tries=$((tries + 1))
      if [ "$tries" -gt 50 ]; then fail "$1: the function is still there ten seconds after a SIGTERM"; fi
      sleep 0.2
    done
    tries=0
    until grep -q 'exited: exit status 0' "$work/emulator.log"; do
      tries=$((tries + 1))
      if [ "$tries" -gt 25 ]; then
        cat "$work/emulator.log" >&2
        fail "$1: after a SIGTERM the function did not end with the status 0"
      fi
      sleep 0.2
    done
    say "$1: a SIGTERM while it waits ends the function in order"
  fi
  stop_emulator

  # Without its variable the function cannot start. It says so to Lambda, which gives the
  # reason to whoever invoked it, and ends with a status that is not 0.
  : >"$work/emulator.log"
  start "$2" GREETING=
  invoke "$(http_event / '' '')"
  expect "$1: a function that cannot start tells Lambda why" '"errorType":"NoGreeting"' '"errorMessage":"config error NoGreeting: the variable GREETING is not set"'
  stop_emulator

  # The function that streams its answer. The emulator takes the request in chunks with
  # `Lambda-Runtime-Function-Response-Mode: streaming` and hands the bytes over whole.
  : >"$work/emulator.log"
  start "$2" GREETING=hello GREETING_MODE=stream
  invoke_stream "$1: a streamed answer is the HTTP head, eight bytes of 0 and the body" \
    "$(http_event /hello name=Ada '"queryStringParameters":{"name":"Ada"},')" 'hello Ada
this is '
  invoke "$(http_event /fail '' '')"
  expect "$1: a failure before the first byte of a stream is the error of its invocation" '"errorType":"AskedToFail"'
  invoke_stream "$1: a stream that fails after its first bytes ends there" "$(http_event /cut '' '')" 'hello ' whole
  invoke_stream "$1: the function that streams goes on after both" "$(http_event / '' '')" 'hello world
this is '
  stop_emulator
}

package "$host"
check_function "$host" "$work/$host/task/bootstrap"

if [ "$host" = x86_64 ]; then
  qemu=''
  for name in qemu-aarch64-static qemu-aarch64; do
    if [ -z "$qemu" ] && command -v "$name" >/dev/null 2>&1; then qemu=$(command -v "$name"); fi
  done
  missing=''
  if [ -z "$qemu" ]; then missing="no qemu-aarch64-static and no qemu-aarch64 to run it with"; fi
  sysroot=${LAMBDA_CHECK_ARM64_SYSROOT:-}
  if [ -z "$sysroot" ] || [ ! -f "$sysroot/usr/lib/aarch64-linux-musl/crt1.o" ]; then
    missing="${missing:+$missing, and }LAMBDA_CHECK_ARM64_SYSROOT names no directory with usr/lib/aarch64-linux-musl/crt1.o to build it with"
  fi
  if [ -n "$missing" ]; then
    if [ "$need_arm64" = yes ]; then fail "the function for arm64 cannot be checked: $missing"; fi
    say "the function for arm64 is not checked here: $missing"
  else
    package arm64 "BLOOD_MUSL_SYSROOT=$sysroot"
    # The emulator starts one program: this one hands the function for arm64 to qemu.
    printf '#!/bin/sh\nexec "%s" "%s"\n' "$qemu" "$work/arm64/task/bootstrap" >"$work/arm64/bootstrap"
    chmod 755 "$work/arm64/bootstrap"
    check_function arm64 "$work/arm64/bootstrap"
  fi
elif [ "$need_arm64" = yes ]; then
  say "this machine is arm64: the function checked above is the one for arm64"
fi

say "ok: the function runs under the emulator of AWS Lambda ($RIE_TAG); nothing ran on AWS Lambda itself"
