#!/bin/sh
# Part `signing` of the proof on AWS itself, read by aws-proof/run.sh: requests signed by
# the CRT's signer, with the credentials of the CRT's providers, answered by AWS.
#
# What it shows that no emulator did: that AWS takes the signatures at all (an emulator
# was held to the signer of the AWS SDK for Rust, AWS to itself); the web identity provider
# of the default chain, with a token of GitHub; the credentials of a session; a bucket
# addressed by its name in the host, which no emulator can be; a presigned POST that curl
# sends; waiters and paginators against answers of AWS; restJson1 and rpcv2Cbor against
# the services themselves. The part `examples` holds the rest: checksums, streams and
# presigned URLs of Amazon S3, Amazon SQS, DynamoDB and Amazon SNS.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

BUCKET=$NAME-sign
WORK=$OUT/signing
mkdir -p "$WORK"
build_programs signing

# The token of GitHub is good for some minutes: this check comes first.
web_identity() {
  # No credentials in the environment, so that the default chain comes to its provider of
  # a web identity: the token in a file, exchanged with AssumeRoleWithWebIdentity.
  env -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY -u AWS_SESSION_TOKEN -u AWS_PROFILE \
    AWS_EC2_METADATA_DISABLED=true \
    AWS_WEB_IDENTITY_TOKEN_FILE="$PROOF_WEB_IDENTITY_TOKEN_FILE" \
    AWS_ROLE_ARN="$PROOF_ROLE_ARN" \
    AWS_ROLE_SESSION_NAME="$PREFIX-webidentity" \
    PROOF_EXPECT_IN_ARN="assumed-role/$PREFIX/$PREFIX-webidentity" \
    "$BIN/proof-signing" identity
}

# has_form: the form the check of Amazon S3 writes last. Without it that check failed
# before its end, and its log says where.
has_form() {
  if [ ! -s "$WORK/post.curl" ] || [ ! -s "$WORK/post.txt" ]; then
    echo "not run: the check before did not come to write the form, $WORK/post.curl" >&2
    return 1
  fi
}

post_by_curl() {
  has_form
  # The fields the library presigned, then the file, which a POST of S3 wants last. S3
  # answers a form without success_action_status with 204.
  status=$(curl --silent --show-error --max-time 60 --output "$WORK/post.answer" --write-out '%{http_code}' \
    --config "$WORK/post.curl" --form "file=@$WORK/post.txt")
  echo "HTTP $status"
  cat "$WORK/post.answer"
  [ "$status" = 204 ]
}

post_refused() {
  has_form
  # The same form with a file longer than its policy allows: 1024 bytes at most.
  head -c 2048 /dev/zero | tr '\0' 'x' >"$WORK/too-long.txt"
  status=$(curl --silent --show-error --max-time 60 --output "$WORK/post-refused.answer" --write-out '%{http_code}' \
    --config "$WORK/post.curl" --form "file=@$WORK/too-long.txt")
  echo "HTTP $status"
  cat "$WORK/post-refused.answer"
  echo
  [ "$status" = 400 ]
  grep -q EntityTooLarge "$WORK/post-refused.answer"
}

if [ -n "${PROOF_WEB_IDENTITY_TOKEN_FILE:-}" ] && [ -n "${PROOF_ROLE_ARN:-}" ]; then
  check "the web identity provider of the default chain, with a token of GitHub" web_identity
else
  skip "the web identity provider of the default chain, with a token of GitHub" "no PROOF_WEB_IDENTITY_TOKEN_FILE and PROOF_ROLE_ARN: the workflow sets them"
fi
check "STS GetCallerIdentity, with the credentials of the environment" "$BIN/proof-signing" identity
check "the credentials of a session: AssumeRole, then a call signed with them" \
  "$BIN/proof-signing" session "arn:aws:iam::$(account):role/$PREFIX-session"
check "Amazon S3: a bucket addressed both ways, waiters, pages, a presigned POST" "$BIN/proof-signing" s3 "$BUCKET" "$WORK"
check "the presigned POST, sent by curl" post_by_curl
check "the presigned POST with a file its policy does not allow" post_refused
check "Amazon S3: what curl posted is there; the bucket is deleted" "$BIN/proof-signing" s3-finish "$BUCKET"
check "restJson1: AWS Lambda" "$BIN/proof-signing" restjson
check "rpcv2Cbor: Amazon CloudWatch" "$BIN/proof-signing" cbor
