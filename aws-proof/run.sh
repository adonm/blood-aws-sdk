#!/bin/sh
# Runs one part of the proof on AWS itself: what docs/project/aws-proof.md describes, and
# what the workflow .github/workflows/aws-proof.yml runs in a job for each part.
#
#   aws-proof/run.sh PART
#   aws-proof/run.sh --build         # builds baws and the programs of the proof, or with
#                                    # PROOF_BUILD_PART=PART what that part runs, alone
#   aws-proof/run.sh --build-sweep   # builds the one program aws-proof/teardown.sh --all runs
#   aws-proof/run.sh --summary       # the results of $PROOF_OUT as a table, in Markdown
#   aws-proof/run.sh --scrub         # replaces the id of the account in what a run keeps
#
# PART is one of: lambda, events, signing, examples, telemetry, app, credentials, streams,
# cloudfront, elasticache, rds, transfer, load, services, memorydb, mrap, refresh. Each
# makes what it needs under the name blood-aws-proof-$PROOF_RUN-..., asks AWS through the
# programs of the proof, and writes one line for each check into $PROOF_OUT/results.tsv.
# It ends with the status 0 when every check passed, 1 when one failed, 2 when it could
# not start.
#
# The programs are those of aws-proof/programs and aws-proof/app, which are packages of
# the workspace, and for the parts `streams` and `services` those of aws-proof/generated
# and aws-proof/services, which call clients that are not checked in: aws-proof/generated.sh
# generates those clients from AWS's models, which it fetches (scripts/fetch-models.sh)
# unless PROOF_MODELS names the `models` directory of a checkout of them, and builds each
# program in a workspace of its own under $PROOF_OUT/generated.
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
#   AWS_REGION   the region everything is made in: one of PROOF_REGIONS of aws-proof/lib.sh
#   PROOF_RUN    what names this run: digits and small letters, 14 at most
#   PROOF_OUT    where results, logs and captured events go (default aws-proof/out)
#
# What a run keeps (the results, the output of each check, the events) names no account:
# the log of a check is cleaned of its id as soon as the check ends, and `--scrub` cleans
# everything once more. It needs no credentials, so the workflow runs it whatever became of
# the part, a part that was stopped at its time limit or cancelled included, and keeps the
# files only when it succeeded: it takes the account from what STS answered earlier in the
# run, or else from PROOF_ROLE_ARN, and ends with the status 1 when it knows neither.
#
# and on the machine: blood, the CRT (scripts/build-crt.sh; for the part `app` one built
# against an older glibc, aws-proof/crt-for-lambda.sh), the AWS CLI version 2, curl,
# jq, openssl, python3, zip, for the parts `app` and `credentials` objdump (and for `app`
# unzip), for the parts `streams` and `services` git, and for the parts that package a
# function without the CRT musl-dev (for arm64 on x86-64 also what scripts/check-lambda.sh
# names, with PROOF_ARM64_SYSROOT).
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH

usage() {
  echo "usage: run.sh lambda|events|signing|examples|telemetry|app|credentials|streams|cloudfront|elasticache|rds|" >&2
  echo "              transfer|load|services|memorydb|mrap|refresh" >&2
  echo "       run.sh --build | --build-sweep | --summary | --scrub" >&2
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

if [ "$1" = --scrub ]; then
  PART=scrub
  # shellcheck source-path=SCRIPTDIR source=lib.sh
  . "$ROOT/aws-proof/lib.sh"
  if scrub_kept; then
    say "what is kept names no account"
    exit 0
  fi
  exit 1
fi

if [ "$1" = --build ]; then
  PART=build
  # shellcheck source-path=SCRIPTDIR source=lib.sh
  . "$ROOT/aws-proof/lib.sh"
  # What one part runs, when the workflow says which: a job is one part, and builds no
  # program of the others. A part builds what is still missing itself.
  case ${PROOF_BUILD_PART:-} in
    '')
      build_baws
      build_programs signing invoke cloudfront tokens xray creds transfer load
      build_app
      ;;
    lambda)
      build_baws
      build_programs invoke
      ;;
    events) build_baws ;;
    signing | mrap) build_programs signing ;;
    examples) ;;
    telemetry) build_programs xray ;;
    cloudfront) build_programs cloudfront ;;
    elasticache | rds | memorydb) build_programs tokens ;;
    credentials | refresh) build_programs creds ;;
    transfer) build_programs transfer ;;
    load) build_programs load ;;
    app)
      build_baws
      build_app
      ;;
    streams)
      # shellcheck source-path=SCRIPTDIR source=generated.sh
      . "$ROOT/aws-proof/generated.sh"
      build_streams
      ;;
    services)
      # shellcheck source-path=SCRIPTDIR source=generated.sh
      . "$ROOT/aws-proof/generated.sh"
      build_regions
      build_services
      ;;
    *) die "PROOF_BUILD_PART is \`$PROOF_BUILD_PART\`, and there is no such part" ;;
  esac
  exit 0
fi

if [ "$1" = --build-sweep ]; then
  PART=build
  # shellcheck source-path=SCRIPTDIR source=lib.sh
  . "$ROOT/aws-proof/lib.sh"
  build_programs buses
  exit 0
fi

PART=$1
case $PART in
  lambda | events | signing | examples | telemetry | app | credentials | streams) ;;
  cloudfront | elasticache | rds | transfer | load | services | memorydb | mrap | refresh) ;;
  *) usage ;;
esac

# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$ROOT/aws-proof/lib.sh"
need_run

for tool in aws curl jq openssl python3 blood; do
  command -v "$tool" >/dev/null 2>&1 || die "no \`$tool\` command"
done
# Whose credentials these are, before anything is made with them.
need_account

say "part $PART of the run $RUN, in $AWS_REGION"
: >>"$RESULTS"

# shellcheck source=/dev/null
. "$ROOT/aws-proof/parts/$PART.sh"

# What stays as an artifact names no account. The workflow does this again in a step of
# its own, which also runs when this line was never reached.
scrub_kept || FAILED=1

if [ "$FAILED" -ne 0 ]; then
  warn "part $PART: at least one check failed"
  exit 1
fi
say "part $PART: every check passed"
