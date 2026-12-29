# Part `streams`: what the shared files need

The part is `aws-proof/parts/streams.sh`. Its program is `aws-proof/generated/streams.blood`
(`proof.streams.main`), built by `build_streams` of `aws-proof/generated.sh` in a workspace
of its own under `$PROOF_OUT/generated/streams`, because four of its clients (Kinesis,
Transcribe Streaming, CloudWatch Logs, Polly) are not checked in. Nothing below is applied:
these are the lines for the files a part may not change.

Nothing of this part has run on AWS. See "What is not verified" at the end.

## 1. `aws-proof/role.yaml`

A new managed policy, and its reference in `ManagedPolicyArns` of the role
(`- !Ref ProofStreamsPolicy`). Every action is held to resources named `blood-aws-proof-*`
where the service has resources; the three statements with `Resource: "*"` are for actions
that take none.

```yaml
  # Part `streams`: the answers and the calls that are streams of events.
  ProofStreamsPolicy:
    Type: AWS::IAM::ManagedPolicy
    Properties:
      ManagedPolicyName: blood-aws-proof-streams
      PolicyDocument:
        Version: "2012-10-17"
        Statement:
          # Amazon Nova Micro, and nothing else: through the inference profiles of the
          # three parts of the world, and the model they hand the request to, in whichever
          # region that is. Converse is authorised as InvokeModel, ConverseStream as
          # InvokeModelWithResponseStream.
          - Sid: OneSmallModel
            Effect: Allow
            Action:
              - bedrock:InvokeModel
              - bedrock:InvokeModelWithResponseStream
            Resource:
              - !Sub "arn:${AWS::Partition}:bedrock:*:${AWS::AccountId}:inference-profile/us.amazon.nova-micro-v1:0"
              - !Sub "arn:${AWS::Partition}:bedrock:*:${AWS::AccountId}:inference-profile/eu.amazon.nova-micro-v1:0"
              - !Sub "arn:${AWS::Partition}:bedrock:*:${AWS::AccountId}:inference-profile/apac.amazon.nova-micro-v1:0"
              - !Sub "arn:${AWS::Partition}:bedrock:*::foundation-model/amazon.nova-micro-v1:0"
          # Neither keeps anything, and neither action takes a resource: a sentence is
          # spoken, and transcribed.
          - Sid: SpeechThereAndBack
            Effect: Allow
            Action:
              - polly:SynthesizeSpeech
              - transcribe:StartStreamTranscription
            Resource: "*"
          # The consumers of the streams of the proof. ProofEventsPolicy already lets the
          # role make, describe, fill and delete a stream named blood-aws-proof-*.
          - Sid: ConsumersOfTheStreams
            Effect: Allow
            Action:
              - kinesis:RegisterStreamConsumer
              - kinesis:DescribeStreamConsumer
              - kinesis:DeregisterStreamConsumer
              - kinesis:ListStreamConsumers
              - kinesis:SubscribeToShard
              - kinesis:ListShards
            Resource:
              - !Sub "arn:${AWS::Partition}:kinesis:*:${AWS::AccountId}:stream/blood-aws-proof-*"
              - !Sub "arn:${AWS::Partition}:kinesis:*:${AWS::AccountId}:stream/blood-aws-proof-*/consumer/*"
          # ProofLambdaPolicy already lets the role make, write and delete a log group named
          # blood-aws-proof-*.
          - Sid: TailOfTheLogs
            Effect: Allow
            Action:
              - logs:StartLiveTail
              - logs:StopLiveTail
            Resource: !Sub "arn:${AWS::Partition}:logs:*:${AWS::AccountId}:log-group:blood-aws-proof-*"
```

Why each:

- `bedrock:*` on four ARNs: the five checks of Bedrock. Without it the first of them fails
  with the refusal of IAM (the program tells a refusal of IAM from "the account has no
  access to the model", which is a `skipped`).
- `polly:SynthesizeSpeech`: the audio of the Transcribe check is a sentence Polly speaks, so
  that a transcript can be checked for words. Generated noise would only prove the stream
  opens.
- `transcribe:StartStreamTranscription`: AWS's documentation gives `"Resource": "*"` for it.
- Kinesis: `SubscribeToShard` is authorised on the consumer, the other three on the stream
  or the consumer. `ListStreamConsumers` and `ListShards` are not called by the part; they
  are for looking at a leftover by hand, and may be dropped.
- `logs:StartLiveTail`: on the log group. `StopLiveTail` is what closing the stream is
  authorised as, where AWS asks for it.
- S3 SelectObjectContent is authorised as `s3:GetObject`, which ProofSigningPolicy has for
  `blood-aws-proof-*`. Nothing to add.

## 2. `aws-proof/run.sh`

- the comment of the parts and the `case $PART in`: add `streams`.
- `--build`: nothing. The part builds its own program (`build_streams`), because it needs
  generated clients. If the build is wanted before the credentials, as for the others, add
  to the `--build` branch, after `. lib.sh`:

  ```sh
  if [ "${PART_TO_BUILD:-}" = streams ]; then
    # shellcheck source-path=SCRIPTDIR source=generated.sh
    . "$ROOT/aws-proof/generated.sh"
    build_streams
  fi
  ```

  and set `PART_TO_BUILD: ${{ matrix.part }}` on the workflow's build step. Measured here:
  generating the seven clients and building takes 25 s on four cores.
- the tools: none new (`aws`, `python3`, `blood` are already required).

## 3. `aws-proof/teardown.sh`

Nothing. What the part makes is found by the prefix already:

- the stream `blood-aws-proof-RUN-subscribed`, deleted with `--enforce-consumer-deletion`,
  which takes its two consumers (`...-reader`, `...-leaver`) with it;
- the log group `blood-aws-proof-RUN-tail`;
- the bucket `blood-aws-proof-RUN-select`, emptied and deleted.

Bedrock, Polly and Transcribe keep nothing.

## 4. `aws-proof/lib.sh`, `aws-proof/programs/package.blood`

Nothing. `aws-proof/generated.sh` is new and is read by the two new parts; nothing is added
to the package `proof` of the workspace.

## 5. `.github/workflows/aws-proof.yml`

- the input `parts`: name `streams` in its description. Whether it joins `quick` is the
  owner's choice: it costs cents and takes about six minutes.
- the plan: `streams) code=st minutes=20 ;;`
- the models: the part fetches the seven it needs itself, with `scripts/fetch-models.sh`
  (a sparse checkout of github.com/aws/api-models-aws at the pinned commit, into
  `$PROOF_OUT/models`). The runner needs `git` and the network, which it has. To use models
  that are already on the machine, set `PROOF_MODELS` to their `models` directory.
- optional input `bedrock-model`, passed as `PROOF_BEDROCK_MODEL`: another model or
  inference profile than Nova Micro. The IAM statement above then has to name it.

## 6. `docs/project/aws-proof.md`

> ### `streams`: streams of events, and HTTP/2
>
> What it shows. The library frames, checks and signs the messages of AWS's event streams
> itself. Until this part, the calls that send events while they are answered, and HTTP/2
> at all, had only met a server of the test suite.
>
> - **Bedrock**, with Amazon Nova Micro through the inference profile of the region:
>   `Converse` answered whole, with a usage that adds up; `ConverseStream`, whose events
>   have to come in order (the start of the message, deltas of text, the end of the block,
>   the end of the message, then the metadata with the usage, once); 
>   `InvokeModelWithResponseStream`, each chunk a JSON document of the model; a
>   conversation without a message, refused as `ValidationException` (HTTP 400) before any
>   stream; and a stream closed at its first piece of text, three times over, with a call
>   after it.
> - **Amazon Transcribe**, `StartStreamTranscription`: HTTP/2 over TLS, the request a
>   stream of signed events. A sentence Amazon Polly speaks (16-bit PCM at 16 kHz) is sent
>   a tenth of a second at a time, the end is said, and the transcript is read to the end of
>   the answer: a whole result has to come, and hold one of the words that were spoken. A
>   second call asks for a sample rate of 1 Hz and has to be refused with an error of the
>   service, from the head of the answer or as its first event.
> - **Kinesis**, `SubscribeToShard`, which Kinesis serves over HTTP/2 only: a consumer is
>   registered on a stream of one shard; three records put before are read; eight records
>   of 256 KiB are put while the subscription is open and nobody reads, then read half a
>   second an event (2 MiB wait behind a window of 256 KiB); three more are put and read.
>   Every record is held, byte for byte and in order, against what was put. A second
>   subscription of the same consumer has to be answered with an error of the service that
>   names its request, or taken.
> - **CloudWatch Logs**, `StartLiveTail`: the session start is the first event, and a line
>   written while the tail is open comes down it.
> - **Amazon S3**, `SelectObjectContent`: AWS no longer offers S3 Select to accounts that
>   never used it. Either the query runs, and its record, statistics and end have to come
>   as events; or S3 refuses it with an error of the service, which the check says.
>
> Three questions are recorded and fail nothing: what Transcribe says to a call that stops
> sending, what a subscription says when its consumer is deregistered, and (in the S3
> check's line) which of the two answers this account gets.
>
> What it assumes. The account can call Amazon Nova Micro in the region. If Bedrock refuses
> the account (not the role), the five checks of Bedrock are `skipped`, with what Bedrock
> said. The region has Bedrock with Nova Micro, Transcribe streaming and Polly:
> us-east-1 does. In another region set `PROOF_BEDROCK_MODEL`.
>
> What it does not show. `InvokeModelWithBidirectionalStream` (Nova Sonic) is not called:
> it is not cheap to hold a session, and the model needs its own access. Several exchanges
> on one HTTP/2 connection are not shown, because the library does not offer them: each
> stream has a connection of its own. An exception sent in the middle of a stream is not
> provoked by a check, since none of the four services gives a sure way to; the three
> questions are where one would show.
>
> Cost and time: under five cents a run (a Kinesis shard and a consumer for some minutes,
> under a minute of Transcribe, some hundred tokens of Nova Micro, a live tail session of
> under two minutes). About six minutes, of which the build is one.

## 7. Cost, time, and what the owner does by hand

- Cost: under 0.05 USD a run. Time: about 6 minutes expected (limit 20).
- By hand, once: update the stack of `role.yaml` with the policy above. Nothing in the
  Bedrock console should be needed for an Amazon model in us-east-1 (AWS's documentation
  says access to them is on by default in commercial regions); if the first run says
  `skipped`, the reason line is what Bedrock answered.

## What is not verified

Verified here, without AWS: the program builds against the generated clients (`blood
build`, release) and `blood lint` finds nothing; with no credentials it fails as a
credentials error before any request; `shellcheck -x` is clean on the part.

Not verified, because no emulator here speaks these streams and nothing ran on AWS:

- every check of the part, end to end. In particular the duplex call to Transcribe is the
  first time the library's HTTP/2 request stream meets a service.
- the order of Bedrock's events is asserted as AWS documents it for a text answer
  (messageStart, contentBlockDelta..., contentBlockStop, messageStop, metadata). A
  `contentBlockStart` is allowed anywhere and not required.
- whether a second `SubscribeToShard` of one consumer is refused or takes over: both are
  accepted and said.
- that the transcript of Polly's sentence holds "test", "three", "five", "3" or "5": if
  Transcribe hears none, the check fails and the log has the transcript.
- the request body of `invoke-stream` is Nova's own schema (`messages`, `inferenceConfig`
  with `maxTokens`), from AWS's documentation of Nova.
