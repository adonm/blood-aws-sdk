#!/bin/sh
# shellcheck disable=SC2034  # NAME, FAILED and the others are read by the scripts that read this file
# What the parts of the proof on AWS itself share: aws-proof/run.sh and aws-proof/teardown.sh
# read this file with `.`, after they set ROOT. docs/project/aws-proof.md says what the
# proof is.
#
# Everything a run makes is named blood-aws-proof-RUN-..., where RUN is PROOF_RUN: the
# workflow sets it to the id of its run, and a run by hand to anything of digits and small
# letters, 14 characters at most. teardown.sh deletes by the prefix blood-aws-proof-.
#
# A check is one line of $OUT/results.tsv: the part, the check, `ok`, `FAILED` or
# `skipped`, and how long it took or why it was left out. A check that fails does not stop
# its part: the others still run, and the part ends with the status 1.

: "${ROOT:?lib.sh is read by run.sh and teardown.sh, which set ROOT}"

PREFIX=blood-aws-proof
: "${AWS_REGION:?AWS_REGION names the region the proof runs in}"
AWS_DEFAULT_REGION=$AWS_REGION
AWS_PAGER=''
export AWS_DEFAULT_REGION AWS_PAGER

OUT=${PROOF_OUT:-$ROOT/aws-proof/out}
BIN=${PROOF_BIN:-$OUT/bin}
RESULTS=$OUT/results.tsv
STATE=$OUT/state
mkdir -p "$OUT/logs" "$OUT/events" "$STATE" "$BIN"
# What a run writes holds tokens that are good for minutes: for its owner alone.
umask 077

say() { printf '== %s\n' "$*"; }
warn() { printf '== %s\n' "$*" >&2; }
die() {
  printf 'aws-proof: %s\n' "$*" >&2
  exit 2
}

# need_run: sets RUN and NAME from PROOF_RUN, which has to be there.
need_run() {
  : "${PROOF_RUN:?PROOF_RUN names this run: digits and small letters, 14 at most}"
  case $PROOF_RUN in
    *[!a-z0-9]*) die "PROOF_RUN is \`$PROOF_RUN\`, and may hold digits and small letters only" ;;
  esac
  [ "${#PROOF_RUN}" -le 14 ] || die "PROOF_RUN is longer than 14 characters"
  RUN=$PROOF_RUN
  NAME=$PREFIX-$RUN
}

# account: the twelve digits of the account, asked of STS once.
ACCOUNT=''
account() {
  if [ -z "$ACCOUNT" ]; then
    ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
  fi
  printf '%s\n' "$ACCOUNT"
}

# scrub: standard input with the id of the account replaced by 123456789012, the account
# of AWS's documentation, so that what a run leaves as an artifact names no account.
scrub() {
  sed "s/$(account)/123456789012/g"
}

# record PART CHECK STATE DETAIL: one line of the results.
record() {
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >>"$RESULTS"
  case $3 in
    ok) say "ok: $1 / $2 ($4)" ;;
    skipped) say "skipped: $1 / $2: $4" ;;
    *) warn "FAILED: $1 / $2 ($4)" ;;
  esac
}

PART=${PART:-none}
FAILED=0

# check NAME COMMAND...: runs the command with its output in $OUT/logs/PART-NAME.log and on
# the terminal, and records what it came to. It never ends the script. The command runs in
# a shell of its own: what it has to hand on to a later check, it writes into $STATE. Call
# it as a command of its own, never behind `if` or before `||`.
check() {
  check_name=$1
  shift
  check_log=$OUT/logs/$PART-$(printf '%s' "$check_name" | tr -c 'A-Za-z0-9._-' '-').log
  say "$PART / $check_name"
  check_began=$(date +%s)
  # In a subshell with `set -e`, so that a function of several commands stops at its first
  # failure. The subshell is no part of an `||` or an `if`, where a shell ignores `set -e`:
  # the shell around it stops ending on a failure for this one command instead.
  set +e
  (
    set -e
    "$@"
  ) >"$check_log" 2>&1
  check_status=$?
  set -e
  sed 's/^/   /' "$check_log"
  check_took=$(($(date +%s) - check_began))
  if [ "$check_status" -eq 0 ]; then
    record "$PART" "$check_name" ok "${check_took}s"
  else
    record "$PART" "$check_name" FAILED "status $check_status after ${check_took}s, see logs/$(basename "$check_log")"
    FAILED=1
  fi
  return 0
}

# skip NAME REASON: a check that is left out, and why.
skip() {
  record "$PART" "$1" skipped "$2"
}

# retry TRIES PAUSE COMMAND...: the command until it succeeds, TRIES times at most.
retry() {
  retry_tries=$1
  retry_pause=$2
  shift 2
  retry_n=1
  while ! "$@"; do
    if [ "$retry_n" -ge "$retry_tries" ]; then
      return 1
    fi
    retry_n=$((retry_n + 1))
    sleep "$retry_pause"
  done
}

# until_says SECONDS PAUSE WANTED COMMAND...: runs the command until it prints WANTED, for
# SECONDS at most. What it printed last is in $said.
until_says() {
  until_end=$(($(date +%s) + $1))
  until_pause=$2
  until_wanted=$3
  shift 3
  while :; do
    said=$("$@" 2>&1) || :
    if [ "$said" = "$until_wanted" ]; then
      return 0
    fi
    if [ "$(date +%s)" -ge "$until_end" ]; then
      echo "waited for \`$until_wanted\`, and the last answer was: $said" >&2
      return 1
    fi
    sleep "$until_pause"
  done
}

now_ms() {
  echo "$(($(date +%s) * 1000))"
}

# log_lines GROUP SINCE_MS TEXT: the messages of the log group since then that hold TEXT,
# one a line. A group that is not there yet gives nothing.
log_lines() {
  aws logs filter-log-events --log-group-name "$1" --start-time "$2" --filter-pattern "\"$3\"" \
    --query 'events[].message' --output json 2>/dev/null | jq -r '.[]' 2>/dev/null || :
}

# wait_for_log GROUP SINCE_MS TEXT SECONDS: waits until a message of the group holds TEXT,
# and prints the messages that do. CloudWatch Logs shows a line some seconds after it was
# written.
wait_for_log() {
  wait_end=$(($(date +%s) + $4))
  while :; do
    wait_found=$(log_lines "$1" "$2" "$3")
    if [ -n "$wait_found" ]; then
      printf '%s\n' "$wait_found"
      return 0
    fi
    if [ "$(date +%s)" -ge "$wait_end" ]; then
      echo "no line with \`$3\` in $1 after $4 seconds" >&2
      return 1
    fi
    sleep 5
  done
}

# function_ready NAME: waits until the function can be invoked.
function_ready() {
  aws lambda wait function-active-v2 --function-name "$1"
  aws lambda wait function-updated-v2 --function-name "$1"
}

FUNCTION_ROLE=''
# function_role: the ARN of the execution role the stack of aws-proof/role.yaml made.
function_role() {
  if [ -z "$FUNCTION_ROLE" ]; then
    FUNCTION_ROLE=arn:aws:iam::$(account):role/$PREFIX-function
  fi
  printf '%s\n' "$FUNCTION_ROLE"
}

# create_function NAME ZIP ARCH [VARIABLES [LAYER_ARN]]: a function of the runtime
# provided.al2023, with a log group of its own that is kept for a day.
create_function() {
  cf_name=$1
  cf_zip=$2
  cf_arch=$3
  cf_vars=${4:-}
  cf_layer=${5:-}
  aws logs create-log-group --log-group-name "/aws/lambda/$cf_name"
  aws logs put-retention-policy --log-group-name "/aws/lambda/$cf_name" --retention-in-days 1
  set -- --function-name "$cf_name" --runtime provided.al2023 --handler bootstrap \
    --architectures "$cf_arch" --role "$(function_role)" --zip-file "fileb://$cf_zip" \
    --timeout 30 --memory-size 128
  if [ -n "$cf_vars" ]; then
    set -- "$@" --environment "Variables={$cf_vars}"
  fi
  if [ -n "$cf_layer" ]; then
    set -- "$@" --layers "$cf_layer"
  fi
  aws lambda create-function "$@" --query FunctionArn --output text
  function_ready "$cf_name"
}

# build_programs NAME...: builds proof.NAME.main into $BIN/proof-NAME, once.
build_programs() {
  for program in "$@"; do
    if [ ! -x "$BIN/proof-$program" ]; then
      say "build proof.$program.main"
      (cd "$ROOT" && blood build "proof.$program.main" --release -o "$BIN/proof-$program")
    fi
  done
}

# build_baws: builds baws into $BIN/baws, once.
build_baws() {
  if [ ! -x "$BIN/baws" ]; then
    say "build baws"
    (cd "$ROOT" && blood build baws.main --release -o "$BIN/baws")
  fi
}
