---
title: The Lambda runtime
description: The package aws.lambda_runtime, declaration by declaration - the RuntimeApi service and its three layers, run, run_raw and start, what a handler is given, the failure Lambda is told, the event structures, the error codes and the environment it reads.
---

# The Lambda runtime: `aws.lambda_runtime`

*New in 1.3.0.* The package with which a Blood program is an AWS Lambda function.
[A Lambda function](/guide/lambda) is the guide; this page lists what the package declares, as
its sources declare it (<SourceLink path="aws/lambda_runtime" />). Everything on it is under
[the compatibility promise](/project/compatibility#covered), and is in
<SourceLink path="api/surface.txt" />.

It has been run under the emulator of the Lambda Runtime API that AWS publishes, and never on
AWS Lambda: see [the guide](/guide/lambda).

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
| `endpoint` | Where the Runtime API is: `AWS_LAMBDA_RUNTIME_API`. Fails as `NoRuntimeApi` where it is not set |
| `Context.remaining` | The time left before the deadline of the invocation; nothing once it has passed |
| `Failure.of` | An `aws.Error` as Lambda is told it: its code as the type, `describe()` as the message |
| `Function.from_env` | What Lambda says of the function in the environment |
| `Invocation.of` | An invocation with that id and that event, for `RuntimeApi.Scripted` |

A handler answers with a `Result`: a closure cannot name the failure it fails with, so
`{ event, ctx => try handle(event, ctx) }` is how a function that `fails { aws.Error }` becomes
one.

## The Runtime API {#runtime-api}

<<< @/.vitepress/excerpts/lambda-service.blood

<<< @/.vitepress/excerpts/lambda-layers.blood

| Layer | What it is |
|---|---|
| `RuntimeApi.Live(endpoint)` | The Runtime API Lambda runs beside the function. One connection, opened when the layer is provided, which fails where nothing listens. `next` waits without a bound. A SIGTERM ends the program on the spot |
| `RuntimeApi.Graceful(endpoint)` | `Live` that watches for SIGTERM: `next` then answers that there is no further invocation, in the middle of its wait too. Where the system gives no watcher for the signal it is `Live` |
| `RuntimeApi.Scripted(events)` | A Runtime API in memory, for tests. It hands out `events` in order, then says the function is to end, and keeps what it was told. It also provides `Recorded` |

The live layers speak HTTP/1.1 over `std.sys.Net`, on one connection that is kept open, to the
version `2018-06-01` of the API (`aws.lambda_runtime.API_VERSION`). They read an answer with a
`Content-Length` and one that comes in chunks (`Transfer-Encoding: chunked`, as Lambda's emulator
sends an event of more than about 2 KB), and refuse one that has headers of more than 64 KiB or a
body of more than 32 MiB. The id of an invocation goes into the path of its answer: one that is not made
of letters, digits, `-` and `_` is refused as `InvalidInput`, and nothing is sent for it. A
request that fails is not sent again.

What a failure is, by its code:

| Failure | Kind | Code |
|---|---|---|
| Nothing listens at the endpoint, the connection breaks, Lambda closes it | `Transport` | `aws.error.CONNECTION_ERROR` |
| An answer that is no HTTP this package reads, or an invocation without an id | `Serialization` | `aws.error.MALFORMED_RESPONSE` |
| A status that is no success | `Service` | `RuntimeApiRefused`, with the status in `aws.Error.status` |
| The endpoint is no address and port, or `AWS_LAMBDA_RUNTIME_API` is not set | `Config` | `NoRuntimeApi` |
| An id of an invocation that is no part of a path | `Config` | `aws.error.INVALID_INPUT` |

<<< @/.vitepress/excerpts/lambda-codes.blood

The values of these three are covered by the promise. `InvalidEvent` is also what the caller of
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

## Events {#events}

In `aws.lambda_runtime.events`. Every structure derives `std.Json` and `Default`, or implements
them; a member that is left out of an event is read as empty.

An HTTP API of Amazon API Gateway with payload format 2.0, and a Lambda function URL:

<<< @/.vitepress/excerpts/lambda-events-http.blood

Amazon SQS:

<<< @/.vitepress/excerpts/lambda-events-sqs.blood

A notification of Amazon S3:

<<< @/.vitepress/excerpts/lambda-events-s3.blood

Amazon EventBridge:

<<< @/.vitepress/excerpts/lambda-events-eventbridge.blood

## The environment {#environment}

[Environment variables](/reference/environment#lambda) lists what the package reads. It sets
nothing.
