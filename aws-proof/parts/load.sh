#!/bin/sh
# Part `load` of the proof on AWS itself, read by aws-proof/run.sh: many calls at once on
# Amazon DynamoDB, Amazon SQS and Amazon Kinesis, for minutes
# (aws-proof/programs/load.blood, after examples/load.blood).
#
# What it shows that no emulator did: PROOF_LOAD_TASKS tasks (200) that each put an item
# and read it back at the same moment, every 400 ms for PROOF_LOAD_SECONDS seconds (150),
# with the latencies, the calls a second, the retries, the memory of the process thirty
# seconds in and at the end, and its descriptors before and after; BatchWriteItem with what
# comes back unprocessed; a table of 1 WCU that DynamoDB itself throttles, and what each of
# the three retry layers does with that, the retry quota call by call; 5,000 messages
# through a queue with none lost, a
# long poll, the order of a FIFO queue; PutRecords past the limit of a shard and GetRecords
# of both shards; and a scope that is cut off with 150 calls under way.
#
# It makes the tables blood-aws-proof-RUN-load and -load-slow, the queues
# blood-aws-proof-RUN-load, -load-cut and -load.fifo and the stream blood-aws-proof-RUN-load,
# and deletes each itself; aws-proof/teardown.sh deletes what a check that failed left.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

TABLE=$NAME-load
SLOW=$NAME-load-slow
QUEUE=$NAME-load
STREAM=$NAME-load
SECONDS_OF_LOAD=${PROOF_LOAD_SECONDS:-150}
TASKS=${PROOF_LOAD_TASKS:-200}
build_programs load
L=$BIN/proof-load

# A call that waits holds three descriptors beside its connection: 200 calls at once on
# 100 connections are some 700. The limit of the shell is raised where it is lower and may be.
# shellcheck disable=SC3045  # dash and bash both have ulimit -n and -H
many_at_once() {
  if [ "$(ulimit -n)" != unlimited ] && [ "$(ulimit -n)" -lt 4096 ]; then
    ulimit -n 4096 2>/dev/null || ulimit -n "$(ulimit -H -n)" 2>/dev/null || :
  fi
  echo "descriptors this process may open: $(ulimit -n)"
  "$L" "$@"
}

check "an on-demand table, and one of 1 WCU and 1 RCU" "$L" tables "$TABLE" "$SLOW"
check "DynamoDB: $TASKS tasks put and read back at once for $SECONDS_OF_LOAD s; nothing fails, leaks or stays open" many_at_once dynamodb "$TABLE" "$SECONDS_OF_LOAD" "$TASKS"
check "DynamoDB: BatchWriteItem of 500 items, eight batches at once, every item stored" "$L" batch "$TABLE"
check "a scope cut off with 150 calls under way: each ends as Cancelled, and the pools serve the next" many_at_once cancel "$TABLE" "$QUEUE-cut"
# What the program said of the retry quota, kept for the question after its check.
QUOTA_SAID=$STATE/load-quota.txt
quota() {
  quota_status=0
  "$L" quota "$SLOW" >"$QUOTA_SAID" 2>&1 || quota_status=$?
  cat "$QUOTA_SAID"
  return "$quota_status"
}
quota_answer() {
  sed -n '$p' "$QUOTA_SAID"
}

check "DynamoDB throttles a table of 1 WCU: a batch written until every item is stored, and the tries and pauses of a call that is throttled" "$L" throttle "$SLOW"
# DynamoDB throttles when it likes: a table spends what it saved up, and in the fourth run
# eight calls in a row were taken from a table it had refused for half a minute. So that the
# quota holds for every call, whatever was throttled, is the check, and whether it was seen
# to run out is a question.
check "the retry quota of 10 tokens, call by call: no retry it does not allow, and none left out that it allows" quota
question "did DynamoDB throttle often enough for the retry quota to run out?" quota_answer
question "what does the adaptive strategy make of a table that throttles?" "$L" adaptive "$SLOW"
check "SQS: 5,000 messages in batches from 50 tasks, received and deleted by 40, none lost; long polls" "$L" sqs "$QUEUE"
check "SQS FIFO: eight groups at once, each received in its order, a batch sent twice taken once" "$L" fifo "$QUEUE.fifo"
check "Kinesis: PutRecords past the limit of a shard, the records that failed put again, GetRecords of both shards" "$L" kinesis "$STREAM"
check "the tables deleted, and nothing else left" "$L" clean "$TABLE" "$SLOW" "$QUEUE" "$STREAM"
