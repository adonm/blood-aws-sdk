#!/bin/sh
# Part `mrap` of the proof on AWS itself, read by aws-proof/run.sh: Signature Version 4A,
# which the CRT signs and which AWS takes for a Multi-Region Access Point of Amazon S3 and
# for little else.
#
# The run makes a bucket and an access point before it, puts an object through the access
# point, reads it back through it and straight from the bucket, and deletes it. Requests
# that make and delete an access point go to us-west-2, whatever the region of the bucket,
# and are carried out later: S3 says a new access point can take up to 24 hours and
# usually takes minutes, and this part waits for half an hour. Off unless it is asked for.
# https://docs.aws.amazon.com/AmazonS3/latest/userguide/CreatingMultiRegionAccessPoints.html
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

# Not a name that ends in -mrap: Amazon S3 keeps that ending to itself, and refused the
# bucket of the run of 2026-12-29 for it ("ends with a reserved suffix").
BUCKET=$NAME-bucket
MRAP=$NAME
build_programs signing

access_point() {
  if [ "$AWS_REGION" = us-east-1 ]; then
    aws s3api create-bucket --bucket "$BUCKET" >/dev/null
  else
    aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
  fi
  aws s3api wait bucket-exists --bucket "$BUCKET"
  request=$(aws s3control create-multi-region-access-point --region us-west-2 --account-id "$(account)" \
    --details "Name=$MRAP,Regions=[{Bucket=$BUCKET}]" --query RequestTokenARN --output text)
  until_says 1800 20 SUCCEEDED aws s3control describe-multi-region-access-point-operation --region us-west-2 \
    --account-id "$(account)" --request-token-arn "$request" --query AsyncOperation.RequestStatus --output text
  until_says 600 20 READY aws s3control get-multi-region-access-point --region us-west-2 --account-id "$(account)" \
    --name "$MRAP" --query AccessPoint.Status --output text
  alias=$(aws s3control get-multi-region-access-point --region us-west-2 --account-id "$(account)" --name "$MRAP" --query AccessPoint.Alias --output text)
  echo "arn:aws:s3::$(account):accesspoint/$alias" >"$STATE/mrap-arn"
  echo "the access point is ready"
}

through() {
  # An access point that is ready answers by its name some moments later.
  retry 6 30 "$BIN/proof-signing" mrap "$(cat "$STATE/mrap-arn")" "$BUCKET"
}

check "a bucket and a Multi-Region Access Point before it" access_point
if [ -s "$STATE/mrap-arn" ]; then
  check "an object through the access point, signed with Signature Version 4A" through
else
  skip "an object through the access point, signed with Signature Version 4A" "there is no access point"
fi
