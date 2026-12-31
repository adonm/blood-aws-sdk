---
title: Retries, logging, your own layer
description: Layers that wrap every AWS call at once - aws.Call.Retry, which is the standard retry strategy of the AWS SDKs, the adaptive one, the simple one, aws.Call.Logged, and how to write one.
---

# Retries, logging, your own layer

Every client of every service sends its calls through one service, `aws.Call`. A layer that provides
`aws.Call` and also needs it wraps whatever was provided before it, and so sees every call of every
client. Retries and logging come with the runtime, and writing one of your own
takes a dozen lines.

<<< @/.vitepress/excerpts/call.blood

## Retries

Without a retry layer a call is sent once. `aws.Call.Retry(policy)` sends it again when its error
says that can succeed. It is the "standard" retry strategy of the AWS SDKs, and the one to provide:

<<< @/.vitepress/excerpts/call-retry.blood

There are three ways to retry, each a layer, and they take the same `aws.RetryPolicy`:

<<< @/.vitepress/excerpts/call-retry-sdk.blood

| Layer | What it is | Provide it when |
|---|---|---|
| `aws.Call.Retry(policy)` | The standard strategy of the AWS SDKs: a pause with full jitter, the pause a service asks for, a retry quota, two headers on every try | Always, unless one of the two below fits better |
| [`aws.Call.Retry.Adaptive(policy)`](#adaptive) | `aws.Call.Retry`, and a limit on how fast calls are sent to a service that throttles | A program sends so much to one service that it is throttled, and can wait |
| [`aws.Call.Retry.Simple(policy)`](#simple) | A retry in which every call stands alone: no quota, no pause a service asks for, no header | A program wants nothing shared between its calls, or a test counts sleeps |

`aws.Call.Retry.InMode(mode, policy)`, *new in 2.1.0*, is the first or the second of them, as
[`mode`](#retry-environment) says.

One of them stands in a stack, where the examples of this guide write `aws.Call.Retry(...)`.

What all three do:

- **What is retried.** Errors whose `retryable` is `true`: throttling, a 5xx answer, a connection
  that failed or timed out. [Errors](/guide/errors#retryable-errors) has the list. A refusal such as
  a validation error is not sent again. An error
  [the model of the service marks as retryable](#model-marks) is `retryable` too, whatever its
  status, an error Amazon S3 sends [after it answered 200](#late-errors) is retried when its
  code is in the list, and so is a whole answer whose body does not have
  [the checksum it states](/guide/s3#checksums): `aws.Call.Live` fails that try as
  `ChecksumMismatch`.
- **Each try is a new request.** The layers underneath sign it afresh, so its signature carries the
  time of the try. Where the first try was refused because the clock of this machine is wrong, the
  next is signed by the time of the service: [A clock that is wrong](#clock-skew).
- **The idempotency token stays the same.** A client asks for the token once, before the first try, so
  the service can tell a retry from a second call. See [Idempotency tokens](/guide/idempotency).
- **A call that is [read as it arrives](/guide/streams) is sent again until its response has
  begun**, and no read is retried. An [upload](/guide/streams#uploads) and a call that
  [goes both ways](/guide/streams#duplex) pass through untouched and are sent once:
  [What no retry layer does](#what-it-is-not).

### The policy

<<< @/.vitepress/excerpts/retry-policy.blood

<!--@include: @/.vitepress/excerpts/retry-policy.md-->

A policy is a value. `aws.RetryPolicy {}` has the defaults. Name only what differs from them, or
write them all:

<<< @/../examples/guide.blood#retry-policy{blood}

The functions of the policy that the layers call, and the costs of the quota, are support: they are
documented and may change in a minor version. See [Compatibility](/project/compatibility#not-covered).

<<< @/.vitepress/excerpts/retry-strategy.blood

### The policy of DynamoDB {#dynamodb-policy}

*New in 2.1.0.* The AWS SDK for Java gives its DynamoDB client four tries, and a backoff that starts at
25 ms. `aws.RetryPolicy.dynamodb()` is that policy, for a retry layer that DynamoDB has to itself:
`aws.Call.Retry(aws.RetryPolicy.dynamodb())`. The other numbers are the defaults. A layer provided with
`aws.RetryPolicy {}` retries DynamoDB as any other service.

### From the environment {#retry-environment}

*New in 2.1.0.* No retry layer reads the environment. A program that is to follow the two variables of
the AWS SDKs asks for them:

<<< @/../examples/guide.blood#retry-environment{blood}

- `aws.RetryMode.from_env()` reads `AWS_RETRY_MODE`: `standard`, `adaptive`, or nothing when it is not set
  or empty. What stands for nothing is the program's to write; the AWS SDK for Java takes the standard
  strategy. Any other word fails as `InvalidRetryPolicy`, and so does `legacy`, a strategy this library
  does not have.
- `aws.RetryPolicy.from_env_or(policy)` is `policy` with the `max_attempts` of `AWS_MAX_ATTEMPTS`, and
  `policy` itself when that is not set. A value that is no whole number from 1 to 2147483647 fails as
  `InvalidRetryPolicy`.

The settings `retry_mode` and `max_attempts` of a profile are not read.

## The strategy of the AWS SDKs {#sdk-strategies}

This is what `aws.Call.Retry` does, and `aws.Call.Retry.Adaptive` with it.

- **A pause with full jitter.** The pause before a retry is a random time below a bound. The bound
  is `base_delay_ms` for the first retry and doubles with each one after, up to `max_delay_ms`.
  After a throttling error it starts at `throttled_base_delay_ms` instead. With the defaults the
  second try waits 0 to 49 ms and the third 0 to 99 ms, or 0 to 999 ms and 0 to 1,999 ms after
  throttling. The pause can be 0. Many clients that failed together do not come back together.
- **The pause a service asks for.** A failed answer can say how long to wait, in
  `x-amz-retry-after`, in milliseconds. The layer waits the longer of that and its own backoff, and
  at most 5 seconds more than its own backoff, which can be more than `max_delay_ms`. A value that
  is no whole number asks for nothing. The `Retry-After` of HTTP is not read, as the AWS SDK for
  Java no longer reads it.
- **A retry quota**, described [below](#quota).
- **Two headers on every try.** `amz-sdk-invocation-id` is a version 4 UUID, the same for every try
  of a call. `amz-sdk-request` is `attempt=N; max=M`, the number of the try and `max_attempts`.
  They are set before the request is signed, so they are signed like any other header. They are
  set by name: a header of that name the request already has is replaced where it stands,
  whatever its case, so a try carries each of the two once. With one of these layers above
  another, what is sent is what the layer next to the wire says. The layer copies the request
  once for all the tries of a call, body included, and the caller's request is not touched. An
  upload and a call that goes both ways carry neither.

Both layers need `std.sys.Clock` to sleep and `std.sys.Random` for the jitter and for the id of a
call. A `main` that needs `std.sys.Host` has both. `aws.Call.Live` needs both already, so a stack
that has `aws.Call.Live` has them.

### The retry quota {#quota}

A client that retries every failed call multiplies its load on a service that is failing. The
quota is a count of tokens that retries draw on:

- It starts with `quota` tokens, 500 by default.
- A retry takes 14 tokens, or 5 after a throttling error.
- The cost is taken whole or not at all.
- When fewer tokens are left than a retry costs, a failed call is not sent again. Its error is
  returned as it is.
- A call that succeeds at its first try gives 1 token back. A call that succeeds after retries
  gives back what its last retry took. A call that fails for good gives nothing back.
- The quota never holds more than it started with.
- `quota: 0` means no quota: every retry the other rules allow is made.
- A call that waits long for its answer by design, such as `ReceiveMessage` of SQS or
  `GetActivityTask` of Step Functions, still makes the pause when the quota refuses the retry, and
  then returns its error: a loop around it does not spin.

Each `provide` of the layer has its own quota. Under one `provide`, the calls of all tasks share
it, with one quota for each service, told apart by `Api.sdk_id`. So one service that fails does not
take the retries of another.

### The numbers

Read from <SourceLink path="aws/retry.blood" />. The three layers take the same policy, so the
defaults of the fields are the same for all three:

| | `aws.Call.Retry` | `aws.Call.Retry.Adaptive` | `aws.Call.Retry.Simple` |
|---|---|---|---|
| Tries in all, by default | 3 | 3 | 3 |
| `base_delay_ms`, by default | 50 | 50 | 50 |
| `throttled_base_delay_ms`, by default | 1,000 | 1,000 | Not read |
| `max_delay_ms`, by default | 20,000 | 20,000 | 20,000 |
| Pause before the second try, by default | 0 to 49 ms | 0 to 49 ms | 25 to 50 ms |
| Pause before the third try, by default | 0 to 99 ms | 0 to 99 ms | 50 to 100 ms |
| The same two after a throttling error | 0 to 999 ms, 0 to 1,999 ms | 0 to 999 ms, 0 to 1,999 ms | No difference |
| `x-amz-retry-after` | Honoured, up to 5 s more than the backoff | Honoured, up to 5 s more than the backoff | Not read |
| `Retry-After` | Not read | Not read | Not read |
| Retry quota for each service | 500 tokens | 500 tokens | None |
| A retry takes | 14 tokens, or 5 after a throttling error | The same | |
| A success gives back | 1 token, or what its last retry took | The same | |
| `amz-sdk-invocation-id`, `amz-sdk-request` | On every try | On every try | Not sent |
| Limit on the rate of sending | None | From the first throttling error of a service that is followed by a retry | None |
| Needs | `std.sys.Clock`, `std.sys.Random` | `std.sys.Clock`, `std.sys.Random` | `std.sys.Clock` |

The rules and the numbers of `aws.Call.Retry` and `aws.Call.Retry.Adaptive` are those of the AWS SDK
for Java 2.x, read in its source at commit `7640e35`, where they are called retry behavior 2.1. The
comments of the source name the file and the line of each. `aws.Call.Retry.Simple` follows no SDK.

`aws.Call.Retry` and `aws.Call.Retry.Adaptive` refuse a policy no strategy can be made of, as Java
does: with `max_attempts`, `base_delay_ms`, `throttled_base_delay_ms` or `max_delay_ms` at 0, a call
fails as `InvalidRetryPolicy` and is not sent. A system that gives them no random bytes fails the
call as `NoRandomBytes`.

The two never send one call again, whatever its error: `SubscribeToShard` of Kinesis, as in Java.

These numbers are the defaults of today. A default that follows the AWS SDKs may change in a minor
version, when the SDKs change it: [Compatibility](/project/compatibility#behaviour).

## Adaptive {#adaptive}

`aws.Call.Retry.Adaptive` is `aws.Call.Retry` with a limit on how fast calls are sent to a
service that throttles.

- The limit is off until the first throttling error of a service that is followed by a retry. A
  service that never throttles is sent to at once.
- From then on every try takes a token from a bucket, and waits while the bucket has none. That
  includes the first try of a call, so a call can wait before it is sent at all, without having
  failed. A retry takes its token first and makes its pause after.
- A token is taken only when one is there. A try that finds none takes nothing, sleeps for the
  time the rest of one token takes to come at the rate of that moment, and asks again. So the
  bucket is never in debt, and a rate that has grown back shortens the wait.
- One sleep is two seconds at most, the time one token takes at the lowest rate. `max_delay_ms` does
  not bound it. How long a try waits for its token in all is not bounded: while a service
  throttles, tries go out at the rate the limit allows. Which of the tasks that wait at once gets
  the next token is not decided, where the AWS SDK for Java serves them in the order they came.
- In a scope that is cancelled the wait ends at once, with no token taken.
- A throttling error cuts the rate the bucket fills at to 0.7 of the rate calls were sent at
  lately, or of the bucket's own rate when that is lower. Each call that succeeds lets the rate grow
  back along a cubic curve. It is never above twice the measured rate of sending, and never under
  one token in two seconds.
- The limit is shared like the quota: by the calls to one service under one `provide` of the
  layer.
- A throttling error is one with status 429, one whose code the runtime knows for throttling, and
  one [the model marks as throttling](#model-marks).

This is a test of the runtime (<SourceLink path="aws/retry_tests.blood" />). `RtScripted` is a fake
`aws.Call` of that file, which plays answers back, and `RtDice(0)` gives random bytes that are all
zero, so every pause of the backoff is 0:

<<< @/.vitepress/excerpts/test-retry-adaptive.blood

In it the first try is throttled, so the second waits two seconds, the lowest rate. With
`max_delay_ms: 300` it waits the same two seconds, in one sleep: another test of the runtime sees to
that.

## Simple {#simple}

`aws.Call.Retry.Simple(policy)` is a retry without the rest of the strategy. It is the layer that
was called `aws.Call.Retry` up to 0.7.0.

- Every call stands alone: there is no retry quota. `quota` and `throttled_base_delay_ms` of the
  policy are not read.
- The pause is in the upper half of the bound: half of it is fixed and half is random. With the
  defaults the second try waits 25 to 50 ms and the third 50 to 100 ms.
- A pause the service asks for is not looked at.
- A try carries no `amz-sdk-*` header.
- It needs a clock and no random numbers: the jitter comes from the reading of the clock.

It retries the same errors as the other two, [an error after a 200](#late-errors) included.

The policy it takes has the defaults of the standard strategy, so `base_delay_ms` is 50, where it was
500 up to 1.8.1 and 100 in the layer of 0.7.0. A program that wants the pauses it had writes the
number: `aws.Call.Retry.Simple(aws.RetryPolicy { base_delay_ms: 500 })`.

## Testing it without waiting

A retry layer sleeps on `std.sys.Clock`. A test provides `std.sys.Clock.Test`, on which sleeping
moves the clock's reading and returns at once. `aws.Call.Retry` and `aws.Call.Retry.Adaptive` also
draw on `std.sys.Random`, and a test provides `std.sys.Random.Fixed`, or a layer of its own:

<<< @/../examples/guide_tests.blood#test-retry{blood}

A test that asserts exact sleeps provides `aws.Call.Retry.Simple`, whose pause depends on the
clock alone, or gives the standard layer random bytes it chose, as the test of the runtime
[above](#adaptive) does.

## A clock that is wrong {#clock-skew}

*New in 1.7.0.* A signature says the time it was made at, and a service refuses one whose time is
more than five minutes from its own (fifteen for Amazon S3). A machine whose clock is off is so
refused every call. The AWS SDKs read the time of the service from the refusal and sign again by
it, and so does this library. The correction is made by `aws.Call.Live`, which sees the answer and
tells the signer the time; a retry layer does what it does with any error that says another try can
succeed.

- **What is taken as the clock's fault.** An error response of a signed call, sent whole, with one
  of the codes `RequestTimeTooSkewed`, `RequestExpired`, `RequestInTheFuture`,
  `InvalidSignatureException`, `SignatureDoesNotMatch` or `AuthFailure`, whose `Date` header is
  four minutes or more from the time the request was signed by. The last three are said of any
  signature that does not hold, so the date beside them decides; it is asked beside the first three
  as well, since nothing else says what to correct by. An answer without a `Date` that can be
  believed corrects nothing.
- **Which date is believed.** *Since 1.7.1.* An HTTP date as a server writes it,
  `Thu, 01 Jan 2026 00:30:00 GMT`, of a time from 2020-01-01 to the end of 2199. A number, an
  RFC 3339 date and a date outside those years correct nothing, whoever sent them: the date is read
  before anything proves who answered, and a time that is kept is the time of every signature after
  it. The bound is on the time the service says, not on how far this machine is from it. A machine
  whose clock says 1970 is corrected by the fifty-six years it is behind.
- **What happens then.** The difference between the service's time and this machine's is kept in
  the layer, and the error is handed up with `retryable: true`. The retry layer above sends the
  call again like any other, with its pause and against its quota, and that try is signed as of the
  clock's reading plus the difference. Every call after it is signed so at its first try.
- **Once for a call.** A try that was signed by the service's time and is refused all the same has
  another fault. Its error is left as the service sent it, which is not retryable, and the call
  fails with it: a wrong secret key is not tried `max_attempts` times.
- **Without a retry layer** the first call still fails, with the service's code and
  `retryable: true`, and the next one is signed by the right time.
- **The difference is the layer's**: one for all the services called through one
  `provide` of `aws.Call.Live`, in memory, gone with the block. When the clock is set right while
  the program runs, the next refusal shows a date that is the clock's own, and the difference is
  taken away again.
- **A difference that no longer holds is dropped.** *Since 1.7.1.* Where the clock's reading plus
  the difference is outside 2020 to 2199, the difference is forgotten and the request is signed by
  the clock as it is. That is the case after a clock that was decades ahead has been set right: its
  correction would give a time decades ago, and a time before 1970 is signed by no signer, so no
  request would be sent and no answer could correct it. In 1.7.0 such a layer, over a signer of the CRT, could
  not sign until it was provided again. A clock that is still wrong after that is found wrong again.

A signer reads the time it is to sign by with `HttpRequest.signing_time`, as `aws.crt.Live`,
`aws.crt.Live.WithProvider` and `aws.Signer.SigV4` do. A signer of your own that reads its clock
alone signs as before, and is retried once to no effect.

Not corrected, and signed by the clock as it is: a [presigned URL](/guide/s3#presigned) and the
policy of a presigned POST, a call that [goes both ways](/guide/streams#duplex) with the events it
sends, and the request a refusal of which arrives outside `send`: an
[upload](/guide/streams#uploads) is signed by the corrected time once another call has found the
difference, but its own refusal teaches nothing.

The AWS SDKs and Tools Reference Guide has no page on this. The six codes and the four minutes
are those of the AWS SDK for Java 2.x, read in its source (`AwsErrorCode`, `ClockSkew`, commit
`99a6326b`), which takes the first three codes as the clock's fault without looking at the date.
No call of this library has been refused by AWS for its time and sent again: the tests answer
from a script, with a clock that stands still.

## What no retry layer does {#what-it-is-not}

None of the three puts an answer back together that is [read as it arrives](/guide/streams). Such
a call is sent again until its response has begun. What fails after that fails a read, and the
layer leaves reads alone: it wraps the sending of a call, and nothing can send half an answer
again.

None retries an upload: a call whose body is
[written piece by piece](/guide/streams#uploads), with an `_upload` function. Such a request is sent
once. The bytes that went out are not kept, so there is nothing to send again, and the layer passes
the upload on to the layer underneath. A `write` or a `finish` that fails says whether another
upload could get past it, in `retryable`, and starting that one is the caller's. The plain
operation, `put_object` beside `put_object_upload`, has its body in memory and is retried as ever.

Nor does one retry a call that [goes both ways](/guide/streams#duplex), which is sent events while
it answers. It is sent once, and one that breaks is the caller's to start again from its first
event.

## What a model marks retryable {#model-marks}

A model can mark an error as one another try can get
past, with the trait `smithy.api#retryable`, and say of it that it is throttling. The generator
reads the trait. On today's models 276 errors in 125 services carry it, 81 of them as throttling.

- The codes of the marked errors of a service are in its `@aws.api(...)`, under `retryable` and
  `throttling`, with a space between them. The client carries them in `aws.Api`, in the fields
  of the same names. DynamoDB has `retryable: "ReplicatedWriteConflictException"`.
- An error whose code is in `retryable` has `retryable: true`, whatever its status. So all three
  retry layers send its call again.
- An error whose code is in `throttling` counts as throttling: for the pause and the cost of a
  retry, and for the limit of `aws.Call.Retry.Adaptive`.
- The statuses and codes the runtime knows count beside the marks. A mark adds to them.
- 27 errors in 21 services have neither a status nor a code that says so, and are retried for
  their mark alone. DynamoDB's `ReplicatedWriteConflictException`, a 400, is one of them.
- One error is retried without a mark, a status or a code of the lists, since 1.7.1:
  `IDPCommunicationError` of AWS STS, a 400 that says the identity provider of
  `AssumeRoleWithWebIdentity` or `AssumeRoleWithSAML` could not be reached. The model of STS does
  not mark it, and the AWS SDK for Java adds it to the retry strategy of its STS client alone. The
  same code from another service is not retried.
- An error that ends [a stream of events](/guide/errors#in-a-stream) is marked through the union
  of the events: `aws.EventUnion.error_retryable`.
- [An error after a 200](#late-errors) is retried by the codes the runtime knows. The mark
  `retryable` is not read there.
- One mark takes something away. `ExpiredToken` and `ExpiredTokenException` are retried from any
  service but one whose model declares the code itself, which `aws.Api.token_errors` lists: from
  STS an `ExpiredTokenException` is the answer to the token the caller sent.

## An error after a 200 {#late-errors}

Amazon S3 answers some calls with status 200 and an error
document as the body, `CopyObject`, `UploadPartCopy` and `CompleteMultipartUpload` among them. The
client fails such a call when it reads the output. All three retry layers count
such an answer as a failed try:

- The answer is whole, its status is a success, and its body is an XML document whose root is
  `<Error>`, whatever is in it. A byte-order mark, an XML declaration and comments may stand before
  the root.
- The call is marked `late_errors` in its [`aws.Request`](#your-own-layer). The client of Amazon S3
  sets the mark for an operation whose output is read from an XML document, and no other client
  sets it: the AWS SDK for Java looks for such a document in the answers of S3 alone. A call that is not marked is left
  alone, whatever its answer holds: an object in S3 can be such a document.
- The error is retried when its code is a retryable one, such as `InternalError` or `SlowDown`. The
  status is 200, so only the code can say it. `AccessDenied` in such a document is returned at
  once.
- The quota counts it as a failure.
- When the tries are used up the call fails with that error: `status` is 200 and
  `retryable` is `true`.

This test is in the examples. `Late(n)` stands in for S3 and answers the first `n` calls with such a
document:

<<< @/.vitepress/excerpts/test-retry-late.blood

## What is not verified {#not-verified}

- **Little here has met AWS.** The three layers run against scripted answers in the tests of the
  runtime and of the examples. On AWS, in the part `lambda` of the [proof on AWS](/project/aws-proof#ran), which passed, a
  throttled `Invoke` was sent three times. The part `load` passed too: it held `Simple`, the
  standard strategy and a retry quota to their numbers on a table DynamoDB throttles.
- **One retried call has met AWS Emulator.** [The Lambda example](/guide/examples#lambda) leaves a
  function no concurrency, the emulator answers each `Invoke` with 429
  `TooManyRequestsException`, and the example fails unless `aws.Call.Retry` sent the call three
  times. [The S3 checksums example](/guide/examples#s3checks) reads an object through a transport
  that changes one byte, and fails unless the call was tried again before it failed as
  `ChecksumMismatch`. No run has seen a service send `x-amz-retry-after` or answer 200 with an
  error.
  On AWS, the part `load` emptied a quota of 10 tokens on a table DynamoDB throttles; of the
  adaptive layer it records what it did there and holds it to nothing.
- **The rules were read in the source of the AWS SDK for Java**, not measured against it. The tests
  pin down what this code does with them, not that the SDK does the same.
- **The runs on AWS were made before the numbers changed.** They held 1.x to its pauses and its
  quota. The numbers of 2.0.0 have met scripted answers.
- **Which errors are retried comes from tables of statuses and codes** in the runtime, and from
  [the marks of the models](#model-marks). No test has seen a service send a marked error. The
  tests of the generator answer a call with DynamoDB's `ReplicatedWriteConflictException` from
  a fake.
- **How long the adaptive limiter makes a try wait in all is not bounded**, as
  [Adaptive](#adaptive) says. One sleep is two seconds at most.
- **An independent review of this code was made** before 0.5.0, and what it found was fixed.
  [The roadmap](/project/roadmap#what-the-reviews-found) names the findings.

## Upgrading {#upgrading}

From 1.x, the numbers changed: [Upgrading to 2.0.0](/guide/upgrading#to-2-0-0) has each. From 0.7.0, the names and the default changed: `aws.Call.Retry` is the standard strategy, where it
was the simple layer, `aws.Call.Retry.Standard` is gone, and `aws.RetryStrategy` is
`aws.RetryPolicy`. [Upgrading from 0.7 to 1.0](/guide/upgrading#retries) has each line to change.
What a program that keeps the text `aws.Call.Retry(aws.RetryPolicy {})` gets:

- **Other pauses.** 0 to 49 ms before the second try, where it was 50 to 100 ms.
- **A retry quota**, 500 tokens for each service under one `provide` of the layer. A program that
  provides the layer in two places has two quotas.
- **The pause a service asks for is honoured**, up to 5 seconds more than the layer's own.
- **Two more headers on every try**, `amz-sdk-invocation-id` and `amz-sdk-request`, both signed.
- **One more need**, `std.sys.Random`. A `main` that needs `std.sys.Host` has it. A test adds
  `std.sys.Random.Fixed`.

Whatever the layer:

- **A call that S3 answers with 200 and a retryable error is sent again**, up to `max_attempts`
  times.
- **A layer that builds an `aws.Request` field by field** should copy `late_errors` from the
  request it was given. One that changes a clone of the request, as the layers of this page do,
  keeps it.
- **An error a model marks as retryable is `retryable`**, so a retry layer sends its call
  again: see [What a model marks retryable](#model-marks).
- **A whole answer whose body does not have the checksum it states** fails its try inside
  `aws.Call.Live`, as `ChecksumMismatch`, and a retry layer sends the call again: see
  [Checksums](/guide/s3#checksums).
- **`Adaptive` can sleep before a first try**, once a service has throttled.

## Logging

For spans and metrics of the calls, and for a layer that is told of each try, see
[Telemetry](/guide/telemetry), new in 1.4.0.

`aws.Call.Logged` writes one line for each call through `std.Log`:

<<< @/.vitepress/excerpts/call-logged.blood

A call that succeeds is logged at `info` with the message `aws call`, a call that fails at `warn` with
`aws call failed`. The fields are `service`, `operation`, `status`, `ms` and, for a failure, `code`.
For an answer that is read as it arrives, the line is written when the response has begun, and `ms`
is the time to that moment. A call whose body is [written piece by piece](/guide/streams#uploads),
or that [goes both ways](/guide/streams#duplex), does not go through `send`. It has a line for its
beginning, `aws call begun` with `service` and `operation`, or `aws call failed` when it could not
begin. What becomes of it afterwards is not logged.

`std.Log` is a service like any other, so the program decides where the lines go. This layer writes
them to standard error:

<<< @/../examples/guide.blood#log-layer{blood}

<<< @/../examples/guide.blood#wiring-logged{blood}

## Order

Among wrapping layers, the one written last is outermost. Whether `Logged` is written before or after
`Retry` decides whether every try is logged or the call as a whole:
[Wiring a program](/guide/wiring#order) shows both, with the tests that pin them down.

## Your own layer

A wrapping layer implements `send` and leaves the other operations of `aws.Call` to the layer
underneath with `..`: `token`, the two that read and close a response that is still open,
`streams`, which says whether one may be asked for, the four of an upload, `uploads`, `begin`,
`write` and `finish`, and the four more of a call that goes both ways, `begin_events`, `frame`,
`end` and `answer`. There is `presign` as well, and
a layer without the `..` [presigns nothing](/guide/s3#presigned): it fails as `NoPresigning`.
A layer without the `..` compiles all the same, since all but `send` and
`token` have bodies in `aws.Call`; every call through it is then
[answered whole](/guide/streams#whole-through-a-layer), every upload
[sent whole](/guide/streams#upload-layers), and a call that goes both ways
[fails](/guide/streams#duplex-layers), since it cannot be sent whole. This one reports every call to a service of your own:

<<< @/../examples/guide.blood#own-layer{blood}

What it is handed is an `aws.Request`: the call before it has a URL or a signature.

<!--@include: @/.vitepress/excerpts/request.md-->

Each field after `http2` has a
default. A layer that looks for [an error after a 200](#late-errors) in an answer reads
`late_errors`. A layer that makes a new request from the one it was given should carry the new
fields over: without `checksum_answers`, for one, `aws.Call.Live` does not check a whole answer
against the checksum it states.

A layer can change the request too. This one adds a header to every call, before it is signed:

<<< @/../examples/guide.blood#own-header{blood}

Neither of these two sees a call whose body is [written piece by piece](/guide/streams#uploads):
such a call goes through `begin`, not `send`, and the `..` passes it on untouched. A layer that is
to count uploads, or to put its header on them, gives `begin` as well, the way `aws.Call.Bearer`
does (<SourceLink path="aws/call.blood" />). The same holds for a call that
[goes both ways](/guide/streams#duplex), with `begin_events`.

Things a layer of this shape can do: count calls, measure them, trace them, refuse some operations in
a test environment, record requests, or cache answers that never change. Only a whole answer is one
to keep: a response that came back open (`stream` is not 0) belongs to the one caller that reads it
and closes it.

### What a layer cannot see

A wrapping layer of `aws.Call` sees a call after the client has encoded it: `req.body` is bytes, not
the request structure. To act on requests and answers as the structures they are, wrap the client's
own service instead. Such a layer names the operations it cares about and leaves the others to the
layer underneath with `..`. It is written after the client's `Live`:

<<< @/../examples/guide.blood#own-typed{blood}
