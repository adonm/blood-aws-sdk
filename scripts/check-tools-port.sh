#!/bin/sh
# Holds the repository's tools that are written in Blood since 1.5.0 (tools/) against the
# Python they replace, as 1.4.0 has it: both read this checkout, and what they print, on
# both streams, and how they end has to be the same, byte for byte.
#
#   scripts/check-tools-port.sh          # against v1.4.0
#   scripts/check-tools-port.sh REF      # against the scripts of another commit that has them
#
# What is compared:
#
#   - scripts/check-surface.sh --print, and the check itself;
#   - scripts/check-models-update.sh, with --adds and without, on the checked-in clients of
#     v1.3.0 and those of this checkout, in both orders: 1.4.0 added to them, so that one
#     order is an update that only adds and the other one that removes;
#   - scripts/check-generator-compat.sh --coverage on the checked-in clients, with a list
#     of services that reaches everything and with one that does not.
#
# The Python is not in the checkout: it is read out of REF with `git archive` (and REF
# fetched, as scripts/check-generator-compat.sh fetches one, where the clone does not have
# it) into a temporary directory that is removed. scripts/crt-pins.sh is not compared
# here: scripts/check-add-client.sh holds the checked-in baws/crt_pins.blood, which the sh
# of 1.4.0 wrote, against what the tool writes.
#
# This is for one release: when 1.6.0 is prepared, remove this script, its step in
# .github/workflows/ci.yml and its entry in docs/reference/scripts.md. A change of what a
# tool prints, made on purpose before that, is the other reason to remove it.
#
# It needs blood on PATH or in ~/.blood/bin, git, python3, tar, awk and cmp.
set -eu

case $# in
  0) ref=v1.4.0 ;;
  1) ref=$1 ;;
  *)
    echo "usage: scripts/check-tools-port.sh [REF]" >&2
    exit 2
    ;;
esac

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH
for tool in blood git python3 tar awk cmp; do
  command -v "$tool" >/dev/null 2>&1 || { echo "check-tools-port.sh: no \`$tool\` command" >&2; exit 2; }
done

# The release whose checked-in clients are compared with those of this checkout.
CLIENTS_REF=v1.3.0

cd "$root"
for wanted in "$ref" "$CLIENTS_REF"; do
  if ! git rev-parse --verify --quiet "$wanted^{commit}" >/dev/null; then
    git fetch --quiet --depth 1 origin "refs/tags/$wanted:refs/tags/$wanted" ||
      { echo "check-tools-port.sh: no commit $wanted here, and no such tag at origin" >&2; exit 2; }
  fi
done

work=$(mktemp -d "${TMPDIR:-/tmp}/aws-tools-port.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

# then/: the scripts of REF, with this checkout's sources and surface beside them, since a
# script reads the tree it is in. tree/: the clients $CLIENTS_REF has checked in. clients/: those of
# this checkout, and nothing else under their aws/.
mkdir "$work/then" "$work/tree" "$work/clients" "$work/clients/aws"
git archive "$ref" scripts/check-surface.sh scripts/blood_decls.py scripts/check-models-update.sh \
  scripts/check-generator-compat.sh | tar -x -C "$work/then" ||
  { echo "check-tools-port.sh: $ref does not have the scripts in Python" >&2; exit 2; }
for part in aws telemetry api; do
  ln -s "$root/$part" "$work/then/$part"
done
git archive "$CLIENTS_REF" aws | tar -x -C "$work/tree"
services=''
for dir in "$root"/aws/*/; do
  dir=${dir%/}
  if [ -f "$dir/service.blood" ]; then
    services="$services ${dir##*/}"
  elif [ ! -f "$dir/test.blood" ]; then
    continue
  fi
  cp -R "$dir" "$work/clients/aws/"
done
[ -n "$services" ] || { echo "check-tools-port.sh: no generated client under aws/" >&2; exit 2; }

compared=0
failed=0
# same WHAT: the two runs of WHAT, whose output and status are in $work/a.* and $work/b.*,
# said and ended the same.
same() {
  compared=$((compared + 1))
  if [ "$(cat "$work/a.status")" = "$(cat "$work/b.status")" ] &&
    cmp -s "$work/a.out" "$work/b.out" && cmp -s "$work/a.err" "$work/b.err"; then
    echo "same: $1 (status $(cat "$work/a.status"), $(($(wc -l <"$work/a.out") + $(wc -l <"$work/a.err"))) lines)"
    return
  fi
  failed=$((failed + 1))
  echo "check-tools-port.sh: $1: the Python of $ref (<) and the tool in Blood (>) differ" >&2
  echo "  status: $(cat "$work/a.status") and $(cat "$work/b.status")" >&2
  diff "$work/a.out" "$work/b.out" | sed -n '1,20p' >&2 || :
  diff "$work/a.err" "$work/b.err" | sed -n '1,20p' >&2 || :
}
# ran SIDE COMMAND...: runs the command, and keeps what it said and its status as SIDE's.
ran() {
  side=$1
  shift
  status=0
  "$@" >"$work/$side.out" 2>"$work/$side.err" || status=$?
  echo "$status" >"$work/$side.status"
}

ran a sh "$work/then/scripts/check-surface.sh" --print
ran b sh "$root/scripts/check-surface.sh" --print
same "check-surface.sh --print"
ran a sh "$work/then/scripts/check-surface.sh"
ran b sh "$root/scripts/check-surface.sh"
same "check-surface.sh"

for option in '' '--adds '; do
  for order in "$work/tree $root" "$root $work/tree"; do
    # shellcheck disable=SC2086
    ran a sh "$work/then/scripts/check-models-update.sh" $option $order
    # shellcheck disable=SC2086
    ran b sh "$root/scripts/check-models-update.sh" $option $order
    case $order in
      "$root "*) same "check-models-update.sh ${option}CHECKOUT $CLIENTS_REF" ;;
      *) same "check-models-update.sh ${option}$CLIENTS_REF CHECKOUT" ;;
    esac
  done
done

# The script of REF has its own list of services: here it is given the list under test.
# coverage LIST...: both, with those services as SERVICES.
coverage() {
  awk -v list="$*" '
    /^SERVICES="/ { print "SERVICES=\"" list "\""; if (!/^SERVICES=".*"$/) skip = 1; next }
    skip { if (/"$/) skip = 0; next }
    { print }' "$work/then/scripts/check-generator-compat.sh" >"$work/then/scripts/coverage.sh"
  ran a sh "$work/then/scripts/coverage.sh" --coverage "$work/clients"
  (
    AWS_TOOLS_START=$root
    export AWS_TOOLS_START
    ran b blood run aws.tools.main -- coverage "$work/clients" "$@"
  )
  same "check-generator-compat.sh --coverage, SERVICES=\"$*\""
}
# shellcheck disable=SC2086
coverage $services
coverage sqs
coverage sqs s3 no-such-service

if [ "$failed" -ne 0 ]; then
  echo "check-tools-port.sh: $failed of $compared comparisons differ" >&2
  exit 1
fi
echo "ok: the tools in Blood say what the Python of $ref says ($compared comparisons)"
