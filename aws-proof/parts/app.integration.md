# Part `app`: what the shared files need

The part is `aws-proof/parts/app.sh` and the package `aws-proof/app` (`proof.app`: the
functions `proof.app.function.main`, the driver `proof.app.driver.main`). It changes no
shared file. What follows is ready to paste into them. Without sections 1 and 2 the part
cannot run.

## 1. `aws-proof/role.yaml`

### 1a. The execution role of the functions, and its boundary

The functions of the parts so far call nothing. Those of this part call AWS with the
credentials of `blood-aws-proof-function`: that is what the part is for. Every statement
names resources of the proof only, and `PutEvents` is held to the source of the proof as
it is for the role of the workflow. The role of the workflow can already do each of these
(`blood-aws-proof-events`, `blood-aws-proof-signing`), so the function role gains nothing
the run did not have.

A permissions boundary and the policy of the role must both allow a call, so the same
statements go in both places.

In `ServiceRoleBoundary`, after `SendTraceSegments` (`sts:GetCallerIdentity` is there
already, as `AskWhoItIs`):

```yaml
          # The functions of the part `app` call AWS themselves: the object a notification
          # names, the table, the queue, the topic, and the bus `default` with the source
          # of the proof alone (see EventsOfTheProofOnTheDefaultBus).
          - Sid: ReadTheObjectsOfTheProof
            Effect: Allow
            Action: s3:GetObject
            Resource: !Sub "arn:${AWS::Partition}:s3:::blood-aws-proof-*/*"
          - Sid: WriteTheItemsOfTheProof
            Effect: Allow
            Action:
              - dynamodb:PutItem
              - dynamodb:UpdateItem
            Resource: !Sub "arn:${AWS::Partition}:dynamodb:*:${AWS::AccountId}:table/blood-aws-proof-*"
          - Sid: SendToTheQueuesAndTopicsOfTheProof
            Effect: Allow
            Action:
              - sqs:SendMessage
              - sns:Publish
            Resource:
              - !Sub "arn:${AWS::Partition}:sqs:*:${AWS::AccountId}:blood-aws-proof-*"
              - !Sub "arn:${AWS::Partition}:sns:*:${AWS::AccountId}:blood-aws-proof-*"
          - Sid: PutEventsOfTheProofOnTheDefaultBus
            Effect: Allow
            Action: events:PutEvents
            Resource: !Sub "arn:${AWS::Partition}:events:*:${AWS::AccountId}:event-bus/default"
            Condition:
              "ForAllValues:StringEquals":
                "events:source": blood-aws.proof
              "Null":
                "events:source": "false"
```

In `FunctionRole`, policy `function`, after its last statement:

```yaml
              # What the functions of the part `app` ask AWS for (aws-proof/app/function.blood).
              - Effect: Allow
                Action: s3:GetObject
                Resource: !Sub "arn:${AWS::Partition}:s3:::blood-aws-proof-*/*"
              - Effect: Allow
                Action:
                  - dynamodb:PutItem
                  - dynamodb:UpdateItem
                Resource: !Sub "arn:${AWS::Partition}:dynamodb:*:${AWS::AccountId}:table/blood-aws-proof-*"
              - Effect: Allow
                Action:
                  - sqs:SendMessage
                  - sns:Publish
                Resource:
                  - !Sub "arn:${AWS::Partition}:sqs:*:${AWS::AccountId}:blood-aws-proof-*"
                  - !Sub "arn:${AWS::Partition}:sns:*:${AWS::AccountId}:blood-aws-proof-*"
              - Effect: Allow
                Action: events:PutEvents
                Resource: !Sub "arn:${AWS::Partition}:events:*:${AWS::AccountId}:event-bus/default"
                Condition:
                  "ForAllValues:StringEquals":
                    "events:source": blood-aws.proof
                  "Null":
                    "events:source": "false"
              - Effect: Allow
                Action: sts:GetCallerIdentity
                Resource: "*"
```

The trust policy of `FunctionRole` and `iam:PassRole` stay as they are: the driver hands
Lambda the role `blood-aws-proof-function`, which `HandTheRolesOfThisStackToTheirServices`
already allows, for `lambda.amazonaws.com` alone.

### 1b. The role of the workflow

Two actions of DynamoDB are missing from the statement `Tables` of
`blood-aws-proof-signing`. Add them to its `Action` list; the resources stay the same:

```yaml
              # The part `app`: BatchGetItem, and the ConditionCheck of a TransactWriteItems
              # (its Put and Update are dynamodb:PutItem and dynamodb:UpdateItem).
              - dynamodb:BatchGetItem
              - dynamodb:ConditionCheckItem
```

Everything else the driver asks for is allowed today. It was read against the file, not
tried: Lambda (`CreateFunction`, `GetFunction`, `AddPermission`, `InvokeFunction`,
`CreateEventSourceMapping`, `GetEventSourceMapping`), CloudWatch Logs (`CreateLogGroup`,
`PutRetentionPolicy`, `FilterLogEvents` on `/aws/lambda/blood-aws-proof-*`), Amazon S3
(`CreateBucket`, `PutBucketNotification`, `PutObject`, `ListBucket` for the waiter's
`HeadBucket`), Amazon SQS (`CreateQueue` with its attributes, `GetQueueAttributes`,
`SendMessage` for `SendMessageBatch`, `ReceiveMessage`, `DeleteMessage` for
`DeleteMessageBatch`), Amazon SNS (`CreateTopic`, `Subscribe`), EventBridge (`PutRule`,
`PutTargets` on `rule/blood-aws-proof-*`), DynamoDB (`CreateTable`, `DescribeTable`,
`GetItem`, `PutItem`, `UpdateItem`, `Query`, `Scan`), `sts:GetCallerIdentity`.

The stack must be updated before the first run of the part: that is the one thing to do by
hand.

## 2. `workspace.blood`

A member more, after `"aws-proof/events_function"`:

```
"aws-proof/app",
```

The package is its own (not `aws-proof/programs`) because the function and the driver share
their structures and the two clients written by hand, and because `baws lambda package`
then links into the function only what `proof.app` needs.

## 3. `aws-proof/run.sh`

The part's name in the three places that list them:

```sh
# PART is one of: lambda, events, signing, examples, cloudfront, elasticache, rds,
# memorydb, telemetry, mrap, app.
```

```sh
  echo "usage: run.sh lambda|events|signing|examples|cloudfront|elasticache|rds|memorydb|telemetry|mrap|app" >&2
```

```sh
  lambda | events | signing | examples | cloudfront | elasticache | rds | memorydb | telemetry | mrap | app) ;;
```

`--build` needs nothing: the part builds `baws` (`build_baws`), packages the functions and
builds its driver into `$BIN/proof-app` itself. To build the driver ahead with the others,
`--build` may add, after `build_programs ...`:

```sh
  if [ ! -x "$BIN/proof-app" ]; then (cd "$ROOT" && blood build proof.app.driver.main --release -o "$BIN/proof-app"); fi
```

(`build_programs app` would not do: it builds `proof.app.main`, and the entry point is
`proof.app.driver.main`.)

## 4. `aws-proof/teardown.sh`, `aws-proof/lib.sh`, `aws-proof/programs/package.blood`

Nothing. Everything the part makes is found by what `teardown.sh` already lists by the
prefix `blood-aws-proof-`:

| What the part makes | Name | Kind of `teardown.sh` |
|---|---|---|
| four functions, two event source mappings | `$NAME-app-ingest`, `-worker`, `-stream`, `-probe` | `functions` (their mappings go with them) |
| four log groups, kept one day | `/aws/lambda/$NAME-app-*` | `log_groups` |
| three queues | `$NAME-app-work`, `-dead`, `-side` | `queues` |
| a topic and its subscription | `$NAME-app` | `topics` |
| a bucket with ten objects | `$NAME-app` | `buckets` |
| a table with a stream | `$NAME-app` | `tables` |
| a rule on the bus `default` and its target | `$NAME-app` | `rules` |

The rule is on the bus `default` on purpose: `teardown.sh` lists the rules of that bus
alone, and the role may put events of the source `blood-aws.proof` there. The part makes no
bus, no layer, no role, no generated client: Amazon EventBridge and CloudWatch Logs are
asked through two small clients written by hand in `aws-proof/app/clients.blood`, so
nothing has to be generated before `blood check` or the build.

## 5. `.github/workflows/aws-proof.yml`

In the description of the input `parts`, `app` after `mrap`. In the `case` that gives each
part its code and its minutes:

```sh
              app) code=ap minutes=25 ;;
```

The part takes six to nine minutes on AWS by the waits written in it (see section 7); the
build of `baws`, of the functions and of the driver comes on top. 25 leaves room for both.

It needs no step of its own: no musl, no Docker, no `psql`. It needs `unzip` and `objdump`
(binutils), which the image `ubuntu-24.04` has; the part stops at once if either is
missing. It makes x86-64 functions on the runner `ubuntu-24.04`. Run on `ubuntu-24.04-arm`
it would make arm64 functions with no other change (it reads `uname -m`): that would be a
second job with `runs-on` of its own, and is not asked for here.

Whether `app` joins `quick` or `all` is the owner's choice. It fits `quick` by cost and
time.

## 6. `docs/project/aws-proof.md`

A row for the table of the parts:

```markdown
| `app` | A bucket, a table with a stream, three queues, a topic, a rule, four functions | A small application of which everything is written with the library. The functions are Blood programs that call AWS with the credentials of their execution role, linked to the CRT with `baws lambda package --dynamic`: a notification of Amazon S3 is read, the object is fetched, an item is written once (`PutItem` with a condition) and counted (`UpdateItem`), and a message, a notification and an event are sent on. A second function answers Amazon SQS with a [partial batch response](/guide/lambda#events): the message that fails reaches the dead-letter queue, the others of its batch are not handed over again. A third reads the stream of the table. The driver makes all of it through the clients (`CreateFunction`, `CreateEventSourceMapping`, `PutBucketNotificationConfiguration`), then reads it back: `Query` and `Scan` in pages, `BatchGetItem`, `TransactWriteItems` and its cancellation reasons, `FilterLogEvents` for each request id, a cold start and warm invocations, a function stopped at its time limit |
```

For "What the first run may trip over":

```markdown
- The part `app` holds AWS to these, each from AWS's documentation and none tried before
  its first run: the keys of an S3 notification are encoded as a form is (`+` for a space);
  Lambda checks that the time limit of a function is no longer than the visibility timeout
  of its queue; the reasons of a cancelled transaction come in the order of its items, with
  the code `None` for the item that did not fail; the answer to an invocation stopped at its
  time limit says `Task timed out after`; a line `REPORT RequestId: <id>` is in the log of
  each invocation. One thing is asked and not held to anything: what Lambda names the
  session of the execution role.
- Its functions are linked on the runner to the glibc of the runner. A check reads which
  versions of glibc's symbols the program asks for, and fails before anything is made if
  one is later than the 2.34 of `provided.al2023`. Built in this repository's sandbox the
  program asked for 2.34 at most; a later image of the runner or a later CRT can change that.
- A message that fails is handed to the function twice (`maxReceiveCount` 2) before Amazon
  SQS moves it, each time after a visibility timeout of 20 seconds. The check waits three
  minutes for the dead-letter queue. It fails if no batch held the failing message together
  with another: five messages sent in one `SendMessageBatch` to an idle queue with a batch
  window of three seconds are expected in one batch, and AWS does not promise it.
```

## 7. Cost and time

Per run, in us-east-1 or any region the workflow offers: under a hundred invocations of 256 MB
functions, of which the longest is stopped after 5 seconds; some hundred requests to a
table billed by the request; ten objects of 300 kB together; under a thousand requests to
Amazon SQS; twenty notifications and events; kilobytes of logs kept one day. Under one
cent, were none of it within a free tier.

Time on AWS, by the waits the part has: the resources and the functions about a minute (a
mapping to become `Enabled`: three minutes at most); the ten objects through the three
functions under a minute; the partial batch one to two minutes (two visibility timeouts of
20 seconds and the batch window; three minutes at most); the invocation made again under a
minute; the probe and the time limit half a minute; the logs up to two minutes for
CloudWatch Logs to show the last lines. Six to nine minutes are expected, and no single
wait is longer than three.
