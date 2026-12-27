#!/bin/sh
# Checks scripts/install-baws.ps1, the bootstrap that installs `baws` on Windows, with the
# PowerShell of the machine (`pwsh`).
#
#   scripts/check-install-baws-ps1.sh                  # the script, against releases made up here
#   scripts/check-install-baws-ps1.sh --baws PROGRAM   # and PROGRAM, installed by it, runs
#
# It is scripts/check-install-baws.sh for the other script, and shorter: what the two
# scripts share in words is checked there, on the script for sh. Nothing outside a
# temporary directory is touched and nothing is fetched: the releases are directories this
# check makes, which the script reads through BAWS_RELEASE_BASE, the variable it has for
# its tests and for nothing else. On Windows this runs in Git Bash, as the steps of CI do.
#
# What is checked, on any system that has pwsh:
#
#   - the script is PowerShell: `[scriptblock]::Create` takes the whole of it;
#   - a version that is none ("latest", a path, a command, a blank) ends with status 2,
#     before anything is read; so does a BAWS_REPOSITORY that is none.
#
# On a system that is not Windows the script then has to end with status 3 and the line
# that builds baws from source, and that is all: the rest is for Windows.
#
# On Windows:
#
#   - a good install: baws.exe is in place, the bytes of the release; the lines that follow
#     say where it is, its SHA-256, and the `gh attestation verify` command with the
#     repository, the workflow and the tag in it; the first line says that
#     BAWS_RELEASE_BASE is set; nothing is left beside it; with --baws PROGRAM, which is
#     then the program of the release, the installed file runs and says its version;
#   - what it has to refuse, with status 1, and that it then leaves nothing: a program that
#     is another than SHA256SUMS lists; SHA256SUMS without a line for it (which is what a
#     release without a baws for Windows looks like), with two, with one that is no
#     SHA-256; a release without the program; a release without SHA256SUMS;
#   - a baws.exe that is there is replaced by a good install and left as it was by a
#     refused one;
#   - a BAWS_RELEASE_BASE that is neither https:// nor a directory by its full path ends
#     with status 2.
#
# Status: 0 all of it holds; 1 something does not; 2 usage, or there is no pwsh.
set -eu

baws=''
while [ "$#" -gt 0 ]; do
  case $1 in
    --baws)
      [ "$#" -ge 2 ] || { echo "usage: check-install-baws-ps1.sh [--baws PROGRAM]" >&2; exit 2; }
      baws=$2
      shift
      ;;
    *)
      echo "usage: check-install-baws-ps1.sh [--baws PROGRAM]" >&2
      exit 2
      ;;
  esac
  shift
done

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
command -v pwsh >/dev/null 2>&1 || { echo "check-install-baws-ps1.sh: pwsh is not installed: it is what runs scripts/install-baws.ps1" >&2; exit 2; }
if [ -n "$baws" ]; then
  [ -f "$baws" ] || { echo "check-install-baws-ps1.sh: --baws: no such program: $baws" >&2; exit 2; }
fi

case $(uname -s) in
  MINGW* | MSYS* | CYGWIN*) on_windows=yes ;;
  *) on_windows=no ;;
esac
# native PATH: a path as the PowerShell of this system takes one. Git Bash rewrites the
# paths it knows in the arguments and the environment of a program of Windows, and one that
# is written for Windows already is left as it is.
native() {
  if [ "$on_windows" = yes ]; then cygpath -w "$1"; else printf '%s\n' "$1"; fi
}

work=$(mktemp -d "${TMPDIR:-/tmp}/baws-ps1-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
script=$(native "$ROOT/scripts/install-baws.ps1")

fail() {
  printf 'check-install-baws-ps1.sh: %s\n' "$@" >&2
  exit 1
}
say() { echo "== $*"; }

# run ARGUMENTS...: the script, with what it says in $work/out and $work/err, lines ended
# as sh ends them, and its status in $status. The variables of the script are the caller's.
run() {
  status=0
  pwsh -NoProfile -NonInteractive -File "$script" "$@" >"$work/out.raw" 2>"$work/err.raw" </dev/null || status=$?
  tr -d '\r' <"$work/out.raw" >"$work/out"
  tr -d '\r' <"$work/err.raw" >"$work/err"
}
# expect STATUS TEXT WHAT: the last run ended with STATUS and said TEXT on its standard error.
expect() {
  if [ "$status" -ne "$1" ]; then
    fail "$3: status $status, not $1:" "$(cat "$work/out" "$work/err")"
  fi
  grep -q -F -e "$2" "$work/err" || fail "$3: it does not say '$2':" "$(cat "$work/out" "$work/err")"
  say "$3: status $1, \"$2\""
}

# 1. It is PowerShell.
# shellcheck disable=SC2016
SCRIPT_TO_READ=$script pwsh -NoProfile -NonInteractive -Command '[scriptblock]::Create((Get-Content -Raw -LiteralPath $env:SCRIPT_TO_READ)) | Out-Null' ||
  fail "scripts/install-baws.ps1 is not PowerShell that pwsh reads"
# shellcheck disable=SC2016
say "pwsh reads the whole script: $(pwsh -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()' | tr -d '\r')"

# 2. Versions that are none, before anything is read: the release does not even exist.
BAWS_RELEASE_BASE=$(native "$work/none")
BAWS_INSTALL_DIR=$(native "$work/bin")
export BAWS_RELEASE_BASE BAWS_INSTALL_DIR
unset BAWS_REPOSITORY
for version in latest 1.1.0 v1.1 '../v1.1.0' 'v1.1.0; calc' 'v1.1.0 x' v1.1.0+build; do
  run -Version "$version"
  expect 2 "takes the tag of a release" "the version '$version'"
done
unset BAWS_RELEASE_BASE
BAWS_REPOSITORY='no repository' run -Version v9.9.9
expect 2 "BAWS_REPOSITORY takes OWNER/NAME" "a BAWS_REPOSITORY that is none"
[ ! -e "$work/bin" ] || fail "a run that ended with status 2 made the directory to install into"

if [ "$on_windows" = no ]; then
  run -Version v9.9.9
  expect 3 "no release carries a baws for this system" "a system that is not Windows"
  grep -q -F 'blood build baws.main --release -o baws.exe' "$work/err" || fail "the line that builds from source is not there"
  [ ! -e "$work/bin" ] || fail "something was installed on a system that is not Windows"
  echo "check-install-baws-ps1.sh: ok (this is not Windows: the installs were not tried)"
  exit 0
fi

# 3. Releases, made up here.
version=v9.9.9
asset=baws-$version-windows-x86_64.exe
# release NAME: a new directory that stands in for the downloads of a repository, with the
# release $version in it: the program and its SHA256SUMS, as the release workflow writes them.
release() {
  mkdir -p "$work/$1/$version"
  if [ -n "$baws" ]; then
    cp "$baws" "$work/$1/$version/$asset"
  else
    printf 'a baws that is played\n' >"$work/$1/$version/$asset"
  fi
  good=$(cd "$work/$1/$version" && sha256sum "$asset" | cut -d' ' -f1)
  {
    echo "$(printf x | sha256sum | cut -d' ' -f1)  blood-aws-crt-$version-windows-x86_64.tar.gz"
    echo "$(printf y | sha256sum | cut -d' ' -f1)  baws-$version-linux-x86_64"
    echo "$good  $asset"
  } >"$work/$1/$version/SHA256SUMS"
}
# from NAME: the script reads the releases of $work/NAME, and installs into $work/bin.
from() {
  BAWS_RELEASE_BASE=$(native "$work/$1")
  export BAWS_RELEASE_BASE
}
# nothing_left WHAT: the directory to install into holds baws.exe at most.
nothing_left() {
  left=$(find "$work/bin" -mindepth 1 ! -name baws.exe 2>/dev/null | head -n 1)
  [ -z "$left" ] || fail "$1: something is left in the directory: $left"
}
BAWS_REPOSITORY=someone/somewhere
export BAWS_REPOSITORY

release good
from good
run -Version "$version"
[ "$status" -eq 0 ] || fail "a good install: status $status:" "$(cat "$work/out" "$work/err")"
cmp -s "$work/bin/baws.exe" "$work/good/$version/$asset" || fail "a good install: baws.exe is not the file of the release"
nothing_left "a good install"
grep -q -F "installed: $(native "$work/bin")\\baws.exe" "$work/out" || fail "a good install: it does not say where baws.exe is:" "$(cat "$work/out")"
grep -q -F "SHA-256:   $good  (as SHA256SUMS of $version lists it for $asset)" "$work/out" || fail "a good install: it does not say the SHA-256:" "$(cat "$work/out")"
grep -q -F -e "--repo someone/somewhere --signer-workflow someone/somewhere/.github/workflows/release-crt.yml --source-ref refs/tags/$version --deny-self-hosted-runners" "$work/out" ||
  fail "a good install: the gh attestation verify command is not the one the release workflow answers:" "$(cat "$work/out")"
grep -q '^    gh attestation verify .*baws\.exe' "$work/out" || fail "a good install: the command does not name the installed file"
grep -q -F 'BAWS_RELEASE_BASE IS SET' "$work/err" || fail "a good install: it does not say that BAWS_RELEASE_BASE is set"
grep -q -F 'is not on your PATH' "$work/out" || fail "a good install: it does not say that the directory is not on the PATH"
say "a good install: baws.exe is the file of the release, with its SHA-256 and the gh attestation verify command"
if [ -n "$baws" ]; then
  "$work/bin/baws.exe" version | tr -d '\r' >"$work/version"
  grep -q '^baws [0-9]' "$work/version" || fail "the installed baws.exe does not say its version:" "$(cat "$work/version")"
  grep -q -F 'install-baws.ps1 -Version v' "$work/version" || fail "the installed baws.exe does not print the line of this script"
  say "the installed baws.exe runs: $(sed -n 1p "$work/version")"
fi

# What is there stays as it was through every refusal that follows.
cp "$work/bin/baws.exe" "$work/before"
# refused NAME TEXT WHAT: the release NAME is refused with status 1 and TEXT, and nothing changed.
refused() {
  from "$1"
  run -Version "$version"
  expect 1 "$2" "$3"
  grep -q -F 'nothing was installed' "$work/err" || fail "$3: it does not say that nothing was installed"
  cmp -s "$work/bin/baws.exe" "$work/before" || fail "$3: the baws.exe that was there is not as it was"
  nothing_left "$3"
}
release other
printf 'another program\n' >"$work/other/$version/$asset"
refused other "is not the file that was expected" "a program that is another than SHA256SUMS lists"
release unnamed
grep -v -F "$asset" "$work/unnamed/$version/SHA256SUMS" >"$work/sums" && cp "$work/sums" "$work/unnamed/$version/SHA256SUMS"
refused unnamed "has no line for $asset" "SHA256SUMS without a line for it, as a release without a baws for Windows has"
release twice
echo "$good *$asset" >>"$work/twice/$version/SHA256SUMS"
refused twice "has more than one line for $asset" "SHA256SUMS with two lines for it"
release nosum
echo "ABCDEF  $asset" >"$work/nosum/$version/SHA256SUMS"
refused nosum "is no SHA-256" "SHA256SUMS with a line that is no SHA-256"
release gone
rm "$work/gone/$version/$asset"
refused gone "has no file $asset" "a release without the program"
release nosums
rm "$work/nosums/$version/SHA256SUMS"
refused nosums "has no file SHA256SUMS" "a release without SHA256SUMS"

# A good install over what is there replaces it.
printf 'an older baws\n' >"$work/bin/baws.exe"
from good
run -Version "$version"
[ "$status" -eq 0 ] || fail "an install over a baws.exe that is there: status $status:" "$(cat "$work/out" "$work/err")"
cmp -s "$work/bin/baws.exe" "$work/good/$version/$asset" || fail "an install over a baws.exe that is there did not replace it"
nothing_left "an install over a baws.exe that is there"
say "a baws.exe that is there is replaced by a good install, and left as it was by each refusal"

BAWS_RELEASE_BASE='releases\here'
export BAWS_RELEASE_BASE
run -Version "$version"
expect 2 "BAWS_RELEASE_BASE, which is for the tests of this script" "a BAWS_RELEASE_BASE that is no full path"
echo "check-install-baws-ps1.sh: ok"
