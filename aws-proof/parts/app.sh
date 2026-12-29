#!/bin/sh
# Part `app` of the proof on AWS itself, read by aws-proof/run.sh: a small application from
# end to end, of which everything is written with this library (aws-proof/app). Nothing of
# it is made or asked with the AWS CLI: the driver proof.app.driver.main makes the bucket,
# the table, the queues, the topic, the rule and the functions through the clients, and
# the functions are Blood programs on the library's runtime that call AWS themselves.
#
#   a new object of the bucket  ->  the function `ingest` (an S3Event): GetObject, PutItem
#     with a condition, UpdateItem on a counter, SendMessage, Publish, PutEvents
#   the work queue  ->  the function `worker` (an SqsEvent, a partial batch response):
#     UpdateItem; behind the queue a dead-letter queue
#   the stream of the table  ->  the function `stream` (a DynamoDbEvent): PutItem
#   the topic and the rule  ->  a second queue the driver reads
#
# What it shows that the other parts do not: a function that calls AWS with the credentials
# of its execution role, which the default chain of aws.crt reads in Lambda (the functions
# of the parts `lambda` and `events` call nothing); such a function packaged with
# `baws lambda package --dynamic`, linked to the CRT and to the glibc of the machine, and
# started by Lambda; the clients creating what the parts so far created with the AWS CLI
# (CreateFunction with the archive in the request, CreateEventSourceMapping,
# PutBucketNotificationConfiguration, CreateTable with a stream, queues with a redrive
# policy and a policy); a partial batch response Lambda and SQS act on; Query and Scan in
# pages, BatchGetItem and TransactWriteItems against DynamoDB itself; FilterLogEvents and
# PutEvents through clients written by hand; a cold start, warm invocations, a time limit.
#
# The functions run on the processor of the machine the part runs on: a program that links
# the CRT is built for the machine it is built on (docs/guide/lambda.md, "Calling AWS from
# the function"). On the x86-64 runner of the workflow that is x86-64; the part run on an
# arm64 runner makes arm64 functions, with no other change.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

WORK=$OUT/app
mkdir -p "$WORK"

case $(uname -m) in
  x86_64) APP_ARCH=x86_64 OTHER_ARCH=arm64 ;;
  aarch64 | arm64) APP_ARCH=arm64 OTHER_ARCH=x86_64 ;;
  *) die "the functions of the part app are built for the processor of this machine, and Lambda has none of $(uname -m)" ;;
esac

# The glibc AWS documents for the runtime provided.al2023, which is Amazon Linux 2023.
# https://docs.aws.amazon.com/lambda/latest/dg/lambda-runtimes.html
# https://docs.aws.amazon.com/linux/al2023/ug/compare-with-al2.html
LAMBDA_GLIBC=2.34

package_app() {
  build_baws
  "$BIN/baws" lambda package proof.app.function.main --project "$ROOT" --arch "$APP_ARCH" --dynamic --out "$WORK/app.zip"
  ls -l "$WORK/app.zip"
}

# A program linked on this machine asks for the versions of the symbols of glibc it was
# linked against, and the loader of Lambda refuses a program that asks for a later glibc
# than it has: the function would then fail to start (Runtime.ExitError, "exit status 1"),
# with nothing of this library at fault. The same goes for a program whose relocations are
# packed (DT_RELR), which the linker of Ubuntu 24.04 does unless it is told not to: such a
# program asks for GLIBC_ABI_DT_RELR, which glibc has from 2.36 on, and the first run of
# this part on AWS had it. `baws lambda package --dynamic` refuses both itself; what the
# program asks for is read here once more, with objdump and not with baws's own reader,
# before anything is made on AWS.
glibc_fits() {
  unzip -o -q "$WORK/app.zip" bootstrap -d "$WORK"
  objdump -p "$WORK/bootstrap" >"$WORK/bootstrap.headers"
  objdump -T "$WORK/bootstrap" | grep -o 'GLIBC_[0-9][0-9.]*' | sort -u -V >"$WORK/glibc.txt"
  [ -s "$WORK/glibc.txt" ] || {
    echo "the function names no symbol of glibc: it was to be linked to the C library of this machine" >&2
    return 1
  }
  asks=$(tail -n 1 "$WORK/glibc.txt" | sed 's/^GLIBC_//')
  echo "the function asks for glibc $asks at most, and provided.al2023 has $LAMBDA_GLIBC"
  fits=0
  latest=$(printf '%s\n%s\n' "$asks" "$LAMBDA_GLIBC" | sort -V | tail -n 1)
  [ "$latest" = "$LAMBDA_GLIBC" ] || {
    echo "the function asks for glibc $asks, later than Lambda's $LAMBDA_GLIBC: it was linked against a CRT or a C library that needs it (docs/guide/lambda.md, \"Calling AWS from the function\"). What asks for it:" >&2
    objdump -T "$WORK/bootstrap" | grep -F "GLIBC_$asks" | sed 's/^/  /' >&2
    fits=1
  }
  # The entry of the dynamic section, and the version the linker makes the program ask for.
  if grep -E -q '^ *RELR |GLIBC_ABI_DT_RELR' "$WORK/bootstrap.headers"; then
    echo "the relocations of the function are packed (DT_RELR): it asks for GLIBC_ABI_DT_RELR, which glibc has from 2.36 on, and Lambda's is $LAMBDA_GLIBC" >&2
    grep -E '^ *RELR |GLIBC_ABI_DT_RELR' "$WORK/bootstrap.headers" | sed 's/^/  /' >&2
    fits=1
  else
    echo "its relocations are not packed: no DT_RELR, and no need of GLIBC_ABI_DT_RELR"
  fi
  return "$fits"
}

for tool in unzip objdump; do
  command -v "$tool" >/dev/null 2>&1 || die "no \`$tool\` command"
done

check "package the functions, linked to the CRT, for $APP_ARCH" package_app
check "the functions ask for no later glibc than Lambda has, and for no packed relocations" glibc_fits
# A function that does not fit the C library of Lambda ends every invocation before its
# first line, and each check below would then wait out its minutes for a record no function
# writes: the first run of this part on AWS did, for a quarter of an hour. Nothing is made
# on AWS for such functions.
if [ "$FAILED" -ne 0 ]; then
  refuse "the application on AWS" "the functions were not packaged, or do not fit the C library of Lambda (the checks above): nothing was made on AWS"
else
  build_app

  check "the library makes the table with its stream, the queues, the topic, the rule and the bucket" "$BIN/proof-app" resources "$NAME"
  check "the library makes the four functions and what hands them their events" "$BIN/proof-app" functions "$NAME" "$WORK/app.zip" "$APP_ARCH"
  skip "the same functions on $OTHER_ARCH" "a function that links the CRT is built on the processor it runs on, and this machine is $APP_ARCH"

  check "ten objects are put, five of them at once" "$BIN/proof-app" upload "$NAME"
  check "the function behind the bucket read and recorded each object once: Query and Scan in pages, GetItem, BatchGetItem" "$BIN/proof-app" ingested "$NAME"
  check "the function behind the queue was handed a message for each object" "$BIN/proof-app" worked "$NAME"
  check "the topic and the rule told a second queue of each object" "$BIN/proof-app" fanout "$NAME"
  check "the function behind the stream of the table saw each new item" "$BIN/proof-app" stream "$NAME"
  check "TransactWriteItems: one that holds, and one that is cancelled with its reasons" "$BIN/proof-app" transact "$NAME"
  check "a partial batch response: the message that fails reaches the dead-letter queue, the others of its batch are deleted" "$BIN/proof-app" batch "$NAME"
  check "an invocation that fails is made again by the event source mapping" "$BIN/proof-app" retry "$NAME"

  check "a function is its execution role to AWS STS: a cold start, then warm invocations" "$BIN/proof-app" probe "$NAME"
  # Not a check: nothing here is held to the name Lambda gives the session of the role.
  question "what Lambda names the session of the execution role" "$BIN/proof-app" session "$NAME"
  check "a function that runs past its time limit, and answers the next invocation" "$BIN/proof-app" timeout "$NAME"

  # Last: every invocation above has ended, and CloudWatch Logs has had its seconds.
  check "the logs of the functions hold each request the table names: FilterLogEvents" "$BIN/proof-app" logs "$NAME"
fi
