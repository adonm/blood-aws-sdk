#!/bin/sh
# Checks the telemetry workspace, telemetry/: `aws.otel`, `aws.metrics`, `aws.otlp` and the
# program of the guide's page on telemetry, which depend on packages of Blood's own repository and are
# therefore no members of the workspace at the root (scripts/telemetry.sh says why, and how
# the runtime gets into that workspace).
#
#   scripts/build-crt.sh            # once: the program links the AWS Common Runtime
#   scripts/check-telemetry.sh
#   OTELCOL=/path/to/otelcol scripts/check-telemetry.sh    # with a Collector that is installed
#   scripts/check-telemetry.sh --no-collector              # without the last step
#
# It runs, in telemetry/, with the runtime as this checkout has it:
#
#   - `blood pkg fetch`: Blood's `otel`, `metrics`, `http` and what they depend on, as
#     telemetry/package.lock pins them, and the lock has to be afterwards what it was. Where
#     the fetch changed it, the script shows the change, puts the file back as it was, says
#     so, and fails. This is the one step that needs a network, and only for a cache that
#     does not hold them;
#   - `blood check`, `blood lint`, and `blood test` of the three packages and of the program;
#   - `blood build telemetry.example.main`, and one run of the program against two stand-ins
#     on this machine, one for Amazon SQS and AWS X-Ray and one for an OpenTelemetry
#     collector, which takes spans and metrics (scripts/telemetry-stand-ins.py, which says
#     what it checks);
#   - the program again, twice, against the stand-in for Amazon SQS and the OpenTelemetry
#     Collector itself, the program `otelcol`: the spans and the metrics the Collector
#     accepted over OTLP and wrote out are held to the same checks, and the Collector
#     scrapes the metrics the program printed (the same script, with `--collector`).
#
# The Collector is the one `OTELCOL` names, a program that is installed; without that
# variable, the pinned release that scripts/fetch-otelcol.sh fetches from github.com into a
# scratch directory, about 50 MB, held against a SHA-256. That script has a pin for Linux on
# x86-64 only: on another system, name a Collector with `OTELCOL` or say `--no-collector`.
#
# The last two steps need the CRT, in aws/crt/vendor or installed (scripts/install-crt.sh),
# and python3. Without a CRT the script fails there, and without a Collector at the last
# step: it leaves nothing out without being told to, and `--no-collector` is how it is
# told. CI runs it on every push, with the Collector.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH

collector=yes
case $# in
  0) ;;
  1)
    if [ "$1" != --no-collector ]; then
      echo "usage: check-telemetry.sh [--no-collector]" >&2
      exit 2
    fi
    collector=no
    ;;
  *)
    echo "usage: check-telemetry.sh [--no-collector]" >&2
    exit 2
    ;;
esac
if ! command -v python3 >/dev/null 2>&1; then
  echo "check-telemetry.sh: python3 is not installed: the stand-ins are written in it" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/aws-telemetry.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

say() { printf '== %s\n' "$*"; }

say "blood pkg fetch: Blood's own packages, as telemetry/package.lock pins them"
cp "$ROOT/telemetry/package.lock" "$work/package.lock"
fetched=0
"$ROOT/scripts/telemetry.sh" pkg fetch || fetched=$?
if ! cmp -s "$ROOT/telemetry/package.lock" "$work/package.lock"; then
  echo "check-telemetry.sh: blood pkg fetch changed telemetry/package.lock:" \
    "it did not pin what the workspace depends on. The change (- as it was, + as fetched):" >&2
  diff -u "$work/package.lock" "$ROOT/telemetry/package.lock" >&2 || :
  # The checkout is left as it was found: a lock to commit is written on purpose, with
  # `scripts/telemetry.sh pkg lock`, and not by a check that failed.
  cp "$work/package.lock" "$ROOT/telemetry/package.lock"
  echo "check-telemetry.sh: telemetry/package.lock is put back as it was" >&2
  exit 1
fi
if [ "$fetched" -ne 0 ]; then
  echo "check-telemetry.sh: blood pkg fetch ended with status $fetched" >&2
  exit 1
fi
say "blood check"
"$ROOT/scripts/telemetry.sh" check
say "blood lint"
# The linter's exit status does not say whether it found anything: its last line does.
"$ROOT/scripts/telemetry.sh" lint | tee "$work/lint.out"
if ! grep -q '^ok: 0 lint findings' "$work/lint.out"; then
  echo "check-telemetry.sh: the linter has findings in the telemetry workspace" >&2
  exit 1
fi
say "blood test: aws.otel, aws.metrics, aws.otlp, the program"
"$ROOT/scripts/telemetry.sh" test otel metrics otlp example

say "blood build telemetry.example.main"
"$ROOT/scripts/telemetry.sh" build telemetry.example.main -o "$work/telemetry-example"
say "the program against a stand-in for Amazon SQS and one for a collector"
python3 "$ROOT/scripts/telemetry-stand-ins.py" "$work/telemetry-example"

if [ "$collector" = no ]; then
  echo "ok: the telemetry workspace is checked, linted and tested, and its program ran" \
    "against the stand-ins. Not against an OpenTelemetry Collector: --no-collector was given"
  exit 0
fi
if [ -n "${OTELCOL:-}" ]; then
  say "the OpenTelemetry Collector that OTELCOL names: $OTELCOL"
  otelcol=$OTELCOL
else
  say "the OpenTelemetry Collector, the pinned release, fetched from github.com"
  otelcol=$("$ROOT/scripts/fetch-otelcol.sh" "$work/otelcol")
fi
say "the program against a stand-in for Amazon SQS and the OpenTelemetry Collector"
python3 "$ROOT/scripts/telemetry-stand-ins.py" --collector "$otelcol" "$work/telemetry-example"

echo "ok: the telemetry workspace is checked, linted and tested, and its program ran," \
  "against the stand-ins and against the OpenTelemetry Collector"
