#!/bin/sh
# Fetches the OpenTelemetry Collector that scripts/check-telemetry.sh sends the spans of the
# telemetry program to: `otelcol`, the core distribution, of one pinned release of
# https://github.com/open-telemetry/opentelemetry-collector-releases.
#
#   scripts/fetch-otelcol.sh DIR        # puts DIR/otelcol there, and prints its path
#
# The archive is fetched over HTTPS from the assets of the release on github.com, held
# against the SHA-256 written below, and only then unpacked: a tag and the assets of a
# release can be moved, and a program is run out of this one. Of the archive only the file
# `otelcol` is taken. DIR is made when it is not there; an `otelcol` that is there is
# replaced.
#
# One system has a pin: Linux on x86-64, which is where CI runs the check, and where the
# sum was taken: on 2026-12-28, from the asset itself as GitHub served it, since the
# release carries no file of sums beside its archives. So the sum says that the archive is
# the one that was fetched and run that day, and not who built it. To move to another
# release: change VERSION, fetch the archive, read what it is, and write its `sha256sum`.
# On any other system the script ends with status 3: install a Collector some other way and
# name it to the check, `OTELCOL=/path/to/otelcol scripts/check-telemetry.sh`.
#
# Needs curl, tar, and sha256sum or shasum. The exit status: 0, 1 when the archive could not
# be fetched or is another than the pinned one, 2 for a wrong command line, 3 where no
# archive is pinned for this system.
set -eu

VERSION=0.167.0
SHA256_LINUX_X86_64=e8a6ff7207221f7db70772c3eb9fdacee8d90153c8809fb34cfc2bf3037b02b2
RELEASES=https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download

if [ $# -ne 1 ] || [ -z "$1" ] || [ "${1#-}" != "$1" ]; then
  echo "usage: fetch-otelcol.sh DIR" >&2
  exit 2
fi
dir=$1

case "$(uname -sm)" in
  "Linux x86_64")
    asset=otelcol_${VERSION}_linux_amd64.tar.gz
    want=$SHA256_LINUX_X86_64
    ;;
  *)
    echo "fetch-otelcol.sh: no archive of the Collector is pinned for $(uname -sm), only for Linux x86_64:" \
      "install otelcol some other way and name it, OTELCOL=/path/to/otelcol scripts/check-telemetry.sh" >&2
    exit 3
    ;;
esac

for tool in curl tar; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "fetch-otelcol.sh: $tool is not installed" >&2
    exit 1
  fi
done

work=$(mktemp -d "${TMPDIR:-/tmp}/aws-otelcol.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

if ! curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o "$work/$asset" "$RELEASES/v$VERSION/$asset"; then
  echo "fetch-otelcol.sh: could not fetch $RELEASES/v$VERSION/$asset (curl's message is above)" >&2
  exit 1
fi
if command -v sha256sum >/dev/null 2>&1; then
  got=$(sha256sum "$work/$asset" | cut -d' ' -f1)
else
  got=$(shasum -a 256 "$work/$asset" | cut -d' ' -f1)
fi
if [ "$got" != "$want" ]; then
  echo "fetch-otelcol.sh: $asset has the SHA-256 $got, and the one pinned here is $want:" \
    "nothing of it was unpacked" >&2
  exit 1
fi

# Unpacked beside the download first: only the one file leaves the scratch directory.
mkdir "$work/unpacked"
tar -xzf "$work/$asset" -C "$work/unpacked" otelcol
mkdir -p "$dir"
mv -f "$work/unpacked/otelcol" "$dir/otelcol"
chmod 755 "$dir/otelcol"
printf '%s\n' "$dir/otelcol"
