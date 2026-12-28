#!/bin/sh
# Writes baws/crt_pins.blood: what identifies the CRT this checkout builds, for `baws doctor`.
#
#     scripts/crt-pins.sh           # write the file again
#     scripts/crt-pins.sh --check   # fail when the file is not what this would write
#
# The file holds the table of scripts/build-crt.sh (`--pins`: each library with its tag and its
# commit), the SHA-256 of every patch under aws/crt/patches and that of scripts/build-crt.sh
# itself, which are what the manifest of an archive of the CRT says the archive was built
# from (scripts/package-crt.sh, the lines `library:`, `patch:` and `build-script:`). `baws doctor` holds the manifest of an installed CRT against it,
# to tell a CRT of another release that is the same CRT from one that is not. A program does
# not run a script, so `baws` carries the table as a constant, and this script is what keeps
# the constant and the table one: run it after a pin, a patch or scripts/build-crt.sh changes.
# scripts/check-add-client.sh runs it with --check.
#
# --check also holds docs/data/crt-history.json, which says which CRT each release was built on
# (the table of README.md and of the website), against the same three things: its first entry
# has to be this CRT. `node docs/scripts/crt-history.mjs --write` writes that one, and the build
# of the website checks the rest of it.
#
# It is written in Blood: `crt-pins` of the repository's tools (tools/crt_pins.blood), which
# this script runs in the root of the repository. It was sh up to 1.4.0, and writes the
# file that one wrote, byte for byte. The table is still asked of scripts/build-crt.sh,
# which stays in sh. It needs Blood and sh; the patches are listed in the order of their
# names as bytes, whatever the locale.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH
command -v blood >/dev/null 2>&1 || { echo "crt-pins.sh: needs Blood: no \`blood\` on the PATH or in $HOME/.blood/bin" >&2; exit 1; }

cd "$ROOT"
exec blood run aws.tools.main -- crt-pins "$@"
