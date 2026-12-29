#!/bin/sh
# Part `transfer` of the proof on AWS itself, read by aws-proof/run.sh: large and streamed
# data on Amazon S3, through the transfer manager aws.s3transfer and the streams of the S3
# client (aws-proof/programs/transfer.blood).
#
# What it shows that no emulator did: a file of PROOF_TRANSFER_MIB megabytes (300) up in
# parts and back in ranges, held against the SHA-256 `sha256sum` computed; every checksum a
# multipart upload can state, as S3 keeps it; a body written as it comes with a checksum
# behind it, and read as it arrives, in a process that never holds it; uploads that fail,
# are cut off or change on the way, which have to leave nothing behind; copies, odd keys,
# tags, encryption, versions, batch deletes; presigned URLs that curl sends megabytes
# through; a directory bucket, an access point, a bucket in another region, the dual-stack
# and FIPS endpoints; and a download through a proxy that cuts its connections.
#
# It makes the buckets blood-aws-proof-RUN-xfer, -xver and -xreg (the last in a second
# region), the directory bucket blood-aws-proof-RUN-xd--ZONE--x-s3 and the access point
# blood-aws-proof-RUN-ap, and deletes each itself; aws-proof/teardown.sh deletes what a
# check that failed left.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

BUCKET=$NAME-xfer
VERSIONED=$NAME-xver
ELSEWHERE=$NAME-xreg
ACCESS_POINT=$NAME-ap
WORK=$OUT/transfer
MIB=${PROOF_TRANSFER_MIB:-300}
# The most memory the process that writes and reads the file piece by piece may ever hold,
# in MiB: a third of the file, and 100 for the file of 300 MiB.
MOST_MIB=$((MIB / 3))
mkdir -p "$WORK/presigned"
build_programs transfer
T=$BIN/proof-transfer

# The second region, for the bucket that is reached through a redirect, and the zone of the
# directory bucket: the first zone Amazon S3 lists for S3 Express One Zone in the region
# (https://docs.aws.amazon.com/AmazonS3/latest/userguide/s3-express-Endpoints.html).
case $AWS_REGION in
  us-east-1) SECOND=us-west-2 ZONE=use1-az4 FIPS=yes ;;
  us-west-2) SECOND=us-east-1 ZONE=usw2-az1 FIPS=yes ;;
  eu-west-1) SECOND=us-east-1 ZONE=euw1-az1 FIPS=no ;;
  ap-southeast-2) SECOND=us-east-1 ZONE=apse2-az1 FIPS=no ;;
  *) SECOND=us-east-1 ZONE='' FIPS=no ;;
esac
DIRECTORY=$NAME-xd--$ZONE--x-s3

# The file: random bytes, a few more than a whole number of parts, and its SHA-256 as
# another program says it.
say "a file of $MIB MiB of random bytes"
head -c "$((MIB * 1048576 + 4321))" /dev/urandom >"$WORK/big"
SHA=$(sha256sum "$WORK/big" | cut -d ' ' -f 1)
[ "${#SHA}" -eq 64 ] || die "sha256sum did not say the SHA-256 of $WORK/big"

# has_big: the object the check `multipart` uploads. Without it that check failed, and its
# log says where.
has_big() {
  if [ ! -e "$STATE/transfer-big" ]; then
    echo "not run: the object of $MIB MiB was not uploaded, see the check before" >&2
    return 1
  fi
}

in_parts() {
  rm -f "$STATE/transfer-big" "$WORK/big.back"
  "$T" multipart "$BUCKET" "$WORK/big" "$WORK"
  : >"$STATE/transfer-big"
  # What came back in ranges, held against what went up, by a program that is not the library.
  cmp "$WORK/big" "$WORK/big.back"
  back=$(sha256sum "$WORK/big.back" | cut -d ' ' -f 1)
  echo "sha256sum of what was downloaded: $back, and of the file: $SHA"
  [ "$back" = "$SHA" ]
  rm -f "$WORK/big.back"
}

# by_curl NAME EXPECTED [CURL OPTION...]: the presigned request of presigned/NAME.curl.
by_curl() {
  curl_name=$1
  curl_expected=$2
  shift 2
  got=$(curl --silent --show-error --max-time 300 --config "$WORK/presigned/$curl_name.curl" \
    --output "$WORK/presigned/$curl_name.out" --write-out '%{http_code}' "$@")
  echo "curl with the presigned URL of $curl_name.curl: HTTP $got"
  [ "$got" = "$curl_expected" ]
}

presigned_by_curl() {
  head -c 8388608 /dev/urandom >"$WORK/presigned/sent"
  "$T" presign "$BUCKET" "$WORK/presigned"
  by_curl put 200 --upload-file "$WORK/presigned/sent"
  by_curl get 200
  cmp "$WORK/presigned/sent" "$WORK/presigned/get.out"
  echo "8 MiB put by curl and got by curl are the same bytes"
  rm -f "$WORK/presigned/sent" "$WORK/presigned/get.out" "$WORK/presigned/put.curl" "$WORK/presigned/get.curl"
}

# through_cuts HOW CUTS: the program with a proxy between it and S3 that cuts the first
# CUTS connections through which more than 3 MiB came back. The proxy is this check's own,
# and is stopped whatever the check comes to.
through_cuts() {
  has_big
  rm -f "$WORK/proxy.port" "$WORK/proxy.log"
  python3 "$ROOT/aws-proof/cut_proxy.py" "$WORK/proxy.port" "$WORK/proxy.log" "$2" 3145728 &
  proxy=$!
  # shellcheck disable=SC2064  # the process of now is the one to stop
  trap "kill $proxy 2>/dev/null || :" EXIT
  retry 20 1 test -s "$WORK/proxy.port"
  # The proxy of this check alone, whatever the machine has set: the CRT reads the names in
  # small letters first.
  status=0
  env -u HTTPS_PROXY -u NO_PROXY -u no_proxy https_proxy="http://127.0.0.1:$(cat "$WORK/proxy.port")" \
    "$T" cut "$BUCKET" "$1" "$SHA" || status=$?
  echo "what the proxy did:"
  sed 's/^/  /' "$WORK/proxy.log"
  cuts=$(grep -c '^cut ' "$WORK/proxy.log" || :)
  echo "the proxy cut $cuts connections in the middle of an answer"
  [ "$status" -eq 0 ]
  [ "$cuts" -eq "$2" ]
}

check "a new bucket" "$T" create "$BUCKET"
# S3 may take up to fifteen minutes to keep versions everywhere after it was first told to
# (https://docs.aws.amazon.com/AmazonS3/latest/userguide/manage-versioning-examples.html):
# the bucket is told now, and its versions are the last thing the part looks at.
check "a second bucket, told to keep versions" "$T" versioned "$VERSIONED"
check "$MIB MiB up in parts and back in ranges, the same file; a range by itself" in_parts
check "a multipart upload with each checksum: CRC32, CRC32C, CRC64NVME of the whole, CRC32, CRC32C, SHA-1, SHA-256 of the parts" "$T" checksums "$BUCKET"
question "does S3 take a multipart upload whose parts carry a SHA-512?" "$T" sha512 "$BUCKET"
question "what does S3 make of ObjectChecksum.None under the default settings?" "$T" unstated "$BUCKET"
check "$MIB MiB written as they come and read as they arrive, in less than $MOST_MIB MiB of memory" "$T" streams "$BUCKET" "$WORK/big" "$SHA" "$MOST_MIB"
check "a body of unknown length through the transfer manager" "$T" unknown "$BUCKET" "$WORK/big"
question "what does S3 answer a streamed PutObject without a length?" "$T" no-length "$BUCKET"
check "an upload whose source breaks, and one that is cut off, leave no part" "$T" abort "$BUCKET"
check "bytes that change on the way are refused: a stated checksum, a part, a streamed body" "$T" corrupt "$BUCKET"
check "CopyObject and UploadPartCopy" "$T" copy "$BUCKET"
check "a key of odd characters, and tags that are not ASCII" "$T" keys "$BUCKET"
question "what does S3 make of metadata that is not ASCII?" "$T" metadata "$BUCKET"
check "SSE-S3, and SSE-KMS with the key aws/s3, whole and in parts" "$T" sse "$BUCKET"
check "presigned PUT and GET of 8 MiB, sent by curl" presigned_by_curl
if [ -n "$ZONE" ]; then
  check "a directory bucket of S3 Express One Zone, with the session of aws.Call.S3Express" "$T" express "$DIRECTORY" "$ZONE"
else
  skip "a directory bucket of S3 Express One Zone, with the session of aws.Call.S3Express" "no zone of S3 Express One Zone is written down for $AWS_REGION"
fi
check "an access point of the bucket, named by its ARN" "$T" accesspoint "$BUCKET" "$ACCESS_POINT"
check "a bucket in $SECOND, reached from $AWS_REGION with aws.Call.S3Redirect" "$T" regions "$ELSEWHERE" "$SECOND"
check "the dual-stack endpoint: ListBuckets and HeadBucket" "$T" endpoints "$BUCKET" dualstack
if [ "$FIPS" = yes ]; then
  # By the name of the bucket: s3-fips.REGION.amazonaws.com itself is a name without an
  # address, so ListBuckets has nowhere to go there, and the check says what became of it.
  check "the FIPS endpoint: HeadBucket, PutObject and GetObject by the name of the bucket, and what becomes of ListBuckets" "$T" endpoints "$BUCKET" fips
  check "the FIPS endpoint over dual stack: HeadBucket, PutObject and GetObject by the name of the bucket, and what becomes of ListBuckets" "$T" endpoints "$BUCKET" both
else
  skip "the FIPS endpoint: HeadBucket, PutObject and GetObject by the name of the bucket, and what becomes of ListBuckets" "Amazon S3 has no FIPS endpoint in $AWS_REGION"
  skip "the FIPS endpoint over dual stack: HeadBucket, PutObject and GetObject by the name of the bucket, and what becomes of ListBuckets" "Amazon S3 has no FIPS endpoint in $AWS_REGION"
fi
check "a download in ranges through connections that are cut: each range is asked for again" through_cuts ranges 2
check "a body read as it arrives through a connection that is cut: the read fails, and says so" through_cuts stream 1
check "every object deleted with DeleteObjects, no upload left under way, the bucket deleted" "$T" clean "$BUCKET"
check "the bucket that keeps versions: listed in pages, read by version, emptied with DeleteObjects, deleted" "$T" versions "$VERSIONED"
rm -f "$WORK/big"
