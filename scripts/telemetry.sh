#!/bin/sh
# Runs a `blood` command in the telemetry workspace: telemetry/, where `aws.otel`,
# `aws.metrics` and the program of the guide's page on telemetry live.
#
#   scripts/telemetry.sh pkg fetch        # once for a cache: Blood's `otel`, `metrics`, `http`
#   scripts/telemetry.sh check
#   scripts/telemetry.sh lint
#   scripts/telemetry.sh test
#   scripts/telemetry.sh build telemetry.example.main -o telemetry-example
#   scripts/telemetry.sh                  # only brings the copy of the runtime up to date
#
# Why there are two workspaces. The packages of telemetry/ depend on packages of Blood's own
# repository (`otel`, `metrics`, `http`), which have to be fetched and need grants and a
# package.lock. The workspace at the root of the repository depends on nothing that is
# fetched: it is checked, tested and built straight from a clone, which is how `baws` is
# built and how `baws add` builds the generator of another release. So the packages that
# need Blood's are members of a workspace of their own.
#
# Why this script. They depend on the runtime, `aws`, and Blood 0.0.25 takes a package of
# this repository only from inside the workspace: a `Dep` with `source: .Path` that leaves
# the directory of workspace.blood is refused ("does not resolve to a workspace member;
# declare both packages in a workspace at their common ancestor"), a member `../aws` is
# refused ("is not inside the checkout"), and so is a symbolic link to it ("a package path
# is a real directory inside the checkout"). So telemetry/workspace.blood names `aws`,
# `aws/crt` and the clients the program calls as members of its own, and this script puts
# them there: telemetry/aws is a copy of the files of ../aws, made anew at every run and
# ignored by git. Never edit the copy. A `blood` command run in telemetry/ by hand uses the
# copy as this script last left it.
#
# The CRT goes with the copy when aws/crt/vendor holds one (scripts/build-crt.sh): the
# program links it. Checking, the linter and the tests of the two packages need none.
#
# The exit status is that of the `blood` command.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH

there=$ROOT/telemetry

# The members of telemetry/workspace.blood that are the runtime's: `aws`, and what is under it.
members=$(sed -n 's/.*members: *\[\(.*\)\].*/\1/p' "$there/workspace.blood" | tr ',' '\n' | sed -n 's/^ *"\(aws[^"]*\)" *$/\1/p')
if [ "$(printf '%s\n' "$members" | sed -n 1p)" != aws ]; then
  echo "telemetry.sh: telemetry/workspace.blood does not name \`aws\` first among its members" >&2
  exit 1
fi

# One Blood for both workspaces: the runtime is checked by the one at the root, and the
# copy of it here must not be checked by another.
pin() { sed -n 's/.*toolchain: *"\([0-9][0-9.]*\)".*/\1/p' "$1"; }
if [ "$(pin "$ROOT/workspace.blood")" != "$(pin "$there/workspace.blood")" ]; then
  echo "telemetry.sh: workspace.blood pins Blood $(pin "$ROOT/workspace.blood") and" \
    "telemetry/workspace.blood pins Blood $(pin "$there/workspace.blood")" >&2
  exit 1
fi

rm -rf "$there/aws"
mkdir "$there/aws"
for member in $members; do
  case $member in
    aws)
      # The runtime: the files of aws/ itself. Its directories are other packages.
      cp -p "$ROOT"/aws/*.blood "$there/aws/"
      ;;
    aws/*/* | *..*)
      echo "telemetry.sh: telemetry/workspace.blood names \`$member\`, which is no package of aws/" >&2
      exit 1
      ;;
    *)
      cp -Rp "$ROOT/$member" "$there/$member"
      ;;
  esac
done
# The linter reads its settings at the root of a workspace, and the copy is held to the
# same ones as the runtime it is a copy of.
cp -p "$ROOT/blood-lint.json" "$there/blood-lint.json"

[ $# -gt 0 ] || exit 0
cd "$there"
exec blood "$@"
