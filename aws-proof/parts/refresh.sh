#!/bin/sh
# Part `refresh` of the proof on AWS itself, read by aws-proof/run.sh: what of credentials
# takes a quarter of an hour to see, since AWS hands out none that last less than 900
# seconds.
#
# The default chain is the role of a profile (`role_arn`, `source_profile`), whose
# credentials the CRT asks STS for with those 900 seconds. One process then asks the
# library for its credentials and STS who it is, every 20 seconds:
#
#   - the chain has to hand out new credentials before the first end (the CRT's cache
#     asks again five minutes before the end, so after ten), and every call in between
#     has to be answered;
#   - credentials of a session of 900 seconds that is held aside, and renewed by nothing,
#     are refused once they ended, as `ExpiredToken` with the status 403.
#
# It makes nothing in the account: the roles it assumes are those of aws-proof/role.yaml,
# and the files it writes are those of the part `credentials`, whose script it reads. It
# costs nothing, and takes sixteen minutes. It is in neither `quick` nor `all`.
# shellcheck shell=sh disable=SC2034,SC2154  # CREDS_ONLY is read by the file read below; the variables of aws-proof/lib.sh

CREDS_ONLY=refresh
# shellcheck source-path=SCRIPTDIR source=credentials.sh
. "$ROOT/aws-proof/parts/credentials.sh"
