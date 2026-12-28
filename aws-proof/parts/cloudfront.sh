#!/bin/sh
# Part `cloudfront` of the proof on AWS itself, read by aws-proof/run.sh: signed URLs and
# signed cookies of aws.cloudfront_signer, held against a distribution of Amazon CloudFront
# that trusts the keys of this run.
#
# The run makes an RSA key of 2048 bits and an ECDSA key on P-256, gives CloudFront the two
# public keys in a key group, and puts a distribution before a bucket of its own that only
# that distribution reads. Then curl asks for a file of the bucket with each kind of
# signature: a canned and a custom policy, in the URL and in cookies, hashed with SHA-1 and
# with SHA-256, signed with each key. CloudFront has to answer those with the file, and with
# 403 what is past its time, signed for another file or for another site, or not signed.
#
# The private keys stay in $OUT/cloudfront/keys on the machine of the run, which is thrown
# away with it: run.sh uploads nothing of that directory, and teardown.sh deletes the
# public keys from CloudFront.
#
# It is slow: CloudFront takes minutes to deploy a distribution, and as long again to
# disable one before it can be deleted, which aws-proof/teardown.sh waits for.
# https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-trusted-signers.html
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

BUCKET=$NAME-cf
WORK=$OUT/cloudfront
KEYS=$WORK/keys
mkdir -p "$KEYS" "$WORK/curl"
build_programs cloudfront

# CachingDisabled, a cache policy CloudFront manages: every request reaches the origin.
# https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/using-managed-cache-policies.html
CACHE_POLICY=4135ea2d-6df8-44a3-9df3-4b5a84be39ad

keys() {
  openssl genrsa -out "$KEYS/rsa.pem" 2048
  openssl rsa -in "$KEYS/rsa.pem" -pubout -out "$KEYS/rsa.pub"
  openssl ecparam -name prime256v1 -genkey -noout -out "$KEYS/ecdsa.pem"
  openssl ec -in "$KEYS/ecdsa.pem" -pubout -out "$KEYS/ecdsa.pub"
  for key in rsa ecdsa; do
    jq -n --arg name "$NAME-$key" --rawfile pem "$KEYS/$key.pub" \
      '{CallerReference: $name, Name: $name, EncodedKey: $pem, Comment: "a key of the blood-aws proof"}' >"$WORK/$key-key.json"
    aws cloudfront create-public-key --public-key-config "file://$WORK/$key-key.json" --query PublicKey.Id --output text >"$STATE/cloudfront-$key-id"
    echo "the public key $key is $(cat "$STATE/cloudfront-$key-id")"
  done
  jq -n --arg name "$NAME" --arg rsa "$(cat "$STATE/cloudfront-rsa-id")" --arg ecdsa "$(cat "$STATE/cloudfront-ecdsa-id")" \
    '{Name: $name, Items: [$rsa, $ecdsa], Comment: "the keys of the blood-aws proof"}' >"$WORK/key-group.json"
  aws cloudfront create-key-group --key-group-config "file://$WORK/key-group.json" --query KeyGroup.Id --output text >"$STATE/cloudfront-key-group"
}

origin() {
  if [ "$AWS_REGION" = us-east-1 ]; then
    aws s3api create-bucket --bucket "$BUCKET" >/dev/null
  else
    aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
  fi
  aws s3api wait bucket-exists --bucket "$BUCKET"
  printf 'Hello from Blood, through Amazon CloudFront.\n' >"$WORK/hello.txt"
  printf 'Another file, which no signature of this run is for.\n' >"$WORK/other.txt"
  aws s3api put-object --bucket "$BUCKET" --key private/hello.txt --body "$WORK/hello.txt" --content-type text/plain --query ETag --output text
  aws s3api put-object --bucket "$BUCKET" --key private/other.txt --body "$WORK/other.txt" --content-type text/plain --query ETag --output text
}

distribution() {
  jq -n --arg name "$NAME" '{Name: $name, Description: "the blood-aws proof", SigningProtocol: "sigv4", SigningBehavior: "always", OriginAccessControlOriginType: "s3"}' >"$WORK/oac.json"
  oac=$(aws cloudfront create-origin-access-control --origin-access-control-config "file://$WORK/oac.json" --query OriginAccessControl.Id --output text)
  jq -n --arg name "$NAME" --arg origin "$BUCKET.s3.$AWS_REGION.amazonaws.com" --arg oac "$oac" \
    --arg group "$(cat "$STATE/cloudfront-key-group")" --arg policy "$CACHE_POLICY" --arg tag "$PREFIX" '{
      DistributionConfig: {
        CallerReference: $name,
        Comment: $name,
        Enabled: true,
        PriceClass: "PriceClass_100",
        Origins: {Quantity: 1, Items: [{Id: "bucket", DomainName: $origin, OriginAccessControlId: $oac, S3OriginConfig: {OriginAccessIdentity: ""}}]},
        DefaultCacheBehavior: {
          TargetOriginId: "bucket",
          ViewerProtocolPolicy: "https-only",
          CachePolicyId: $policy,
          TrustedKeyGroups: {Enabled: true, Quantity: 1, Items: [$group]}
        }
      },
      Tags: {Items: [{Key: $tag, Value: "true"}]}
    }' >"$WORK/distribution.json"
  # With its tag, in the one call: the role may make a distribution only with the tag
  # blood-aws-proof=true, and read, change and delete only one that has it
  # (aws-proof/role.yaml). teardown.sh still finds it by its comment.
  # https://docs.aws.amazon.com/cloudfront/latest/APIReference/API_CreateDistributionWithTags.html
  aws cloudfront create-distribution-with-tags --distribution-config-with-tags "file://$WORK/distribution.json" >"$WORK/created.json"
  id=$(jq -r .Distribution.Id "$WORK/created.json")
  jq -r .Distribution.DomainName "$WORK/created.json" >"$STATE/cloudfront-domain"
  echo "$id" >"$STATE/cloudfront-distribution"
  # Only this distribution reads the bucket.
  jq -n --arg bucket "$BUCKET" --arg arn "$(jq -r .Distribution.ARN "$WORK/created.json")" '{
      Version: "2012-10-17",
      Statement: [{
        Effect: "Allow",
        Principal: {Service: "cloudfront.amazonaws.com"},
        Action: "s3:GetObject",
        Resource: ("arn:aws:s3:::" + $bucket + "/*"),
        Condition: {StringEquals: {"AWS:SourceArn": $arn}}
      }]
    }' >"$WORK/bucket-policy.json"
  aws s3api put-bucket-policy --bucket "$BUCKET" --policy "file://$WORK/bucket-policy.json"
  echo "the distribution $id is made; waiting until CloudFront has deployed it"
  # The waiter of the AWS CLI asks every minute, 35 times.
  aws cloudfront wait distribution-deployed --id "$id"
}

# asked FILE: asks CloudFront with the options of one file. The status is in $status.
asked() {
  status=$(curl --silent --show-error --max-time 60 --config "$1" --output "$WORK/answer" --write-out '%{http_code}') || status=none
}

signed() {
  domain=$(cat "$STATE/cloudfront-domain")
  for key in rsa ecdsa; do
    "$BIN/proof-cloudfront" "$domain" "$(cat "$STATE/cloudfront-$key-id")" "$KEYS/$key.pem" "$key" "$WORK/curl"
  done
  # A new distribution answers by its name some moments after it says it is deployed.
  retry 12 10 curl --silent --max-time 30 --output /dev/null "https://$domain/"
  wrong=0
  for file in "$WORK"/curl/ok-*.curl; do
    asked "$file"
    if [ "$status" = 200 ] && cmp -s "$WORK/answer" "$WORK/hello.txt"; then
      echo "200 and the file: $(basename "$file" .curl)"
    else
      echo "HTTP $status, and 200 with the file was expected: $(basename "$file" .curl)" >&2
      head -c 600 "$WORK/answer" >&2 || :
      wrong=1
    fi
  done
  for file in "$WORK"/curl/refused-*.curl; do
    asked "$file"
    if [ "$status" = 403 ]; then
      echo "403: $(basename "$file" .curl) ($(sed -n 's:.*<Code>\(.*\)</Code>.*:\1:p' "$WORK/answer" | head -n 1))"
    else
      echo "HTTP $status, and 403 was expected: $(basename "$file" .curl)" >&2
      wrong=1
    fi
  done
  # No signature at all.
  status=$(curl --silent --show-error --max-time 60 --output "$WORK/answer" --write-out '%{http_code}' "https://$domain/private/hello.txt")
  echo "HTTP $status without a signature"
  [ "$status" = 403 ]
  # What curl was told holds signatures that are good for a quarter of an hour.
  rm -rf "$WORK/curl"
  [ "$wrong" -eq 0 ]
}

check "two key pairs, their public keys and a key group in CloudFront" keys
check "a bucket with two files" origin
check "a distribution that trusts the key group, deployed" distribution
check "signed URLs and cookies: 200 for 16 that are good, 403 for 18 that are not, and for none" signed
