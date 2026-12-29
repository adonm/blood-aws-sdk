#!/bin/sh
# Tries the part `services` on a machine without an account: aws-proof/services/try.sh [OUT]
#
# It builds the programs of the part `services` as aws-proof/parts/services.sh does, into OUT
# (by default a directory under $TMPDIR), and runs them twice over:
#
#   - with PROOF_SEND=no, which sends nothing: every call of the table is made ready and
#     signed, and has to have an address. A call the library cannot make shows here. The
#     regions, the variants and the global endpoints are held against their addresses.
#   - against aws-proof/services/stand_in.py, a server of this machine that answers every
#     request the same way, in the protocol of the request: each way has to put every call
#     in its class. This is what holds the classes of aws-proof/generated/answer.blood
#     against the seven protocols.
#
# Nothing here reaches AWS: the programs are told to send nowhere, or only to the stand-in
# (PROOF_SEND_TO), and the credentials are made up. PROOF_MODELS names the
# `models` directory of a checkout of AWS's models; without it they are fetched.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
PROOF_OUT=${1:-${TMPDIR:-/tmp}/blood-aws-services-try}
AWS_REGION=us-east-1
AWS_ACCESS_KEY_ID=AKIDEXAMPLE
AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY
AWS_EC2_METADATA_DISABLED=true
export PROOF_OUT AWS_REGION AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_EC2_METADATA_DISABLED
unset AWS_SESSION_TOKEN AWS_PROFILE AWS_ENDPOINT_URL || :
# shellcheck disable=SC2034  # read by aws-proof/lib.sh
PART=build
# shellcheck source-path=SCRIPTDIR/.. source=lib.sh
. "$ROOT/aws-proof/lib.sh"
# shellcheck source-path=SCRIPTDIR/.. source=generated.sh
. "$ROOT/aws-proof/generated.sh"

build_regions
build_services
TRY=$OUT/try
mkdir -p "$TRY"
expected=$(grep -c '^call	' "$SERVICES_TABLE")
bad=0

# rows NAME: runs every shard, with the environment as it is, into $TRY/NAME.tsv.
rows() {
  : >"$TRY/$1.tsv"
  rows_k=1
  while [ "$rows_k" -le "$SERVICES_SHARDS" ]; do
    "$BIN/proof-services-$rows_k" 2>/dev/null | sed -n 's/^row	//p' >>"$TRY/$1.tsv" || :
    rows_k=$((rows_k + 1))
  done
}

# all_are NAME CLASS: every call of $TRY/NAME.tsv is in CLASS, but those of NOT_HELD
# against the stand-in, which have to be the ones that were not sent.
all_are() {
  all_in=$(awk -F '\t' -v class="$2" '$1 == class' "$TRY/$1.tsv" | wc -l | tr -d ' ')
  all_kept=$(awk -F '\t' '$6 == "NotSent" { print $2 }' "$TRY/$1.tsv" | tr '\n' ' ')
  all_want=$expected
  case $1 in
    stand-in-*)
      all_want=$((expected - $(printf '%s\n' "$NOT_HELD" | wc -w)))
      if [ "$all_kept" != "$NOT_HELD " ]; then
        warn "$1: the calls that were kept from AWS are \`$all_kept\`, and were to be \`$NOT_HELD \`"
        bad=1
      fi
      ;;
  esac
  if [ "$all_in" -eq "$all_want" ]; then
    say "$1: all $all_want calls are \`$2\`"
  else
    warn "$1: $all_in of $all_want calls are \`$2\`; the others:"
    awk -F '\t' -v class="$2" '$1 != class' "$TRY/$1.tsv" | cut -c 1-300 | sed -n '1,20p' >&2
    bad=1
  fi
}

# The clients AWS_ENDPOINT_URL does not hold: the endpoint rules of AWS Sign-In send the
# operations of its control plane to signin.REGION.api.aws whatever endpoint is set.
# PROOF_SEND_TO keeps that call on this machine: it is not sent.
NOT_HELD='signin'

# An address of AWS ends in amazonaws.com or api.aws, and that of Kiro Admin in kiro.dev:
# the endpoint rules of its model give management.REGION.kiro.dev.
say "nothing sent: the address of every call"
PROOF_SEND=no rows unsent
all_are unsent unreachable
no_address=$(awk -F '\t' '$8 !~ /^[A-Z]+ https:\/\/[a-z0-9.-]+\.(amazonaws\.com|api\.aws|kiro\.dev)(\/|$)/' "$TRY/unsent.tsv" | wc -l | tr -d ' ')
if [ "$no_address" -ne 0 ]; then
  warn "$no_address calls have no address of AWS:"
  awk -F '\t' '$8 !~ /^[A-Z]+ https:\/\/[a-z0-9.-]+\.(amazonaws\.com|api\.aws|kiro\.dev)(\/|$)/' "$TRY/unsent.tsv" | cut -c 1-300 >&2
  bad=1
fi
for mode in default variants global; do
  if PROOF_SEND=no "$BIN/proof-regions" "$mode" >"$TRY/regions-$mode.log" 2>&1; then
    say "regions $mode: every address is the one expected ($(grep -c 'not sent$' "$TRY/regions-$mode.log") calls)"
  else
    warn "regions $mode:"
    sed -n '$p' "$TRY/regions-$mode.log" >&2
    bad=1
  fi
done

port=${PROOF_TRY_PORT:-18431}
AWS_ENDPOINT_URL=http://127.0.0.1:$port
PROOF_SEND_TO=$AWS_ENDPOINT_URL/
NO_PROXY=127.0.0.1
no_proxy=127.0.0.1
export AWS_ENDPOINT_URL PROOF_SEND_TO NO_PROXY no_proxy
for pair in denied:denied ok:ok signature:signature unknown:no-operation bare:bare nonsense:unreadable fault:fault; do
  mode=${pair%%:*}
  python3 "$ROOT/aws-proof/services/stand_in.py" "$port" "$mode" &
  stand_in=$!
  sleep 1
  rows "stand-in-$mode"
  kill "$stand_in"
  wait "$stand_in" 2>/dev/null || :
  all_are "stand-in-$mode" "${pair##*:}"
done

if [ "$bad" -ne 0 ]; then
  die "the part services is not as it has to be"
fi
say "the part services is as it has to be, without AWS"
