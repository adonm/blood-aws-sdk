#!/bin/sh
# Part `services` of the proof on AWS itself, read by aws-proof/run.sh: one call to every
# service that has a call which asks for nothing, and the addresses a call goes to.
#
# The calls are those of aws-proof/services/table.tsv, which aws-proof/services/pick.py writes
# from AWS's models by rule: 378 services of the 458, in seven protocols. Each is made with
# its generated client, in $AWS_REGION, and its answer is put in a class
# (aws-proof/generated/answer.blood). The role of the proof may make a dozen of them, and
# no more on purpose: a refusal is an answer of the service, which took the signature,
# and whose error the client read in the protocol of the service. The part fails for a
# call that was not: a signature AWS did not accept, an operation the service does not
# know, an answer the client could not read, a call the library could not make.
#
# It makes nothing on AWS, and has nothing to tear down.
#
# The table of the run is $OUT/logs/services-table.tsv, kept with the logs.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

# shellcheck source-path=SCRIPTDIR/.. source=generated.sh
. "$ROOT/aws-proof/generated.sh"

WORK=$OUT/services
mkdir -p "$WORK"
build_regions
build_services

TABLE=$OUT/logs/services-table.tsv
KNOWN=$ROOT/aws-proof/services/known.tsv
# The calls the role of the proof may make: at least one of every protocol.
SERVED=${PROOF_SERVICES_SERVED:-sts sns s3 sqs dynamodb cloudwatch eventbridge kms scheduler lambda ec2 eventbridgev2}
# A region an account has to ask for.
OPT_IN=${PROOF_OPT_IN_REGION:-af-south-1}

regions() {
  "$BIN/proof-regions" "$@"
}

# shard K: the calls of one program, their lines kept. The program ends with 1 when a call
# is in a class that fails: that is judged below, over the whole table, and not here.
shard() {
  shard_status=0
  "$BIN/proof-services-$1" >"$WORK/shard-$1.out" 2>"$WORK/shard-$1.err" || shard_status=$?
  grep -c '^row	' "$WORK/shard-$1.out" | sed 's/$/ calls/'
  sed -n '$p' "$WORK/shard-$1.err"
  if [ "$shard_status" -gt 1 ]; then
    cat "$WORK/shard-$1.err"
    return 1
  fi
}

# The table of the run: a line for each call, in the order of the services.
table() {
  {
    printf 'class\tservice\tprotocol\toperation\tstatus\tcode\trequest id\taddress\tmessage\n'
    cat "$WORK"/shard-*.out | sed -n 's/^row	//p' | sort -t '	' -k 2,2
  } >"$TABLE"
  table_calls=$(($(wc -l <"$TABLE") - 1))
  table_expected=$(grep -c '^call	' "$SERVICES_TABLE")
  echo "$table_calls calls of $table_expected"
  [ "$table_calls" -eq "$table_expected" ]
}

by_class() {
  echo "calls by protocol and class:"
  sed 1d "$TABLE" | awk -F '\t' '{ print $3 "\t" $1 }' | sort | uniq -c
  echo "codes, most frequent first:"
  sed 1d "$TABLE" | awk -F '\t' '{ print $1 "\t" $5 "\t" $6 }' | sort | uniq -c | sort -rn | sed -n '1,40p'
  # The answer, in one line: "ok 12, denied 301, ...".
  sed 1d "$TABLE" | cut -f 1 | sort | uniq -c | sort -rn | awk '{ printf "%s%s %d", (NR > 1 ? ", " : ""), $2, $1 } END { print "" }'
}

# Whether the line of known.tsv for SERVICE names CLASS.
is_known() {
  awk -F '\t' -v service="$1" -v class="$2" '$1 == service && $2 == class { found = 1 } END { exit found ? 0 : 1 }' "$KNOWN"
}

judged() {
  judged_bad=0
  sed 1d "$TABLE" >"$WORK/rows.tsv"
  while IFS='	' read -r class service protocol operation status code request address message; do
    case $class in
      signature | no-operation | unreadable | client)
        if is_known "$service" "$class"; then
          echo "known: $service $operation ($protocol): $class, HTTP $status $code"
        else
          echo "FAILS: $service $operation ($protocol) at $address: $class, HTTP $status $code [$request]: $message"
          # What the answer held, as the program said it: the header that names an error,
          # and the beginning of the body.
          cat "$WORK"/shard-*.out | awk -F '\t' -v service="$service" '$1 == "held" && $2 == service { print "   the answer: " $3 }'
          judged_bad=1
        fi
        ;;
    esac
  done <"$WORK/rows.tsv"
  # A line of known.tsv whose call no longer ends there has outlived its reason.
  grep -v '^#' "$KNOWN" | grep . >"$WORK/known.tsv" || :
  while IFS='	' read -r service class reason; do
    now=$(awk -F '\t' -v service="$service" '$2 == service { print $1 }' "$WORK/rows.tsv")
    if [ "$now" != "$class" ]; then
      echo "FAILS: known.tsv says $service ends as $class ($reason), and it ended as ${now:-nothing}"
      judged_bad=1
    fi
  done <"$WORK/known.tsv"
  return "$judged_bad"
}

# The calls the role may make were served, and their answers read: a success of every
# protocol, where the others show an error of it.
served() {
  served_bad=0
  for served_service in $SERVED; do
    served_row=$(awk -F '\t' -v service="$served_service" '$2 == service' "$TABLE")
    served_class=$(printf '%s\n' "$served_row" | cut -f 1)
    if [ "$served_class" = ok ]; then
      printf '%s\n' "$served_row" | awk -F '\t' '{ print "served: " $2 " " $4 " (" $3 ") at " $8 }'
    else
      echo "NOT SERVED: $served_service: ${served_row:-no line}"
      served_bad=1
    fi
  done
  return "$served_bad"
}

# A question, for what is not known of every service: whether its refusals name their
# request. The answer says, for each protocol, how many do, and the log which do not.
named() {
  sed 1d "$TABLE" | awk -F '\t' '($1 == "denied" || $1 == "refused") && $7 == "-" { print "no request id: " $2 " " $4 " (" $3 "): HTTP " $5 " " $6 }'
  sed 1d "$TABLE" | awk -F '\t' '
    $1 == "denied" || $1 == "refused" { n[$3]++; if ($7 != "-") with[$3]++ }
    END {
      line = ""
      for (p in n) line = line (line == "" ? "" : ", ") p " " with[p] + 0 " of " n[p]
      print (line == "" ? "no call was refused" : line)
    }'
}

services_k=1
while [ "$services_k" -le "$SERVICES_SHARDS" ]; do
  check "the calls of shard $services_k of $SERVICES_SHARDS were made" shard "$services_k"
  services_k=$((services_k + 1))
done
check "a line for every call of the table" table
question "How do the services answer, by class?" by_class
check "no call ended as a signature AWS refused, an operation it does not know, an answer that was not read, or a call the library could not make" judged
check "the calls the role may make were served: a success read in every protocol" served
question "How many refusals name their request, by protocol?" named

check "STS GetCallerIdentity in each of the 17 regions an account has by default" regions default
question "What does STS of $OPT_IN, a region an account has to ask for, answer?" regions opt-in "$OPT_IN"
check "the FIPS, dual-stack and FIPS dual-stack endpoints of STS, S3 and DynamoDB" regions variants
check "IAM, Route 53, CloudFront and Organizations from a client set up for eu-west-1" regions global
