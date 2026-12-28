#!/bin/sh
# Runs one part of the proof on AWS itself: what docs/project/aws-proof.md describes, and
# what the workflow .github/workflows/aws-proof.yml runs in a job for each part.
#
#   aws-proof/run.sh PART
#   aws-proof/run.sh --build         # builds baws and the programs of aws-proof/programs
#   aws-proof/run.sh --summary       # the results of $PROOF_OUT as a table, in Markdown
#
# PART is one of: lambda, events, signing, examples, cloudfront, elasticache, rds,
# memorydb, telemetry, mrap. Each makes what it needs under the name
# blood-aws-proof-$PROOF_RUN-..., asks AWS through the programs of aws-proof/programs, and
# writes one line for each check into $PROOF_OUT/results.tsv. It ends with the status 0
# when every check passed, 1 when one failed, 2 when it could not start.
#
# A part builds what it needs unless `--build` did: the workflow builds first, so that the
# hour its credentials last is spent on AWS.
#
# A part deletes nothing: aws-proof/teardown.sh does, by the prefix, whether or not the
# part came to its end. Run it after every part.
#
# It needs credentials for the role of aws-proof/role.yaml where the AWS CLI and the CRT's
# default chain look (the workflow puts them in the environment), and:
#
#   AWS_REGION   the region everything is made in
#   PROOF_RUN    what names this run: digits and small letters, 14 at most
#   PROOF_OUT    where results, logs and captured events go (default aws-proof/out)
#
# and on the machine: blood, the CRT (scripts/build-crt.sh), the AWS CLI version 2, curl,
# jq, openssl, python3, zip, and for the parts that package a function musl-dev (for arm64
# on x86-64 also what scripts/check-lambda.sh names, with PROOF_ARM64_SYSROOT).
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH

usage() {
  echo "usage: run.sh lambda|events|signing|examples|cloudfront|elasticache|rds|memorydb|telemetry|mrap" >&2
  echo "       run.sh --build | --summary" >&2
  exit 2
}

[ $# -eq 1 ] || usage

if [ "$1" = --summary ]; then
  OUT=${PROOF_OUT:-$ROOT/aws-proof/out}
  echo "| Part | Check | Result | |"
  echo "|---|---|---|---|"
  # Every results.tsv under $OUT: the workflow gathers one of each part there.
  find "$OUT" -name results.tsv -type f | sort | while IFS= read -r file; do
    while IFS='	' read -r part name state detail; do
      echo "| $part | $name | $state | $detail |"
    done <"$file"
  done
  exit 0
fi

if [ "$1" = --build ]; then
  PART=build
  # shellcheck source-path=SCRIPTDIR source=lib.sh
  . "$ROOT/aws-proof/lib.sh"
  build_baws
  build_programs signing invoke cloudfront tokens xray
  exit 0
fi

PART=$1
case $PART in
  lambda | events | signing | examples | cloudfront | elasticache | rds | memorydb | telemetry | mrap) ;;
  *) usage ;;
esac

# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$ROOT/aws-proof/lib.sh"
need_run

for tool in aws curl jq openssl python3 blood; do
  command -v "$tool" >/dev/null 2>&1 || die "no \`$tool\` command"
done

say "part $PART of the run $RUN, in $AWS_REGION"
: >>"$RESULTS"

# shellcheck source=/dev/null
. "$ROOT/aws-proof/parts/$PART.sh"

# What stays as an artifact names no account.
for file in "$OUT"/logs/* "$OUT"/events/* "$RESULTS"; do
  if [ -f "$file" ]; then
    scrub <"$file" >"$file.scrubbed"
    mv "$file.scrubbed" "$file"
  fi
done

if [ "$FAILED" -ne 0 ]; then
  warn "part $PART: at least one check failed"
  exit 1
fi
say "part $PART: every check passed"
