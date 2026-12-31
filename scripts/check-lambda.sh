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
#     nothing of the trailers: that Lambda reads them is not checked here;
#   - the same function as an internal extension of itself (GREETING_MODE=after,
#     `RuntimeApi.WithExtension` and `run_then`, new in 1.7.0): the emulator takes its
#     registration as that of an internal extension, for INVOKE; two events are answered
#     by one process, and what the function does after each answer is in the log before
#     the emulator says the invocation is over. That Lambda itself holds the freeze of the
#     execution environment until then is what AWS documents, and is not checked here:
#     the emulator freezes nothing.
#
# Then, new in 1.5.0, an external extension written with aws.lambda_runtime.ExtensionsApi,
# examples/lambda_extension, beside that function, for this machine's processor:
#
#   - `baws lambda package --extension watcher` writes the content of a layer, one program
#     named extensions/watcher;
#   - the emulator starts it, it registers by its file name, is told of two invocations
#     with their ids, and of the shutdown when the emulator is ended;
#   - set not to start (WATCHER_MODE=broken), it tells Lambda so (/extension/init/error);
#   - new in 1.6.0: set to take telemetry (WATCHER_TELEMETRY=1), it listens and subscribes to
#     the Telemetry API. The emulator answers 202 (`Telemetry.NotSupported`) and sends none:
#     the script checks that the extension says so and serves its events all the same.
#
# The emulator looks for extensions in /opt/extensions and nowhere else. The script writes
# nothing there: it starts the emulator in a mount namespace of its own (`unshare -m`, as
# root or as a user who may make one), in which a directory of the script stands at /opt.
# Where no namespace can be made that part is left out, and said.
#
# Nothing is run as root unless it is asked for: `sudo -n unshare -m` is tried only with
# LAMBDA_CHECK_EXTENSION=require, which also says the extension has to run (CI sets it), or
# with LAMBDA_CHECK_SUDO=1, which says no more than that sudo may be tried.
# LAMBDA_CHECK_UNSHARE names a command of your own to try first, as `doas unshare -m`: its
# words are split at spaces, so it cannot name a path that has one.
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
# How the emulator is started (check_extension sets it): empty for as it is, or the way to
# a mount namespace of its own in which $work/ext/opt stands at /opt: `root` (unshare -m),
# `user` (unshare -U -r -m), `sudo` (sudo -n unshare -m) or `named` ($LAMBDA_CHECK_UNSHARE).
PRIVATE=''
# end_emulator: sends the emulator the signal that ends it. What sudo started is root's, and
# sudo passes on the signal it is sent: that one is ended through sudo (check_extension).
end_emulator() {
  case "$PRIVATE:${LAMBDA_CHECK_UNSHARE:-}" in
    sudo:* | named:sudo*) sudo -n kill "$emulator" 2>/dev/null || : ;;
    *) kill "$emulator" 2>/dev/null || : ;;
  esac
}
# stop_emulator: ends the emulator this script started, and with it the function.
stop_emulator() {
  if [ -n "$emulator" ]; then
    end_emulator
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

# beside COMMAND...: becomes COMMAND, started as $PRIVATE says. It takes the place of the
# shell that calls it, so it is called in a subshell or in the background, and the process
# it leaves is the command itself, or what leads to it. Every path is one word, whatever
# characters $work has.
beside() {
  case "$PRIVATE" in
    '') exec "$@" ;;
    root) exec unshare -m "$work/ext/beside.sh" "$work/ext/opt" "$@" ;;
    user) exec unshare -U -r -m "$work/ext/beside.sh" "$work/ext/opt" "$@" ;;
    sudo) exec sudo -n unshare -m "$work/ext/beside.sh" "$work/ext/opt" "$@" ;;
    named)
      # A command and its arguments, split at spaces as the head of this file says.
      # shellcheck disable=SC2086
      exec $LAMBDA_CHECK_UNSHARE "$work/ext/beside.sh" "$work/ext/opt" "$@"
      ;;
    *) exit 98 ;;
  esac
}

# alive: true while the emulator this script started runs. Its state is read, in /proc, and
# no signal is tried on it (`kill -0`): the emulator that sudo started is root's, and a
# signal from this user is refused whether it runs or not, which read as an emulator that
# had ended whenever the first look at its port came before it listened. A process that
# ended and was not waited for yet (Z) has ended.
alive() {
  if [ -r "/proc/$emulator/stat" ]; then
    # The state is the field after the name, which is in brackets and may have spaces.
    state=$(sed -n '1{s/.*) //;s/ .*//;p;}' "/proc/$emulator/stat" 2>/dev/null) || state=''
    [ -n "$state" ] && [ "$state" != Z ] && [ "$state" != X ]
  elif [ -r /proc/self/stat ]; then
    return 1
  else
    # No /proc to read: the signal, through sudo for what sudo started (end_emulator).
    case "$PRIVATE:${LAMBDA_CHECK_UNSHARE:-}" in
      sudo:* | named:sudo*) sudo -n kill -0 "$emulator" 2>/dev/null ;;
      *) kill -0 "$emulator" 2>/dev/null ;;
    esac
  fi
}

# did_not_start WHY: the end of the script when the emulator does not listen, with what is
# known of it: how it was started, what it wrote, and who holds its ports.
did_not_start() {
  {
    echo "== the emulator did not start: $1"
    echo "== it was started ${PRIVATE:+in a mount namespace ($PRIVATE), }as the process $emulator, with the log level $LOG_LEVEL, for $bootstrap"
    echo "== its log ($(wc -c <"$work/emulator.log" | tr -d ' ') bytes):"
    cat "$work/emulator.log"
    for port in "$PORT" "$API_PORT"; do
      if taken "$port"; then echo "== something answers on 127.0.0.1:$port"; else echo "== nothing answers on 127.0.0.1:$port"; fi
    done
    listeners
  } >&2
  fail "the emulator did not start: $1"
}

# listeners: says who listens on the two ports, where a command can tell.
listeners() {
  if command -v ss >/dev/null 2>&1; then
    echo "== the listeners on $PORT and $API_PORT, as \`ss\` has them:"
    ss -H -ltnp "( sport = :$PORT or sport = :$API_PORT )" 2>&1 || :
  fi
}

# ports_free: waits until nothing answers on the two ports. stop_emulator has waited for the
# emulator to end, which closes them: this holds the next start to it, and says who is there
# when one is still held after 10 seconds, instead of an emulator that cannot listen.
ports_free() {
  for port in "$PORT" "$API_PORT"; do
    tries=0
    while taken "$port"; do
      tries=$((tries + 1))
      if [ "$tries" -gt 50 ]; then
        listeners >&2
        fail "127.0.0.1:$port is still held after the emulator before was ended and waited for"
      fi
      sleep 0.2
    done
  done
}

# start BOOTSTRAP [NAME=value...]: the emulator on that program, with those variables for
# it. The emulator starts the program at the first event it is sent. It logs what
# $LOG_LEVEL says: its warnings, but for the one check that reads what it says it did.
LOG_LEVEL=warn
start() {
  bootstrap=$1
  shift
  ports_free
  beside env "$@" "$work/aws-lambda-rie" --log-level "$LOG_LEVEL" --runtime-api-address "127.0.0.1:$API_PORT" \
    --runtime-interface-emulator-address "127.0.0.1:$PORT" "$bootstrap" >>"$work/emulator.log" 2>&1 &
  emulator=$!
  # Until it listens, for as long as it runs: 30 seconds are for a machine that is busy, and
  # an emulator that ended is seen at once.
  tries=0
  until taken "$PORT"; do
    tries=$((tries + 1))
    if ! alive; then
      did_not_start "it ended before it listened on 127.0.0.1:$PORT"
    elif [ "$tries" -gt 150 ]; then
      did_not_start "it runs, and after 30 seconds nothing listens on 127.0.0.1:$PORT"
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
    # The event with a mark where the name goes: what is before it, the name, what is after.
    event=$(http_event /large '' '"queryStringParameters":{"name":"@"},')
    printf '%s' "${event%%@*}"
    cat "$work/name.sent"
    printf '%s' "${event#*@}"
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

# An event as an HTTP API of API Gateway sends it (payload format 2.0), with every
# member AWS documents as always there: an event that lacks one is none to the function
# (new in 2.0.0).
http_event() {
  # shellcheck disable=SC2016
  printf '{"version":"2.0","routeKey":"$default","rawPath":"%s","rawQueryString":"%s","headers":{"host":"example.invalid"},%s"requestContext":{"accountId":"123456789012","apiId":"api-id","domainName":"example.invalid","domainPrefix":"example","http":{"method":"GET","path":"%s","protocol":"HTTP/1.1","sourceIp":"192.0.2.1","userAgent":"curl"},"requestId":"id","routeKey":"$default","stage":"$default","time":"12/Mar/2020:19:03:58 +0000","timeEpoch":1583348638390},"isBase64Encoded":false}' \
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

  # The function as an internal extension of itself. The emulator says at the level
  # `info` whose registration it took, and when an invocation is over for it.
  : >"$work/emulator.log"
  LOG_LEVEL=info
  start "$2" GREETING=hello GREETING_MODE=after
  LOG_LEVEL=warn
  invoke "$(http_event /hello name=Ada '"queryStringParameters":{"name":"Ada"},')"
  expect "$1: a function that is an internal extension answers an event" '"statusCode":200' 'hello Ada'
  first=$(runtime_pid)
  invoke "$(http_event / '' '')"
  expect "$1: and the next one" '"statusCode":200' 'hello world'
  if command -v pgrep >/dev/null 2>&1 && { [ -z "$first" ] || [ "$first" != "$(runtime_pid)" ]; }; then
    cat "$work/emulator.log" >&2
    fail "$1: the two events were not answered by one process"
  fi
  # The emulator writes its log when it has the lines: it is read once it ended.
  stop_emulator
  if ! grep -q 'Internal agent greeter-after ([0-9a-f-]*) registered, subscribed to \[INVOKE\]' "$work/emulator.log"; then
    cat "$work/emulator.log" >&2
    fail "$1: the emulator does not say it registered \`greeter-after\` as an internal extension for INVOKE"
  fi
  say "$1: the emulator registered it as an internal extension, for INVOKE"
  # Each invocation: the line the function writes after its answer, then the end the
  # emulator says of that invocation. A line after the END is one the emulator did not
  # wait for.
  order=$(awk '
    /^\[after\] .* was answered/ { after++; if (after != ends + 1) bad = 1 }
    /^END RequestId: / { ends++; if (after != ends) bad = 1 }
    END { if (bad || after != 2 || ends != 2) print "after=" after " ends=" ends " bad=" bad + 0 }' "$work/emulator.log")
  if [ -n "$order" ]; then
    cat "$work/emulator.log" >&2
    fail "$1: what the function does after an answer did not come before the end of its invocation, twice ($order)"
  fi
  say "$1: what it does after each answer comes before the emulator ends the invocation"
}

# logged WHAT TEXT: waits until the log of the emulator, which has what the function and
# the extension print, has TEXT.
logged() {
  tries=0
  until grep -qF -- "$2" "$work/emulator.log"; do
    tries=$((tries + 1))
    if [ "$tries" -gt 50 ]; then
      cat "$work/emulator.log" >&2
      fail "$1: the log of the emulator does not have \`$2\`"
    fi
    sleep 0.2
  done
  say "$1"
}

# check_extension BOOTSTRAP: the extension of examples/lambda_extension beside that
# function, as the head of this file says.
check_extension() {
  mkdir -p "$work/ext/opt"
  "$work/baws" lambda package examples.lambda_extension.main --project "$ROOT" --arch "$host" \
    --extension watcher --out "$work/ext/extension.zip"
  listing=$(unzip -Z "$work/ext/extension.zip")
  case "$listing" in
    *"-rwxr-xr-x"*" extensions/watcher"*"1 file, "*) ;;
    *)
      printf '%s\n' "$listing" >&2
      fail "the archive of the extension is not one program named extensions/watcher with the mode 0755"
      ;;
  esac
  # As Lambda unpacks a layer: under /opt.
  unzip -q "$work/ext/extension.zip" -d "$work/ext/opt"
  [ -x "$work/ext/opt/extensions/watcher" ] || fail "the extension unpacked is not a program that may be run"

  # The emulator reads /opt/extensions: this stands the directory it is given first at /opt
  # for the command that follows, and for nothing else on the machine.
  # shellcheck disable=SC2016
  printf '%s\n' '#!/bin/sh' 'mount --bind "$1" /opt || exit 97' 'shift' 'exec "$@"' >"$work/ext/beside.sh"
  chmod 755 "$work/ext/beside.sh"
  # The ways to a mount namespace, in the order they are tried. One through sudo is tried
  # only where it was asked for: nothing here becomes root on its own.
  ways='root user'
  [ -z "${LAMBDA_CHECK_UNSHARE:-}" ] || ways="named $ways"
  with_sudo=no
  if [ "${LAMBDA_CHECK_EXTENSION:-}" = require ] || [ "${LAMBDA_CHECK_SUDO:-}" = 1 ]; then
    with_sudo=yes
    ways="$ways sudo"
  fi
  found=''
  if command -v unshare >/dev/null 2>&1 || [ -n "${LAMBDA_CHECK_UNSHARE:-}" ]; then
    for way in $ways; do
      if [ -z "$found" ] && (
        PRIVATE=$way
        beside test -x /opt/extensions/watcher
      ) 2>/dev/null; then
        found=$way
      fi
    done
  fi
  if [ -z "$found" ]; then
    if [ "${LAMBDA_CHECK_EXTENSION:-}" = require ]; then
      fail "the extension cannot be checked: no mount namespace can be made here (unshare -m, as root, as this user, or through sudo -n), and the emulator reads /opt/extensions alone"
    fi
    if [ "$with_sudo" = yes ]; then
      say "the extension was packaged and is not run here: no mount namespace can be made (unshare -m, as this user or through sudo -n), and the emulator reads /opt/extensions alone"
    else
      say "the extension was packaged and is not run here: no mount namespace can be made as this user (unshare -m), and the emulator reads /opt/extensions alone. LAMBDA_CHECK_SUDO=1 lets the script try \`sudo -n unshare -m\`"
    fi
    return 0
  fi
  PRIVATE=$found

  : >"$work/emulator.log"
  start "$1" GREETING=hello
  invoke "$(http_event /hello name=Ada '"queryStringParameters":{"name":"Ada"},')"
  expect "extension: the function beside it is answered" '"statusCode":200' 'hello Ada'
  logged "extension: it registered by its file name, and Lambda said which function it is beside" '[watcher] registered beside '
  id=$(printf '%s' "$answer" | sed -n 's/.*\\"requestId\\":\\"\([0-9a-f-]*\)\\".*/\1/p')
  [ -n "$id" ] || fail "extension: the answer of the function names no invocation: $answer"
  logged "extension: it was told of the invocation, with its id" "[watcher] invocation 1: $id"
  invoke "$(http_event / '' '')"
  id=$(printf '%s' "$answer" | sed -n 's/.*\\"requestId\\":\\"\([0-9a-f-]*\)\\".*/\1/p')
  logged "extension: and of the next one" "[watcher] invocation 2: $id"
  # Ending the emulator ends the environment: the extension is told, and says how many it saw.
  end_emulator
  logged "extension: it was told of the shutdown" '[watcher] shutdown ('
  grep -qF ') after 2 invocations' "$work/emulator.log" || {
    cat "$work/emulator.log" >&2
    fail "extension: at the shutdown it had not counted two invocations"
  }
  stop_emulator

  # An extension that cannot set up says so to Lambda, which fails the start of the function.
  : >"$work/emulator.log"
  start "$1" GREETING=hello WATCHER_MODE=broken
  curl --silent --noproxy '*' --max-time 60 --output /dev/null --data "$(http_event / '' '')" \
    "http://127.0.0.1:$PORT/2015-03-31/functions/function/invocations" || :
  logged "extension: one that cannot start tells Lambda so" 'Extension.InitError'
  stop_emulator

  # New in 1.6.0: the same extension subscribes to the Telemetry API. The emulator takes the
  # request (202, `Telemetry.NotSupported`) and sends no telemetry, so this shows that the
  # extension listens, that its subscription is one the emulator takes, and that it serves
  # its events as before. What it reads of a delivery is checked by the tests of the package.
  : >"$work/emulator.log"
  start "$1" GREETING=hello WATCHER_TELEMETRY=1
  invoke "$(http_event /hello name=Ada '"queryStringParameters":{"name":"Ada"},')"
  expect "telemetry: the function beside an extension that listens is answered" '"statusCode":200' 'hello Ada'
  logged "telemetry: the extension subscribed, and the emulator took it with the status 202" \
    '[watcher] telemetry: the subscription was taken with the status 202, which is not the 200 of Lambda'
  invoke "$(http_event / '' '')"
  expect "telemetry: and the next invocation is answered" '"statusCode":200' 'hello world'
  end_emulator
  logged "telemetry: the extension was told of the shutdown" '[watcher] shutdown ('
  stop_emulator
  PRIVATE=''
}

package "$host"
check_function "$host" "$work/$host/task/bootstrap"
check_extension "$work/$host/task/bootstrap"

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
