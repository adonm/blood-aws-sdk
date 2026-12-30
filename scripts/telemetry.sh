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
# Why this script. They depend on the runtime, `aws`, and Blood 0.0.28 takes a package of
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
# What is copied. Of the runtime, the files `aws/*.blood`. Of each other member, what git
# tracks in its directory and what git neither tracks nor ignores (a file that is new and
# not yet added), as it stands in the working tree: not what .gitignore names, so not what
# a build left there (`aws/crt/vendor.new.*`, `aws/crt/vendor.old.*`, `*.log`). In a tree
# that is no git checkout, the whole directory of the member, less `vendor*`.
#
# The one exception is the CRT, which is ignored and has to go with the copy: when
# aws/crt/vendor holds one (scripts/build-crt.sh), the program links it. It is not copied
# but linked, file by file (`cp -Rl`, hard links), which takes no time and no room and is
# always what aws/crt/vendor holds; where the file system makes no such links, it is
# copied. Checking, the linter and the tests of the two packages need no CRT.
#
# The sources are copied at every run, and not only when one changed: they are a few MB,
# and a copy that is made anew cannot hold a file that is gone from ../aws.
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

work=$(mktemp -d "${TMPDIR:-/tmp}/aws-telemetry-copy.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  in_git=yes
else
  in_git=no
fi

# Copies the directory of the member $1: what git tracks there and what it neither tracks
# nor ignores, less what is deleted in the working tree. Each step ends the script when it
# fails; none is on the left of a pipe, where a failure would go unnoticed.
copy_member() {
  if [ "$in_git" = no ]; then
    cp -Rp "$ROOT/$1" "$there/$1"
    rm -rf "$there/$1"/vendor "$there/$1"/vendor.*
    return 0
  fi
  git -C "$ROOT" ls-files --cached --others --exclude-standard -- "$1" >"$work/listed"
  git -C "$ROOT" ls-files --deleted -- "$1" >"$work/deleted"
  LC_ALL=C sort -u "$work/listed" >"$work/listed.sorted"
  LC_ALL=C sort -u "$work/deleted" >"$work/deleted.sorted"
  LC_ALL=C comm -23 "$work/listed.sorted" "$work/deleted.sorted" >"$work/files"
  mkdir -p "$there/$1"
  [ -s "$work/files" ] || return 0
  tar -C "$ROOT" -T "$work/files" -cf "$work/member.tar"
  tar -xpf "$work/member.tar" -C "$there"
  rm -f "$work/member.tar"
}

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
      copy_member "$member"
      ;;
  esac
done
# The CRT, where there is one and the binding to it is a member: linked, or else copied.
if [ -d "$ROOT/aws/crt/vendor" ] && [ -d "$there/aws/crt" ]; then
  if ! cp -Rl "$ROOT/aws/crt/vendor" "$there/aws/crt/vendor" 2>/dev/null; then
    rm -rf "$there/aws/crt/vendor"
    cp -Rp "$ROOT/aws/crt/vendor" "$there/aws/crt/vendor"
  fi
fi
# The linter reads its settings at the root of a workspace, and the copy is held to the
# same ones as the runtime it is a copy of.
cp -p "$ROOT/blood-lint.json" "$there/blood-lint.json"

# The scratch directory is taken away here: after `exec` nothing of this script runs.
rm -rf "$work"
trap - EXIT
[ $# -gt 0 ] || exit 0
cd "$there"
exec blood "$@"
