# Part `load`: what has to go into the shared files

New files of this part, already committed: `aws-proof/parts/load.sh`,
`aws-proof/programs/load.blood`. Nothing below is in a shared file yet.

Nothing of this part has run on AWS. What was checked on this machine is at the end.

## 1. IAM: statements for `aws-proof/role.yaml`

**a. One action more for the statement `Tables`** of `ProofSigningPolicy` (same resources):

```yaml
              # Part load: BatchWriteItem, with what comes back unprocessed.
              - dynamodb:BatchWriteItem
```

`CreateTable` with `ProvisionedThroughput`, `PutItem`, `GetItem`, `Scan`, `DescribeTable`
and `DeleteTable` are allowed already.

**b. Four actions more for the statement `Streams`** (the policy of the part `events`; same
resource, `stream/blood-aws-proof-*`):

```yaml
              # Part load: PutRecords with partial failures, and both shards read back.
              - kinesis:PutRecords
              - kinesis:ListShards
              - kinesis:GetShardIterator
              - kinesis:GetRecords
```

The role of a run carries every policy of the stack (`ManagedPolicyArns`), so the part
has them whichever policy the statement stands in. `CreateStream`, `DeleteStream` and
`DescribeStreamSummary` are allowed already.

**c. SQS: nothing.** `SendMessageBatch` and `DeleteMessageBatch` are authorized as
`sqs:SendMessage` and `sqs:DeleteMessage` (SQS has no IAM action for a batch), and a FIFO
queue named `blood-aws-proof-RUN-load.fifo` is under the ARN pattern the statement
`Queues` has.

No wildcard, no `iam:PassRole`, nothing outside `blood-aws-proof-*`.

## 2. Lines for the shared scripts

**`aws-proof/programs/package.blood`**, two dependencies more (the Kinesis client is
written by hand inside `load.blood`, as `examples/handwritten.blood` shows, so there is no
client to generate):

```
        Dep { name: "aws.dynamodb", caps: [.Clock, .Env, .Random] }
        Dep { name: "aws.sqs", caps: [.Clock, .Env, .Random] }
```

**`aws-proof/run.sh`**: add `load` to the comment at the top, to the usage line and to the
`case` that accepts a part; add `load` to `build_programs ...` under `--build`.

**`aws-proof/teardown.sh`**: nothing. Its kinds `tables`, `queues` and `streams` find by
prefix what the part makes (`blood-aws-proof-RUN-load`, `-load-slow`, `-load-cut`,
`-load.fifo`), and the part deletes each itself when its checks pass.

**`.github/workflows/aws-proof.yml`**:

- in the `case` of the job `plan`: `load) code=lo minutes=25 ;;`
- the description of the input `parts`: name `load`. Not in `quick`: it is minutes of load
  on purpose, and the page says "nothing runs for long" of the others.
- tools: none beyond the runner's. The check raises its own limit of descriptors to 4096
  where the shell allows (`ulimit -n`; GitHub's runners allow it): 200 calls at once on
  100 connections hold some 710 descriptors, measured here.
- `PROOF_LOAD_SECONDS` (default 150) and `PROOF_LOAD_TASKS` (default 200, at most 200)
  shorten or narrow the DynamoDB check; under 90 seconds the memory is not judged.

**`docs/project/aws-proof.md`** has a sentence that has to go: "and `load`. Nothing here
measures speed, and nothing runs for long". The part `examples` still leaves
`examples/load.blood` out; this part is the same approach, on real services.

## 3. Text for `docs/project/aws-proof.md`

Row for the table of parts:

```
| `load` | Two tables, three queues, a stream of two shards | Many calls at once, for minutes: 200 tasks that each put an item and read it back at the same moment, every 400 ms for 150 s (some 75,000 round trips, each held against what was put), with the calls a second, the latency of each operation at p50, p90 and p99, the requests the retry layer sent again, the memory of the process thirty seconds in and at the end (32 MiB more fail the check) and its descriptors before and after; `BatchWriteItem` until nothing comes back unprocessed; a table of 1 WCU that DynamoDB throttles, on which each of the [three retry layers](/guide/retries-logging) is counted try by try: three tries and pauses of 250 to 500 ms and 500 to 1,000 ms for `Simple`, four tries that each say which they are in `amz-sdk-request` for the standard strategy, and a quota of 10 tokens that allows two retries and then none; 5,000 messages through Amazon SQS in batches from 50 tasks, received and deleted by 40, none lost and the duplicates counted; a long poll; a FIFO queue whose eight groups each arrive in order and whose repeated batch is taken once; `PutRecords` at three times what a shard takes, the records that failed put again, and both shards read back; a scope cut off with 150 calls under way, each of which ends as `Cancelled`, after which the same pools serve 200 calls |
```

For "What the first run may trip over":

```
- **The part `load`.** Nothing of it ran on AWS before its first run; its program ran here
  against a stand-in written for the purpose, which shows that the harness counts right and
  nothing about AWS. Three checks need AWS to refuse something, and fail with "nothing was
  shown" when it does not: that a table of 1 WCU throttles items of 40 KB within 200 puts
  and stays throttled while four such items a second are sent at it; that a shard refuses
  part of 3,000 records of 1 KiB sent in one second; that DynamoDB names the first as
  `ProvisionedThroughputExceededException`. What the adaptive strategy does on that table
  is a question and fails nothing. The numbers of the retry layers that are checked are the
  ones [the guide](/guide/retries-logging#sdk-strategies) states.
```

Cost, for the section that states it, at the prices of us-east-1 as I remember them
(DynamoDB on demand 0.625 USD per million write request units and 0.125 per million read
request units, twice that before the cut of November 2024; SQS 0.40 USD per million
requests, FIFO 0.50; a Kinesis shard 0.015 USD an hour). They were not read again on AWS's
pricing pages for this, which are not plain text: at twice these prices the run is still
0.20 USD.

| What | Requests | USD |
|---|---|---|
| DynamoDB on demand: PutItem, items under 1 KB | about 75,000, + 3,000 of `cancel` + 500 in batches | 0.05 |
| DynamoDB on demand: consistent GetItem | about 75,000 | 0.01 |
| DynamoDB, table of 1 WCU and 1 RCU, some three minutes | about 600, most of them refused | under 0.01 |
| SQS | about 2,200 (within the free million, else 0.001) | 0.00 |
| Kinesis: two shards, minutes, billed by the hour; 5,000 records | about 40 | 0.03 |
| **A run** | about 157,000 | **about 0.10** |

Time: about 9 to 12 minutes: tables 20 s, DynamoDB 150 s and its rest, batch 5 s, cancel
10 s, throttle about 2 minutes (the batch on 1 WCU is the slow step), adaptive 30 s, SQS
1 minute, FIFO 20 s, Kinesis 1 to 2 minutes (the stream takes its time to be ACTIVE).
`minutes=25` is the limit proposed.

## 4. By hand

Nothing, once the stack of `role.yaml` is updated with the actions above.

## What was verified on this machine, and what was not

- `blood check` and `blood lint` of `aws-proof/programs/load.blood`: `ok: check`,
  `ok: 0 lint findings`. `blood build proof.load.main --release`: built.
- `shellcheck -x -s sh aws-proof/parts/load.sh`: clean. `sh -n`: parses.
- Every mode of the program ran to status 0 against a stand-in of about 200 lines of Python
  on 127.0.0.1 (not committed: it is not AWS, and the repository's own emulator runs are
  another script's business). It answers the calls the program makes, throttles a table
  whose name holds `slow` from a bucket of 300 units that refills at one a second, refuses
  the records past 1,000 a second for a shard, keeps the order of a FIFO group and drops a
  repeated deduplication id. Against it: 200 tasks for 75 s made 37,400 round trips, 200
  calls under way at once, 710 descriptors at work and 110 at rest, memory 34,060 KiB at
  30 s and 34,056 KiB at 75 s; the three retry layers gave 3, 4 and (with the quota) 3 then
  1 tries, with pauses inside the documented bounds; 150 tasks cut off after 3 s all ended
  as `Cancelled` after 3,054 ms. That is evidence that the program measures what it says.
  It is no evidence about DynamoDB, SQS or Kinesis.
- Not verified: everything on AWS. In particular the three "nothing was shown" conditions
  above, the latencies, and whether a GitHub runner lets `ulimit -n` rise.

## Asked for, and not in the library

- **Connections opened**: the client does not expose a count of connections (nor does
  `aws.crt` expose pool statistics). The part reports the descriptors of the process
  instead, at work and at rest, and says so in its output.
- **A Kinesis client**: none is checked in (`aws.codegen` can generate one; the emulator
  script does). The program declares the seven operations it needs by hand with
  `@derive(aws.Client)`, which also puts a hand-written awsJson1_1 client under load.
- **A hook that counts attempts**: there is `aws.Call.Observed`, but the part counts with
  two layers of its own, one above and one beneath the retry layer, as `examples/load.blood`
  does: it needs the time and the `amz-sdk-request` header of each try, per call.
- **More than 200 tasks**: Blood 0.0.26 parks some 254 threads, and
  `std.tasks.for_n_bounded` runs 64 at once at most whatever it is told
  (`docs/guide/pagination-concurrency.md`), so the 200 are forked in a scope. "A few
  hundred in flight" is 200 here, and the check fails under 100.
