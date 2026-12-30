---
title: The Lambda runtime
description: The package aws.lambda_runtime, declaration by declaration - the RuntimeApi service and its layers, run, run_raw and start, response streaming, what a handler is given, the failure Lambda is told, the event structures and how they read null, the error codes and the environment it reads.
---

# The Lambda runtime: `aws.lambda_runtime`

*New in 1.3.0.* The package with which a Blood program is an AWS Lambda function.
[A Lambda function](/guide/lambda) is the guide; this page lists what the package declares, as
its sources declare it (<SourceLink path="aws/lambda_runtime" />). Everything on it is under
[the compatibility promise](/project/compatibility#covered), and is in
<SourceLink path="api/surface.txt" />.

It is run under the emulator of the Lambda Runtime API that AWS publishes on every push. On AWS
Lambda itself a function, response streaming, an external extension and one event of the
Telemetry API ran in the proof of 1.7.0, and the rest of this page did not: see
[the guide](/guide/lambda).

```blood
Dep { name: "aws.lambda_runtime", caps: [.Clock, .Env, .Random, .Net, .Process] }
```

`.Net` is for the socket to the Runtime API. `.Process` is what Blood counts the signals of a
program under, and `RuntimeApi.Graceful` watches for SIGTERM; the package starts no program.

## The loop {#loop}

<<< @/.vitepress/excerpts/lambda-functions.blood

| Function | What it does |
|---|---|
| `run` | Serves invocations until the function is to end. Each event is read as `E`; the handler's answer is sent as JSON; a handler that fails, and an event that is no `E`, are reported as the failure of that invocation, and the loop goes on. So is an answer Lambda refuses with a status from 400 to 499, as `Function.ResponseSizeTooLarge` for a 413 and `ResponseRefused` otherwise. It fails only when the Runtime API does: a connection that breaks, a status from 500 on, a refusal of anything but an answer |
| `run_raw` | `run` for a handler that takes the bytes of the event and gives the bytes of the answer |
| `start` | Runs `body`, which is the whole function: what it sets up, then its `run`. A failure before the first invocation was asked for is told to Lambda as a failure to start. The failure is passed on either way |
| `endpoint` | Where the Runtime API is: `AWS_LAMBDA_RUNTIME_API`. Fails as `NoRuntimeApi` where it is not set. The layers read it as an address and a port (`127.0.0.1:9001`), which is what Lambda and its emulator set: a name (`localhost:9001`) is not resolved, and fails as `NoRuntimeApi` when the layer is provided |
| `Context.remaining` | The time left before the deadline of the invocation; nothing once it has passed |
| `Failure.of` | An `aws.Error` as Lambda is told it: its code as the type, `describe()` as the message |
| `Function.from_env` | What Lambda says of the function in the environment |
| `Invocation.of` | An invocation with that id and that event, for `RuntimeApi.Scripted` |

*New in 1.7.0:*

<<< @/.vitepress/excerpts/lambda-after.blood

| Function | What it does |
|---|---|
| `run_then` | `run`, and after each invocation `after`, with the `Context` of that invocation: once Lambda was given its answer or its failure, whichever it was, and before the next invocation is asked for. An `after` that fails ends the loop with its failure |
| `run_raw_then` | The same for `run_raw` |

On Lambda `after` has its time when the function is [an internal extension of
itself](#internal-extension). [The guide](/guide/lambda#after) goes through it.

A handler answers with a `Result`: a closure cannot name the failure it fails with, so
`{ event, ctx => try handle(event, ctx) }` is how a function that `fails { aws.Error }` becomes
one.

*New in 1.4.0.* An event that `run` does not read as `E` as it stands is read again without the
member the reading stopped at, when that member is a `null`. AWS says `null` for what an event
has none of, and a structure whose member is a plain text, list or map reads no `null` there.
`run_streaming` reads its events the same way. Exactly:

- `std.json` says where a reading stopped (`std.json.Bad.at`). When that is the `null` of a
  member of an object, the member is left out and the event is read again; what the structure
  reads a missing member as, it then reads the `null` as.
- With it goes the member of the same name at the same place in the other items of every list
  the place is in (`Records[*].attributes`), where it is `null` too. The items of a list are
  of one type, so those would stop the next reading. Nothing else is left out: not the same key
  at another depth, not another key of the same object, not a member beside the list.
- So a `null` that a member reads is never taken away: a `std.json.Value` keeps the `null`s it
  has at every depth, an `Option<T>` is nothing, and the values of a `Map<str, Option<T>>`
  stay, whatever else in the event was `null`. A `null` in a list stays too, and is refused
  where the items read none.
- A `null` value of a plain map (`Map<str, str>`) is a member like another: its key is left
  out. Each such key is a place of its own.
- An object that names the member to leave out more than once is not read: taking the `null`
  away would hide a key that stands twice, which no reading takes.
- The event is read again for each place that stops a reading, at most 64 times after the
  first. Each reading copies the event once. An event with more such places is `InvalidEvent`,
  with what the first reading said.
- *From 1.7.1*, a whole number that is written with a fraction or an exponent (`1.0`,
  `1.58E12`) where the structure has an integer stops a reading the same way, and is written
  plainly (`1`, `1580000000000`) for the next one, with the numbers at the same place in the
  other items of a list, and each number of a list that is the member. `std.json` reads no
  such number as an integer, and some senders write a time in milliseconds or a size so:
  `HttpRequestContext.time_epoch` and `S3Object.size` are such members. Only a number whose
  value is whole, digit for digit: `1.5` is refused as it was, and so is a number in a text.
  It counts as a place among the 64.
- An event that is no `E` once it was read again fails as `InvalidEvent` with what the last
  reading said, *from 1.7.1*: the member by its name, and a byte that the message says is one
  of the event as it was read again, which is shorter than the event that came. Until 1.7.0
  the failure was what the first reading said, the `null` that had been dealt with. An event
  that stops its first reading at something else fails as before, with the byte of the event.

An event that is read as it stands is not touched.

## Response streaming {#streaming}

*New in 1.4.0.* An answer the function sends as it makes it.

<<< @/.vitepress/excerpts/lambda-streaming.blood

| Declaration | What it does |
|---|---|
| `run_streaming` | `run` for a handler that is given a `ResponseStream` and writes its answer to it. When the handler returns, the stream ends. An event that is no `E` is reported as `InvalidEvent`. A handler that fails before it wrote a byte has failed its invocation, as one of `run`. One that fails after its first byte ends a stream that is already the answer: the failure goes out in the trailers of the request. An answer Lambda refuses with a status from 400 to 499, at the end of the stream or while it is written, is reported as the failure of its invocation, as `Function.ResponseSizeTooLarge` for a 413 and `ResponseRefused` otherwise. The loop goes on after each. It fails when the Runtime API does, and when a `write` failed for another reason than such a refusal, whatever the handler made of that failure |
| `run_streaming_raw` | `run_streaming` for a handler that takes the bytes of the event |
| `ResponseStream.write`, `write_text` | Sends the next bytes of the answer. The first call with at least one byte begins the answer; a call with no bytes sends nothing and begins nothing. It fails when the Runtime API does, and every call after that fails the same way: as `RuntimeApiRefused` with the status Lambda gave where Lambda took no more of the stream (413), which is the failure of the invocation and not of the loop |
| `ResponseStream.set_content_type` | The content type of the stream; `application/octet-stream` when none is set. Not for an HTTP answer, whose content type is the `content-type` among the headers of its head. `InvalidInput` once bytes were written, for a text with a control character, and after `set_http_head` |
| `ResponseStream.set_http_head` | Makes the stream the answer to a function URL: the `StreamedHttpHead` goes out before the first byte, as JSON, with eight bytes of 0 after it, and the content type of the stream becomes `application/vnd.awslambda.http-integration-response`. The content type of the answer goes in `StreamedHttpHead.headers`. `InvalidInput` once bytes were written, and after `set_content_type` |
| `ResponseStream.written` | How many bytes the handler wrote so far, without the HTTP head |

A `ResponseStream` is made by `run_streaming` and by nothing else: its fields are private.

On the wire it is what Lambda's Runtime API takes from a runtime of its own, as AWS's runtimes
for [Node.js](https://github.com/aws/aws-lambda-nodejs-runtime-interface-client/blob/main/src/ResponseStream.js)
and for [Rust](https://github.com/awslabs/aws-lambda-rust-runtime/blob/main/lambda-runtime/src/requests.rs)
send it: `POST /2018-06-01/runtime/invocation/{id}/response` with
`Lambda-Runtime-Function-Response-Mode: streaming`, `Transfer-Encoding: chunked` and
`Trailer: Lambda-Runtime-Function-Error-Type, Lambda-Runtime-Function-Error-Body`; each `write`
is one chunk; a stream that failed ends with those two trailers, the second the base64 of
[the failure](#failure) as JSON. An answer Lambda refuses at the end of the stream with a status
from 400 to 499 is reported as the failure of its invocation, as `run` does for an answer.

Lambda may also answer before the stream is over and stop reading, as a server does for a
request that grew too large (413). The bytes of the next `write` are then not sent, or cannot
be. `Live` and `Graceful` read the answer that is waiting on the connection in their place,
before a `write` where it is there already and after one that could not be sent: a status from
400 to 499 is the refusal of that answer, reported as above, and since the connection is in the
middle of a request Lambda takes no more of, the report and everything after it go over a
connection opened anew. A status from 500 on, and a connection that broke with no answer to
read, end the loop. The same is done for an answer of `run` that could not be sent whole, and a
connection is also opened anew after an answer that says `Connection: close`, and, *from
1.7.1*, after an answer of HTTP/1.0 that does not say `Connection: keep-alive`.

The read after a `write` that could not be sent takes what the connection holds and waits for
nothing. On Linux, where a function runs, and on macOS that is the answer Lambda gave before it
closed. Windows drops what a connection had received when the other side resets it, so a test
there whose server answers and closes with the request unread sees the loop end with the
connection: such a server has to end its side, read on until the function closes, and close
then.

Nothing bounds how long a request takes to be written or its answer to come under
`RuntimeApi.Live` and `RuntimeApi.Graceful`, for a stream as for an answer sent whole.
*New in 1.4.0*, `RuntimeApi.Live.Bounded` and `RuntimeApi.Graceful.With` are the two with a
bound: [a Runtime API that stalls](#stall).

Lambda passes a stream on as it comes only to a caller that asked for one: a function URL whose
invoke mode is `RESPONSE_STREAM`, or `InvokeWithResponseStream`. That is set on the function, not
here. The emulator AWS publishes takes a streamed answer and hands it to its caller whole, the
HTTP head and the eight bytes of 0 included, and says nothing of the trailers;
[`check-lambda.sh`](/reference/scripts#check-lambda) runs that. On AWS Lambda, in the part
`lambda` of the [proof on AWS](/project/aws-proof#ran), a streamed answer came through
`InvokeWithResponseStream` and through a function URL.

## The Runtime API {#runtime-api}

<<< @/.vitepress/excerpts/lambda-service.blood

<<< @/.vitepress/excerpts/lambda-layers.blood

The three operations `stream_open`, `stream_write` and `stream_close`, new in 1.4.0, are what
[`run_streaming`](#streaming) calls. They are marked `Support.`, so they are
[outside the promise](/project/compatibility#not-covered): a program does not call them. Each
has a body, which fails as `NotProvided`, so a layer of `RuntimeApi` written for 1.3.0 still
compiles and serves `run`; one that wraps `RuntimeApi` passes them on by ending in `..`.

| Layer | What it is |
|---|---|
| `RuntimeApi.Live(endpoint)` | The Runtime API Lambda runs beside the function. One connection, opened when the layer is provided, which fails where nothing listens. `next` waits without a bound, and so does every other request. A SIGTERM ends the program on the spot |
| `RuntimeApi.Live.Bounded(endpoint, options)` | *New in 1.4.0.* `Live` that gives up a Runtime API that [stalls](#stall), after 30 seconds with `LiveOptions {}`. It needs `std.sys.Poll` beside `std.sys.Net` |
| `RuntimeApi.Graceful(endpoint)` | `Live` that watches for SIGTERM: `next` then answers that there is no further invocation, in the middle of its wait too. Where the system gives no watcher for the signal it is `Live`. Like `Live`, it waits without a bound for every request |
| `RuntimeApi.Graceful.With(endpoint, options)` | *New in 1.4.0.* `Graceful` that gives up a Runtime API that [stalls](#stall), after 30 seconds with `LiveOptions {}` |
| `RuntimeApi.Scripted(events)` | A Runtime API in memory, for tests. It hands out `events` in order, then says the function is to end, and keeps what it was told. It also provides `Recorded` |

### An internal extension {#internal-extension}

*New in 1.7.0.* `RuntimeApi.WithExtension(endpoint, name)` is a layer around the `RuntimeApi`
in scope, provided after `Live` or `Graceful` in the same `provide`. It needs `std.sys.Net`.

| When | What it does |
|---|---|
| It is provided | Opens a connection of its own to `endpoint` and sends `POST /2020-01-01/extension/register` with `Lambda-Extension-Name: NAME` and `{"events":["INVOKE"]}`. A refusal fails the layer, as `RuntimeApiRefused` with Lambda's status; a name that is empty, has a `/` or cannot go into a header fails as `InvalidInput` and nothing is sent. Where Lambda answers the registration with `Connection: close`, the connection is opened anew for what follows (*from 1.7.1*: on 1.7.0 the extension went on on the closed one, and the second `next` of the function failed) |
| `next` | Reads the answer to the extension's last `GET /2020-01-01/extension/event/next`, where one is awaited: the `INVOKE` event of the invocation before, which has to be an event of the Extensions API and is not handed over. Writes that request again, without waiting for its answer. Then calls `next` of the `RuntimeApi` around it |
| Every other operation | Passed on as it is |

Lambda takes a registration only before the function asks for its first invocation, so the
layer is provided before `start` and `run_then`, as [the guide](/guide/lambda#after) shows.
[AWS documents](https://docs.aws.amazon.com/lambda/latest/dg/runtimes-extensions-api.html) that
an internal extension may not register for `SHUTDOWN`; the layer never asks for it, and the
function hears of its end as it did, by SIGTERM under `Graceful`. Nothing bounds the read of
the extension's event in time: Lambda sends it with the invocation, which the function has
answered by then. A connection of the extension that breaks fails `next`, and `run_then` ends.

The live layers speak HTTP/1.1 over `std.sys.Net`, on one connection that is kept open, to the
version `2018-06-01` of the API (`aws.lambda_runtime.API_VERSION`). They read an answer with a
`Content-Length` and one that comes in chunks (`Transfer-Encoding: chunked`, as Lambda's emulator
sends an event of more than about 2 KB), and refuse one that has headers of more than 64 KiB or a
body of more than 32 MiB. The id of an invocation goes into the path of its answer: one that is not made
of letters, digits, `-` and `_` is refused as `InvalidInput`, and nothing is sent for it. A
request that fails is not sent again.

### A Runtime API that stalls {#stall}

*New in 1.4.0.* Without the option, nothing bounds a Runtime API that stalls: under
`RuntimeApi.Live` and `RuntimeApi.Graceful` the function waits, as in 1.3.0, until Lambda ends
the invocation. What the function says of an invocation is bounded in time under the two
layers that take `LiveOptions`, `RuntimeApi.Live.Bounded` and `RuntimeApi.Graceful.With`:

<<< @/.vitepress/excerpts/lambda-options.blood

| Layer | A Runtime API that stalls |
|---|---|
| `RuntimeApi.Live(endpoint)`, `RuntimeApi.Graceful(endpoint)` | Waited for, without a bound |
| `RuntimeApi.Live.Bounded(endpoint, LiveOptions {})`, `RuntimeApi.Graceful.With(endpoint, LiveOptions {})` | Given up after 30 seconds without a byte |
| The same with `LiveOptions { stall_timeout_ms: n }` | Given up after `n` milliseconds without a byte; 0 is no bound |

Under the two that bound:

| What | Bounded |
|---|---|
| An answer sent whole (`respond`), and the answer of the Runtime API to it | Yes |
| The report of a failure, of an invocation or to start (`report`, `init_failed`), and the answer to it | Yes |
| Each `write` of a streamed answer, its beginning and its end, and the answer to the stream | Yes |
| The wait for an invocation (`next`) | No: Lambda answers when there is one, and freezes the function until then |
| The handler | No: Lambda ends an invocation at its deadline |

The bound is the time without a byte, and not the time of the whole. A write waits only when
the connection takes no more, and each such wait may last `stall_timeout_ms`; so may each wait
for more of the answer. An answer Lambda takes slowly is sent for as long as Lambda takes some
of it. When a wait runs out, the call fails as `RuntimeApiTimeout`, the connection, which has a
request half written or an answer half read, is closed and another is opened, and `run` or
`run_streaming` ends with the failure, as for a connection that broke: the request is not sent
again. A `write` of a stream that fails so fails every `write` after it the same way.

*From 1.5.0*, when the wait of a write runs out, the layer first looks at what the Runtime API
has sent already, without waiting. An answer that refuses the request (a status of 400 or
more, as the 413 for an answer that is too large) is then the answer to the request: the
invocation fails with it, the connection is replaced, and the loop serves the next one. In
1.4.0 a Runtime API that refused an answer early and then neither read the rest nor closed the
connection ended the function as `RuntimeApiTimeout`. Lambda and its emulator close the
connection in that case, which was read in 1.4.0 already.

`LiveOptions {}` is 30 seconds, which is the value to start from. The Runtime API is a process on the same machine: it takes an answer
of 6 MB in milliseconds, and answers at once. It reads a long stream no faster than it passes it
on, which is why the bound is on a wait and not on a write. The deadline of the invocation
(`Context.deadline`) is not the bound: Lambda ends the invocation then whatever the function
does, so a wait that ends there ends nothing sooner.

The bound is asked for, and `Live` and `Graceful` do not have it, for two reasons. A minor
release does not change what a program on 1.3.0 does. And whether Lambda leaves a stream
without a byte for longer than 30 seconds, for a caller of a function URL that reads slowly,
no run on AWS Lambda has shown.

The wait is one on the system's poller, `std.sys.Poll.wait`, which is why the layers that
bound are layers that need `std.sys.Poll`. `RuntimeApi.Live` needs `std.sys.Net` alone, and
`std.sys.Net` has no wait with an end for a connection that is made; its `needs` are
[covered](/project/compatibility), so `Live.Bounded` is a layer of its own. Blood's
`with_timeout` ends a blocked `std.sys.Net.send` or `recv` as well, but takes
`std.tasks.Tasks`, which a program has to provide (`std.tasks.PoolTasks`, under the capability
`.Scheduler`): the poller asks nothing more of a function that provides `Graceful` already.

What a failure is, by its code:

| Failure | Kind | Code |
|---|---|---|
| Nothing listens at the endpoint, the connection breaks, Lambda closes it | `Transport` | `aws.error.CONNECTION_ERROR` |
| An answer that is no HTTP this package reads, or an invocation without an id | `Serialization` | `aws.error.MALFORMED_RESPONSE` |
| A status that is no success | `Service` | `RuntimeApiRefused`, with the status in `aws.Error.status` |
| The Runtime API takes no byte of what the function says of an invocation, or sends no byte of its answer to it, for as long as [the layer waits](#stall) | `Transport` | `RuntimeApiTimeout` (new in 1.4.0) |
| The endpoint is no address and port, or `AWS_LAMBDA_RUNTIME_API` is not set | `Config` | `NoRuntimeApi` |
| An id of an invocation that is no part of a path | `Config` | `aws.error.INVALID_INPUT` |

<<< @/.vitepress/excerpts/lambda-codes.blood

The values of these four are covered by the promise. `InvalidEvent` is also what the caller of
the function reads as `errorType`.

## What a handler is given {#context}

`aws.lambda_runtime.Context`, from the headers of the invocation:

<!--@include: @/.vitepress/excerpts/lambda-context.md-->

`aws.lambda_runtime.Function`, from the environment:

<!--@include: @/.vitepress/excerpts/lambda-function.md-->

## What Lambda is told of a failure {#failure}

<<< @/.vitepress/excerpts/lambda-failure.blood

It is posted with the content type `application/vnd.aws.lambda.error+json` and the header
`Lambda-Runtime-Function-Error-Type`, which carries `error_type` without what a header cannot
hold, or `Unhandled` when nothing is left of it.

## For tests {#tests}

<<< @/.vitepress/excerpts/lambda-scripted.blood

`Told.what` is `response`, `error` or `init-error`. A failure to start is recorded only before
the first invocation was asked for, as the live layers send it only then.

*New in 1.4.0.* A streamed answer is told once, when its stream ends, as `stream`: `body` is all
that was written, the HTTP head and its eight bytes of 0 included, `content_type` the content
type of the stream, and `failure` the failure of a stream that was cut, as JSON, or empty.

## Events {#events}

In `aws.lambda_runtime.events`. Every structure derives `std.Json` and `Default`, or implements
them; a member that is left out of an event is read as empty.

AWS publishes no model of these events, and its own runtimes do not declare them alike: a
member that [aws-lambda-go](https://github.com/aws/aws-lambda-go/tree/main/events) has as a text,
[aws-lambda-rust-runtime](https://github.com/awslabs/aws-lambda-rust-runtime/tree/main/lambda-events)
has as a text that may be missing or `null`. How a structure here reads what is not as expected
depends on when it was added:

| | A member that is `null` | A member of another type |
|---|---|---|
| The structures added in 1.4.0, and `S3Record` and `EventBridgeEvent` | Read as empty: `""`, 0, `false`, an empty list or map, nothing for an `Option` | A text that comes as a number or `true` is read as its text; a number that comes as a text or with a fraction is read as the number, and what is no number as 0; a list or a map that is something else is empty; a time of `S3Record` or `EventBridgeEvent` that is none is the start of the Unix epoch |
| The other structures of 1.3.0, which derive `std.Json` | Read as nothing where the member is an `Option`; refused where it is a plain text, number, list, map or structure. Under `run` and `run_streaming` the event is then [read again without the `null` members that stopped the reading](#loop), which reads it | Refused. *From 1.7.1*, under `run` and `run_streaming`, an integer that comes as a whole number with a fraction or an exponent (`1.0`, `1.58E12`) is [read again as that number](#loop); a blob that is no base64 (`SqsMessageAttribute.binary_value`) is still refused |

The second row cannot change in 1.x without the type of a field or the derived `std.Json`
changing, which [the promise](/project/compatibility#rules) does not allow. What every structure
still refuses is what is no JSON, and a member given twice.

An HTTP API of Amazon API Gateway with payload format 2.0, and a Lambda function URL:

<<< @/.vitepress/excerpts/lambda-events-http.blood

Amazon SQS:

<<< @/.vitepress/excerpts/lambda-events-sqs.blood

A notification of Amazon S3:

<<< @/.vitepress/excerpts/lambda-events-s3.blood

Amazon EventBridge:

<<< @/.vitepress/excerpts/lambda-events-eventbridge.blood

*New in 1.4.0*, each after the declarations and the samples of aws-lambda-go and of
aws-lambda-rust-runtime, held against the parser models of Powertools for AWS Lambda (Python and
TypeScript) and read from the templates of `sam local generate-event` as well. Where a field is not named as its member of the event is, its comment
gives the name.

A REST API of Amazon API Gateway (the Lambda proxy integration, payload format 1.0), and an HTTP
API set to that format. API Gateway says `null` for the headers, parameters, variables and body a
request has none of:

<<< @/.vitepress/excerpts/lambda-events-rest.blood

An Application Load Balancer whose target is the function:

<<< @/.vitepress/excerpts/lambda-events-alb.blood

Amazon SNS:

<<< @/.vitepress/excerpts/lambda-events-sns.blood

Amazon DynamoDB Streams. The attributes of an item are the JSON of DynamoDB (`{"S":"text"}`), as
`std.json.Value`: the package does not depend on the client of DynamoDB.

<<< @/.vitepress/excerpts/lambda-events-dynamodb.blood

Amazon Kinesis Data Streams. `data` is the bytes that were put, read from base64:

<<< @/.vitepress/excerpts/lambda-events-kinesis.blood

A job of Amazon S3 Batch Operations, in both of its schema versions: `1.0` names the bucket in
`s3BucketArn`, `2.0` in `s3Bucket`, and gives the job its `userArguments`:

<<< @/.vitepress/excerpts/lambda-events-s3-batch.blood

`SqsMessage.md5_of_message_attributes` is new in 1.4.0 as well.

### The events of 1.5.0 {#events-1-5-0}

*New in 1.5.0*, read as the structures of 1.4.0 are (the first row of the table above), and held
against the same declarations and samples; a comment by a field says where those differ.
[The guide](/guide/lambda#more-events) says what is particular to each.

The triggers of an Amazon Cognito user pool. A trigger is answered with its own event: the
handler sets `response` and returns the event. The three whose answer has no member are written
with `"response":{}`:

<<< @/.vitepress/excerpts/lambda-events-cognito.blood

The pre token generation trigger: version 1, and versions 2 and 3 in one structure. In an
answer, what is nothing is left out, which keeps what the user has:

<<< @/.vitepress/excerpts/lambda-events-cognito-tokens.blood

The other triggers (define, create and verify auth challenge, migrate user, the custom e-mail
and SMS senders, inbound federation) were read as `std.json.Value` in 1.5.0, and have structures
since 1.6.0: [below](#events-1-6-0).

A subscription filter of Amazon CloudWatch Logs. `decode` fails as `InvalidEvent` for a `data`
that is no base64 of a gzip of the JSON of log events, and for one that unpacks to more than
its bound:

<<< @/.vitepress/excerpts/lambda-events-logs.blood

Apache Kafka, from Amazon MSK (`eventSource` is `aws:kafka`) and from a self-managed cluster
(`SelfManagedKafka`). Lambda sends a key and a value as base64. One that is no base64 is read
as the bytes of the text it came as, so the record, and the batch it is in, still reach the
handler; a handler that has to tell the two apart reads the event as `std.json.Value`:

<<< @/.vitepress/excerpts/lambda-events-kafka.blood

An e-mail Amazon SES received:

<<< @/.vitepress/excerpts/lambda-events-ses.blood

A custom resource of AWS CloudFormation. The answer is not what the handler returns: the
function sends it, as JSON, in an HTTP PUT to `response_url`, with an HTTP client of its own:

<<< @/.vitepress/excerpts/lambda-events-cloudformation.blood

A transformation of Amazon Data Firehose. `data` is the bytes of a record, read from base64
and written as base64. Data that is no base64 is read as the bytes of the text it came as, as
for Kafka, so the batch is read and that record can be answered with `ProcessingFailed`:

<<< @/.vitepress/excerpts/lambda-events-firehose.blood

A rotation of AWS Secrets Manager:

<<< @/.vitepress/excerpts/lambda-events-secrets.blood

A notification of Amazon SNS that came through a queue of Amazon SQS, for a subscription
without raw message delivery. It fails as `InvalidEvent` for a body that is no JSON object:

<<< @/.vitepress/excerpts/lambda-events-sqs-sns.blood

Three sources have no structure of their own. A Lambda function URL sends an
`ApiGatewayV2HttpRequest`, with no route key and no stage, and what it says of an IAM caller
under `iam` in `request_context.authorizer`. A rule of EventBridge on a schedule and a schedule
of EventBridge Scheduler with its default input send an `EventBridgeEvent`, whose `detail` is
`{}` from the first and the text `"{}"` from the second. The samples of all three are among the
tests.

### The events of 1.6.0 {#events-1-6-0}

*New in 1.6.0*, read as the structures before them are, and held against the samples named with
each. [The guide](/guide/lambda#events-1-6-0) says what is particular to each.

The three triggers of a custom authentication flow of an Amazon Cognito user pool
([define](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-lambda-define-auth-challenge.html),
[create](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-lambda-create-auth-challenge.html) and
[verify auth challenge](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-lambda-verify-auth-challenge-response.html)),
answered with their own event as the triggers of 1.5.0 are. Samples: aws-lambda-go, and
aws-lambda-rust-runtime for the answers with `null`:

<<< @/.vitepress/excerpts/lambda-events-cognito-challenge.blood

The [migrate user](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-lambda-migrate-user.html)
trigger, the custom [e-mail](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-lambda-custom-email-sender.html)
and [SMS](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-lambda-custom-sms-sender.html) sender
triggers, which send one event and are told apart by `trigger_source`, and the
[inbound federation](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-lambda-inbound-federation.html)
trigger. Samples: aws-lambda-go, aws-lambda-rust-runtime, and Powertools for AWS Lambda (Python)
for the custom senders. With these, every trigger of a user pool that AWS's guide lists has a
structure:

<<< @/.vitepress/excerpts/lambda-events-cognito-more.blood

[Amazon MQ](https://docs.aws.amazon.com/lambda/latest/dg/with-mq.html), for a broker of ActiveMQ and for one of
RabbitMQ. `data` is the bytes of a message, read from base64 and written as base64; data that is
no base64 is read as the bytes of the text it came as, as for Kafka. `correlation_id` of an
ActiveMQ message is read from `correlationId`, as AWS's page writes it, and from
`correlationID`, as aws-lambda-go does. A header of RabbitMQ is kept as it came, and
`header_text` reads one as a text. Samples: the two of AWS's page, aws-lambda-go,
aws-lambda-rust-runtime and Powertools for AWS Lambda (Python):

<<< @/.vitepress/excerpts/lambda-events-mq.blood

A change stream of [Amazon DocumentDB](https://docs.aws.amazon.com/lambda/latest/dg/with-documentdb.html). A document, a
key and a resume token are `std.json.Value`, in MongoDB's Extended JSON. AWS documents one
sample, an insert; the members beyond it are those aws-lambda-rust-runtime declares, whose
fixtures are the other samples (update, replace, delete, drop, rename, dropDatabase,
invalidate). aws-lambda-go has no structure for this source:

<<< @/.vitepress/excerpts/lambda-events-documentdb.blood

AWS IoT Core: the request and the answer of a
[custom authorizer](https://docs.aws.amazon.com/iot/latest/developerguide/custom-auth-lambda.html), with the client
certificate where the authorizer is used [with X.509
certificates](https://docs.aws.amazon.com/iot/latest/developerguide/custom-auth-509cert.html), and of a
[pre-provisioning hook](https://docs.aws.amazon.com/iot/latest/developerguide/pre-provisioning-hook.html). A policy
document of an answer is `std.json.Value`: the policy as a JSON object. Samples: aws-lambda-go,
and the request of AWS's page on X.509 certificates:

<<< @/.vitepress/excerpts/lambda-events-iot.blood

A [rule of AWS IoT with a Lambda action](https://docs.aws.amazon.com/iot/latest/developerguide/lambda-rule-action.html)
has no structure, and can have none: the event is the MQTT message as the SQL statement of the
rule selects it. It is read as a structure of yours, or as `std.json.Value`.

Amazon Lex, AWS Config, CodeCommit, CodePipeline and the rest have no structure here.

## Extensions {#extensions}

*New in 1.5.0.* The Lambda Extensions API, version `2020-01-01`
(`aws.lambda_runtime.EXTENSIONS_API_VERSION`), for an external extension: a program of its own
that Lambda starts beside a function. [The guide](/guide/lambda#extensions) goes through one.

<<< @/.vitepress/excerpts/lambda-extension-service.blood

<<< @/.vitepress/excerpts/lambda-extension-functions.blood

<<< @/.vitepress/excerpts/lambda-extension-types.blood

<<< @/.vitepress/excerpts/lambda-extension-layers.blood

| Operation | What `ExtensionsApi.Live` sends | Lambda's answer |
|---|---|---|
| `register` | `POST /2020-01-01/extension/register`, with `Lambda-Extension-Name` and `Lambda-Extension-Accept-Feature: accountId`, and `{"events":[...]}` | 200, with the id of the extension in `Lambda-Extension-Identifier`, and the name, the version and the handler of the function; the account, where Lambda gives it |
| `next` | `GET /2020-01-01/extension/event/next`, with the id | 200, with the event, when there is one: the wait has no bound |
| `init_failed` | `POST /2020-01-01/extension/init/error`, with the id, `Lambda-Extension-Function-Error-Type` and the failure as JSON | 202 |
| `exit_failed` | `POST /2020-01-01/extension/exit/error`, the same way | 202 |

`ExtensionsApi.Live(endpoint, name)` opens one connection when it is provided, to the address
`aws.lambda_runtime.endpoint()` reads from `AWS_LAMBDA_RUNTIME_API`, and speaks HTTP/1.1 on it
as the live layers of `RuntimeApi` do. `name` is the file name of the program in `extensions/`,
which `extension_name()` gives: an empty one, and one with a `/` or a character a header cannot
hold, is refused as `aws.error.INVALID_INPUT` before anything is sent. So are a second
`register`, and a `next` or a failure before `register`. Nothing here is bounded in time: an
extension waits for its next event for as long as the function is not invoked.

| Failure | Kind | Code |
|---|---|---|
| Lambda refuses the registration (403 for a name it does not know, or for events it does not give), or any other request | `Service` | `RuntimeApiRefused`, with the status in `aws.Error.status` |
| A registration that is answered without an id, or an event that is no JSON or has no `eventType` | `Serialization` | `aws.error.MALFORMED_RESPONSE` |
| Nothing listens at the endpoint, or the connection breaks | `Transport` | `aws.error.CONNECTION_ERROR` |

An event is read leniently: `deadlineMs` as a number or as a text, the trace header from
`tracing.value`, and a member Lambda adds is skipped. `ExtensionEvent.event_type` is `INVOKE` or
`SHUTDOWN`; `shutdown_reason` is `SPINDOWN`, `TIMEOUT` or `FAILURE`, as AWS documents them.

`start_extension` tells Lambda of a failure of its body with both `init_failed` and
`exit_failed`, and the layer sends the one that applies: the first before `next` was called, the
second after. `ExtensionsApi.Scripted(registration, events)` answers `register` with
`registration`, hands out `events` in order, then says there is no further event, and records
what it was told: `Told.what` is `register`, with the events asked for as `body`, `init-error`
or `exit-error`.

`ExtensionsApi` is for an external extension. A function that registers from inside its own
process, to have time after its answer, uses
[`RuntimeApi.WithExtension`](#internal-extension), new in 1.7.0, which hands over no event.

### Telemetry {#telemetry}

*New in 1.6.0.* The [Lambda Telemetry API](https://docs.aws.amazon.com/lambda/latest/dg/telemetry-api.html), version
`2022-07-01`, and the [Logs API](https://docs.aws.amazon.com/lambda/latest/dg/runtimes-logs-api.html) it supersedes,
version `2020-08-15`. [The guide](/guide/lambda#telemetry) goes through an extension that uses
it.

<<< @/.vitepress/excerpts/lambda-telemetry-service.blood

<<< @/.vitepress/excerpts/lambda-telemetry-subscription.blood

<<< @/.vitepress/excerpts/lambda-telemetry-layers.blood

`TelemetryApi.Live(endpoint, name, options)` gives `ExtensionsApi` and `TelemetryApi` together,
and is provided in place of `ExtensionsApi.Live`: the one task of an extension waits for its
next event and for what Lambda sends in the same wait, on the system's poller (`std.sys.Poll`).
When it is provided it connects to the Runtime API and listens on `options.port`, on every
address of the machine.

| Operation | What `TelemetryApi.Live` does | Lambda's answer |
|---|---|---|
| `subscribe` | `PUT /2022-07-01/telemetry`, with the id of the extension and `{"schemaVersion":...,"types":[...],"buffering":{...},"destination":{"protocol":"HTTP","URI":"http://sandbox.localdomain:PORT"}}` | 200 and `OK`: `delivers` is true. 202 from a local testing environment, as [AWS documents](https://docs.aws.amazon.com/lambda/latest/dg/telemetry-api-reference.html) it: `delivers` is false |
| `subscribe_logs` | `PUT /2020-08-15/logs`, the same way, with the schema `2021-03-18` where none is named | The same |
| `receive(wait_ms)` | Takes the deliveries that wait on the listener; with `wait_ms` above 0, waits that long at most for one that is taken, and after one, for as long as another follows within a tenth of a second. A connection that brings no delivery does not end the wait. Gives the events taken since the last call, and empties the queue | |
| `ExtensionsApi.next` | `GET /2020-01-01/extension/event/next`, and takes the deliveries that come while Lambda has no event | 200, with the event |

A member of `TelemetryBuffering` that is 0 is left out, and Lambda uses its default; the ranges
are Lambda's to check ([AWS documents](https://docs.aws.amazon.com/lambda/latest/dg/telemetry-api-reference.html)
1,000 to 10,000 items, 262,144 to 1,048,576 bytes, 25 to 30,000 ms). A subscription that names no
type fails as `aws.error.INVALID_INPUT` before anything is sent, as does one before `register`.
Lambda's refusal (400 for a subscription it does not accept) is `RuntimeApiRefused`, with the
status in `aws.Error.status` and what Lambda said in the message.

`options.port` is 0 for a port the system chooses, or a port of yours; 9001 is refused, since
[Lambda reserves it](https://docs.aws.amazon.com/lambda/latest/dg/telemetry-api.html). Beside the network and
the poller the layer reads the monotonic clock (`std.sys.Clock`), for the times below.

A delivery is an HTTP `POST` with a JSON list, with a `Content-Length` or in chunks. Each is
answered on a connection that is then closed (`Connection: close`). One request is read from a
connection: a second one written behind it is not read and not answered.

| A delivery | The answer | What becomes of it |
|---|---|---|
| A JSON list of events | 200 | Its events are kept for `receive`, in order |
| A body that is one object, or no JSON | 200 | Kept: one event, with no type and the text as its record where it is no JSON |
| Any, when the queue has no room for it | 503 | Not kept |
| One that is not whole 5 seconds after its connection was taken, head and body together | 408 | Not kept |
| A method other than `POST` and `PUT`, a head that is no HTTP or whose lines end with a line feed alone, two `Content-Length` that differ, a body of more than 8 MiB, or one that alone is more than the queue holds | 400 | Not kept |

**What Lambda does after an answer that is not 200 is Lambda's.** [AWS
documents](https://docs.aws.amazon.com/lambda/latest/dg/telemetry-api.html) that "Lambda retries to send telemetry
(with backoff) in the absence of a listener, or if the POST request encounters an error", and
not which answers count as an error. So a batch answered 503 or 408 is expected to come again;
this package has not seen Lambda do it: of Lambda's own deliveries it has read
[`platform.report` in the proof on AWS, and nothing else](/guide/lambda#telemetry). A body that is too long is not read before it is answered: a
sender that is still writing it may see its connection closed and not the 400.

**The queue is bounded by memory, not by a number of events.** It holds 16 MiB, counted as the
bytes of the deliveries kept and 96 bytes more for each value in them (an event, a member of a
record, an element of a list), and the room is asked for before a body is read as JSON. That is
sixteen times the largest `maxBytes` a subscription can ask for, and an eighth of the 128 MB that
are [the least memory of a function](https://docs.aws.amazon.com/lambda/latest/dg/configuration-memory.html). A
megabyte of log lines of a kilobyte each counts as about 1.4 MiB, so the queue holds some ten
such deliveries; a megabyte of nothing but small numbers counts as more than the whole queue,
and is refused with 400.

**`receive` is what empties the queue.** An extension that registers for `SHUTDOWN` alone waits
in `next` for as long as the environment lives: it takes deliveries all that time and hands
none over, its queue fills, and what comes after that is answered 503. An extension that takes
telemetry registers for `INVOKE` as well (`ExtensionEvents {}` does), so that it has an event
after which to call `receive`.

**No connection holds an event back.** While `next` waits, a connection that says nothing has
its 5 seconds, and the deliveries behind it wait with it. Once the event of the Extensions API
is there, the connections that wait have a tenth of a second together, which is ample for what
Lambda sent whole, and what is not whole by then is answered 408; `receive(0)` gives them the
same. Sixteen connections at most are served before the Extensions API is looked at again. A
listener that fails to hand over a connection, as in a process that has no file descriptor
left, is left alone for a tenth of a second and asked again.

<<< @/.vitepress/excerpts/lambda-telemetry-event.blood

<<< @/.vitepress/excerpts/lambda-telemetry-records.blood

An event is read leniently. `event_type` is the type as Lambda wrote it and `record` what came
with it, so an event of a type AWS adds is handed over as it is. Each function that reads a
record gives nothing for an event of another type, and reads a member that is left out or of
another type as empty or 0. They cover the types of [AWS's schema
reference](https://docs.aws.amazon.com/lambda/latest/dg/telemetry-schema-reference.html) and those of the Logs API:

| `event_type` | Read by | The record |
|---|---|---|
| `platform.initStart`, `platform.restoreStart` | `init_start`, `restore_start` | `TelemetryInitStart` |
| `platform.initRuntimeDone`, `platform.initReport`, `platform.restoreRuntimeDone`, `platform.restoreReport` | `init_runtime_done`, `init_report`, `restore_runtime_done`, `restore_report` | `TelemetryPhase` |
| `platform.start`, `platform.runtimeDone`, `platform.report`; `platform.end` of the Logs API | `start`, `runtime_done`, `report`, `end` | `TelemetryInvocation` |
| `platform.extension` | `extension_state` | `TelemetryExtensionState` |
| `platform.telemetrySubscription`; `platform.logsSubscription` of the Logs API | `subscription_state` | `TelemetrySubscriptionState` |
| `platform.logsDropped` | `logs_dropped` | `TelemetryDropped` |
| `function`, `extension`; `platform.fault` of the Logs API | `log_line` | The text, or the JSON of a line of a function whose log format is JSON |

### Telemetry over TCP {#telemetry-tcp}

*New in 1.7.0.* `TelemetryOptions.protocol` is `.Http` unless it is set; with `.Tcp` the
subscription names a port and no address, and Lambda writes its events on one connection to
it, each as one line of JSON.

<<< @/.vitepress/excerpts/lambda-telemetry-protocol.blood

| | Over HTTP | Over TCP |
|---|---|---|
| The destination in the subscription | `{"protocol":"HTTP","URI":"http://HOST:PORT"}` | `{"protocol":"TCP","port":PORT}`; `options.host` is not sent |
| `TelemetrySubscribed.destination` | `http://HOST:PORT` | `tcp://localhost:PORT`, which is this package's way to write it and nothing Lambda says |
| `options.port` | 0, or any port but 9001 | 0, or a port from 1025 on but 9001: a lower one fails as `InvalidInput` when the layer is provided |
| What Lambda sends | A `POST` with a JSON list for each batch, each on a connection of its own | Lines of JSON, one event a line, on a connection that stays open |
| What the extension answers | 200, 503, 408 or 400 | Nothing: there is no answer on a stream |

Where this comes from: [AWS's page on the Telemetry
API](https://docs.aws.amazon.com/lambda/latest/dg/telemetry-api.html) names the protocol and
the format, "Lambda delivers telemetry to a TCP port in Newline delimited JSON (NDJSON)
format", and [its reference](https://docs.aws.amazon.com/lambda/latest/dg/telemetry-api-reference.html)
lists `"TCP"` beside `"HTTP"` and shows a destination for `HTTP` only. The destination with a
port is what the [schema AWS publishes for the request of the Logs
API](https://docs.aws.amazon.com/lambda/latest/dg/samples/logs-api-request.zip) declares for
TCP, with `port` from 1025 to 65535, and what [AWS's
emulator](https://github.com/aws/aws-lambda-runtime-interface-emulator) reads for the
Telemetry API in the part of its source that serves it
(`internal/lambda-managed-instances/aws-lambda-rie/internal/telemetry`), which also dials
`127.0.0.1:PORT` once and writes each event followed by a line feed. The released emulator
(1.38) does not serve the Telemetry API, so none of this has run against it.

What bounds a stream:

| | The bound |
|---|---|
| A line | 1,048,576 bytes, the most Lambda buffers (`maxBytes`), exactly: a line of that many bytes is an event, and one of a byte more is not, however the reads cut it. A longer one is dropped up to its line feed, and the line after it is read as an event again. Of a line that never ends, no more than that and one read of 65,536 bytes is kept at a time |
| A line that is empty, or ends in a carriage return and a line feed | Passed over; read without the carriage return |
| A line that is no JSON, or one object | Kept as one event, as a delivery over HTTP is |
| The queue | The same 16 MiB, counted the same way. A line it has no room for stays in its stream, and the stream is not read until `receive` made room, so Lambda finds the connection full: that is the one thing a stream can say. A line that alone is more than the queue ever holds is dropped |
| Streams | Four are read at a time. A fifth connection is taken, and one of the four is closed for it: one that never brought an event before one that did, one without lines that wait for room in the queue before one with, and among those the one that said nothing for the longest (whose last bytes, or without any whose coming, is the furthest back). Connections that are held open and say nothing therefore cannot keep Lambda's out; a stream of Lambda that has brought no event yet is not told from them |
| A stream that says nothing | Kept open, for as long as its other side keeps it: Lambda writes when it has events. It holds nothing back and costs one file descriptor |
| Bytes that are no whole line | Never end a wait, of `next` or of `receive(wait_ms)`. `receive` waits for a whole line as it waits for a delivery, and after one, for as long as another follows within a tenth of a second |
| When the event of the Extensions API is there | The streams are read for a tenth of a second at most before it is handed over, as the connections of deliveries are |
| What stands behind the last line feed when a stream ends | Dropped: it is no event. Whole lines of that stream that wait for room in the queue are kept, and taken once there is room |

**Nothing is acknowledged.** A line this layer drops is gone, and Lambda is not told; an
extension that ends with lines in its queue has lost them. That is the protocol, and why AWS
recommends HTTP.

`TelemetryApi.Scripted(batches)` hands out one batch for each `receive`, whatever the wait asked
for, answers a subscription as Lambda answers one it takes, and records it:
`TelemetryRecorded.subscriptions()` gives each as a `Told` whose `what` is `subscribe` or
`subscribe-logs` and whose `body` is the subscription as JSON.

What is not there: a delivery over anything but the one listener of the layer, and both
protocols at once. Lambda's emulator takes a subscription and sends nothing, so the reading of
a delivery, and of a stream, is tested against a server of the tests alone
([limits](/project/limits#not-verified)).

## The environment {#environment}

[Environment variables](/reference/environment#lambda) lists what the package reads. It sets
nothing.
