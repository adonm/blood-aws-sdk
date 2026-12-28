#!/bin/sh
# Checks how scripts/check-lambda.sh comes to the mount namespace it runs the extension in:
# that it asks for root only when told to, and that a temporary directory with a space in
# its name is no obstacle.
#
#   scripts/check-lambda-ways.sh
#
# It runs check-lambda.sh three or four times, a minute each, with TMPDIR set to a directory
# whose name has a space:
#
#   1. with an `unshare` that makes no namespace and a `sudo` that only writes down what it
#      was asked, both first on PATH, and nothing set: the extension is left out, the script
#      says so and passes, and `sudo` was not asked for anything;
#   2. the same with LAMBDA_CHECK_SUDO=1: `sudo` was asked for `-n unshare -m` with the two
#      paths of the script, each as one argument;
#   3. the same with LAMBDA_CHECK_EXTENSION=require: `sudo` was asked, and the script fails,
#      as no namespace could be made;
#   4. with the real `unshare`, where this user may make a mount namespace with it (root, or
#      a system that lets a user make one), and LAMBDA_CHECK_EXTENSION=require: the
#      extension runs. Left out, and said, where this user may not.
#
# It needs what check-lambda.sh needs, and takes the same variables: AWS_LAMBDA_RIE for an
# emulator that is already there, LAMBDA_CHECK_PORT. Nothing here runs as root that was not
# root already: the `sudo` of runs 1 to 3 is the stand-in.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)

say() { printf '== %s\n' "$*"; }
fail() {
  echo "check-lambda-ways.sh: $*" >&2
  if [ -f "$work/out.log" ]; then
    echo "--- what check-lambda.sh said:" >&2
    cat "$work/out.log" >&2
  fi
  exit 1
}

work=$(mktemp -d "${TMPDIR:-/tmp}/aws-lambda-ways.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM
mkdir "$work/bin" "$work/a b"

# Where the real unshare is, before the stand-in hides it.
real_unshare=$(command -v unshare || :)

# The stand-ins: an unshare that makes nothing, and a sudo that writes each of its
# arguments on a line of its own, an empty line behind each call, and does nothing.
printf '%s\n' '#!/bin/sh' 'exit 1' >"$work/bin/unshare"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' 'for a in "$@"; do printf "%s\n" "$a"; done >>"$SUDO_ASKED"' 'echo >>"$SUDO_ASKED"' 'exit 1' >"$work/bin/sudo"
chmod 755 "$work/bin/unshare" "$work/bin/sudo"

# run_with NAME=value...: check-lambda.sh with the stand-ins and those variables; its
# status is left in $status, what it said in $work/out.log, what sudo was asked in
# $work/sudo.log.
run_with() {
  : >"$work/sudo.log"
  status=0
  env PATH="$work/bin:$PATH" TMPDIR="$work/a b" SUDO_ASKED="$work/sudo.log" "$@" \
    sh "$ROOT/scripts/check-lambda.sh" >"$work/out.log" 2>&1 || status=$?
}

say "1: nothing set, and no namespace can be made as this user"
run_with LAMBDA_CHECK_EXTENSION='' LAMBDA_CHECK_SUDO='' LAMBDA_CHECK_UNSHARE=''
[ "$status" -eq 0 ] || fail "run 1 ended with $status: it was to leave the extension out and pass"
grep -qF 'the extension was packaged and is not run here' "$work/out.log" || fail "run 1 did not say that the extension is not run"
[ ! -s "$work/sudo.log" ] || fail "run 1 asked sudo, and nothing had asked for that: $(tr '\n' ' ' <"$work/sudo.log")"
grep -qF 'LAMBDA_CHECK_SUDO=1' "$work/out.log" || fail "run 1 did not say how sudo may be tried"

say "2: LAMBDA_CHECK_SUDO=1 lets sudo be tried, and each path is one argument"
run_with LAMBDA_CHECK_EXTENSION='' LAMBDA_CHECK_SUDO=1 LAMBDA_CHECK_UNSHARE=''
[ "$status" -eq 0 ] || fail "run 2 ended with $status: it was to leave the extension out and pass"
asked=$(tr '\n' '|' <"$work/sudo.log")
case "$asked" in
  "-n|unshare|-m|$work/a b/aws-lambda-check."*"/ext/beside.sh|$work/a b/aws-lambda-check."*"/ext/opt|test|-x|/opt/extensions/watcher||") ;;
  *) fail "run 2 asked sudo for something else than \`-n unshare -m BESIDE OPT test -x /opt/extensions/watcher\`, each path one argument: $asked" ;;
esac

say "3: LAMBDA_CHECK_EXTENSION=require tries sudo too, and fails where nothing works"
run_with LAMBDA_CHECK_EXTENSION=require LAMBDA_CHECK_SUDO='' LAMBDA_CHECK_UNSHARE=''
[ "$status" -eq 1 ] || fail "run 3 ended with $status: it was to fail, as the extension could not run"
grep -qF 'the extension cannot be checked' "$work/out.log" || fail "run 3 did not say why it failed"
[ -s "$work/sudo.log" ] || fail "run 3 did not ask sudo, and LAMBDA_CHECK_EXTENSION=require is to"

if [ -n "$real_unshare" ] && { "$real_unshare" -m true 2>/dev/null || "$real_unshare" -U -r -m true 2>/dev/null; }; then
  say "4: the extension runs from a temporary directory with a space in its name"
  status=0
  env TMPDIR="$work/a b" LAMBDA_CHECK_EXTENSION=require LAMBDA_CHECK_SUDO='' LAMBDA_CHECK_UNSHARE='' \
    sh "$ROOT/scripts/check-lambda.sh" >"$work/out.log" 2>&1 || status=$?
  [ "$status" -eq 0 ] || fail "run 4 ended with $status"
  grep -qF '== extension: it was told of the shutdown' "$work/out.log" || fail "run 4 passed without the extension having run"
else
  say "4 is left out: this user may make no mount namespace (unshare -m), so the extension cannot run here"
fi

say "ok: check-lambda.sh asks for root only when told to, and takes a temporary directory with a space"
