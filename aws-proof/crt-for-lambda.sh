#!/bin/sh
# Builds the AWS Common Runtime into aws/crt/vendor against an older glibc than the one of
# the machine, in a container of Ubuntu 22.04: for the part `app` of the proof, whose
# functions link the CRT and run on AWS Lambda.
#
#   aws-proof/crt-for-lambda.sh
#
# Why. A function that calls AWS is linked to the C library of the machine it is built on
# (`baws lambda package --dynamic`), and Lambda's runtime provided.al2023 has glibc 2.34. A
# CRT built on Ubuntu 24.04, which has glibc 2.39, asks for glibc 2.38: AWS-LC's bcm.c is
# compiled with _GNU_SOURCE, and the headers of glibc 2.38 and later then name
# __isoc23_strtol and __isoc23_sscanf where the source says strtol and sscanf. The first run
# of the part on AWS built its CRT on the runner, and no function started. The CRT archives
# of a release are built on Ubuntu 22.04 for this reason (.github/workflows/
# crt-archives.yml), and what a user is told is to link against those (docs/guide/lambda.md,
# "Calling AWS from the function"). A branch between two releases may pin other libraries
# than the last release packed, so the proof does not take that archive: it builds what the
# branch pins the way a release would, with the same script on the same system.
#
# The programs of the part that run on the runner link the same libraries: what is built
# against an older glibc runs on a later one.
#
# Needs docker, and the network: the image, the packages of Ubuntu and the pinned sources.
# aws/crt/vendor is replaced whole.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)

# The image by its digest: a tag can be moved.
IMAGE='ubuntu:22.04@sha256:f8094bc50f643efc04935a4bc01e4050c7e117cfaefc6653c8215aa876f7762f'

if [ "${1:-}" = --inside ]; then
  # In the container, as root. $2 and $3: the user and the group aws/crt/vendor is to be of.
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q --no-install-recommends ca-certificates gcc libc6-dev cmake ninja-build git
  echo "== $(getconf GNU_LIBC_VERSION), $(gcc --version | head -n 1)"
  rm -rf "$ROOT/aws/crt/vendor"
  status=0
  CRT_WORK_DIR=/tmp/crt-work "$ROOT/scripts/build-crt.sh" || status=$?
  # Also when the build failed: what it left is the caller's to remove.
  [ ! -d "$ROOT/aws/crt/vendor" ] || chown -R "$2:$3" "$ROOT/aws/crt/vendor"
  exit "$status"
fi

[ $# -eq 0 ] || { echo "usage: crt-for-lambda.sh" >&2; exit 2; }
command -v docker >/dev/null 2>&1 || { echo "crt-for-lambda.sh: no \`docker\` command" >&2; exit 1; }
docker run --rm --volume "$ROOT:$ROOT" --workdir "$ROOT" "$IMAGE" \
  sh "$ROOT/aws-proof/crt-for-lambda.sh" --inside "$(id -u)" "$(id -g)"
