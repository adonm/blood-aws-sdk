---
title: "Telemetry: traces and metrics"
description: Observing the calls of a program - the aws.Telemetry hook of the runtime, W3C trace context and X-Ray headers on the requests, OpenTelemetry spans with aws.otel, Prometheus metrics with aws.metrics, the trace of a Lambda invocation, and what none of it has met.
---

# Telemetry: traces and metrics

*New in 1.4.0.* A program can be told of every call it makes and of every try of each call, can
have its requests carry the trace they belong to, and can have both recorded as OpenTelemetry
spans and as metrics. There are three parts, and a program takes as many as it wants:

| Part | Where | What it is |
|---|---|---|
| [The hook](#hook) | `aws`, the runtime | The service `aws.Telemetry`, and two layers that tell it of the calls and of the tries. It knows nothing of OpenTelemetry |
| [Trace propagation](#propagation) | `aws`, the runtime | `aws.TraceParent` and the layer `aws.Call.Traced`: `traceparent`, `tracestate` and `X-Amzn-Trace-Id` on the requests |
| [Spans](#otel) | `aws.otel`, a package of its own | `aws.Telemetry` written on Blood's `otel` package: one CLIENT span for each call |
| [Metrics](#metrics) | `aws.metrics`, a package of its own | `aws.Telemetry` written on Blood's `metrics` package: a histogram and two counters |

A program that provides none of the layers of this page is the program it was in 1.3.0: nothing
is recorded and nothing is added to a request. No generated client changes, and a client written
by the generator of 1.0.0 is observed like one of today: the layers stand around `aws.Call`, which
every client sends through.

::: warning No collector, no X-Ray, no AWS
The spans of this page have been sent to no OpenTelemetry Collector and to no tracing backend, and
no AWS service has read a header this page puts on a request: the project has no AWS account
([Not verified](/project/limits#telemetry)). What was run: the tests, which are offline; and
[the program of this page](#example) against two local stand-ins written for the occasion, one
that answers as SQS and one that takes what is posted to `/v1/traces`. What the spans hold was
compared by reading with the OTLP protocol and with the semantic conventions.
:::

## The hook {#hook}

<<< @/.vitepress/excerpts/telemetry-service.blood

Every operation has a body that does nothing, so a layer writes the ones it wants, and
`aws.Telemetry.Off` is the layer that writes none: for a program that provides the layers below
whatever its settings, and turns the recording off in some. Two layers of `aws.Call` tell the
service; the third is [trace propagation](#propagation):

<<< @/.vitepress/excerpts/telemetry-layers.blood

The two go around the retry layer:

```blood
provide {
    aws.crt.Native,
    aws.crt.Live(aws.crt.Options.from_env()),
    aws.Call.Live(config),
    aws.Call.Observed.Attempts,          // under the retry layer: tells each try
    aws.Call.Retry(aws.RetryPolicy {}),
    MyTelemetry,                         // your layer of aws.Telemetry, or aws.otel.Tracing
    aws.Call.Observed(config),           // above the retry layer: tells each call
    aws.sqs.Sqs.Live,
} { ... }
```

`aws.Call.Observed` is what makes a call a call: above the retry layer it sees one `send` however
often the request is tried, and it is where the time of the whole call is taken, pauses included.
`aws.Call.Observed.Attempts` is optional. Without it the calls are told and the tries are not.
Without a retry layer above it, every call has one try.

What a layer is told at the start of a call, and of a try:

<!--@include: @/.vitepress/excerpts/telemetry-call.md-->

<!--@include: @/.vitepress/excerpts/telemetry-attempt.md-->

And at the end of either:

<!--@include: @/.vitepress/excerpts/telemetry-result.md-->

The times are those of `std.sys.Clock.now()`, the clock that does not go back. Under
`std.sys.Clock.Test` they are exact, which is what the tests of this page rest on.

### What a call is, and what the hook does not see {#hook-limits}

- **A call ends when its answer is in hand.** `aws.Call` hands over the status and the headers of
  an answer, and for most operations its body. The body of an answer that is read as it arrives
  (`aws.Streamed`, `aws.Events`) comes after the call has ended, and how long reading it takes is
  not in `duration_ns`.
- **Decoding is not seen.** A client decodes the answer above `aws.Call`. An answer of success
  that the client cannot read fails the operation with `aws.error.INVALID_RESPONSE`, and the hook
  was told of a call that succeeded.
- **The input is not seen.** A layer of `aws.Call` is handed the request as it goes on the wire,
  not the structure the program wrote. So the hook knows the service and the operation and not
  the table, the queue or the bucket.
- **A call that is begun** (an upload written piece by piece, a call that goes both ways) starts
  when it is begun and ends when its answer comes, or when it is closed without one, which is
  told as a failure with the code `aws.error.CANCELLED`. Its tries are not told: such a call is
  sent once.
- **A presigned URL is not a call.** Nothing is sent, and nothing is told.
- **The hook cannot fail a call**, and it runs on the task that makes the call: a layer that
  waits in `call_started` holds the call up.

### A retry layer of your own {#hook-retry}

The number of a try and the pause before it travel on the request, in `Request.attempt`, where
the three retry layers of the runtime write them. A retry layer of a program's own that wants its
tries numbered sets `attempt.number` (from 1) and `attempt.paused_ms` on the request of each try,
and leaves `attempt.call` as it found it. `Request.attempt` and its type are
[support items](/project/compatibility#not-covered): they may change in a minor version.

### What it costs {#hook-cost}

Without the layers, nothing: the runtime does not call the service. With them, each call is one
copy of the request, two readings of the clock and four calls of the service. Measured on the
machine this was written on, with a release build, against an `aws.Call` that answers at once:
0.59 µs for a call through `aws.Call.Retry` alone, and 0.86 to 1.02 µs through `aws.Call.Retry`,
both layers of this page and `aws.Telemetry.Off`. A request to AWS takes milliseconds.

## Trace propagation {#propagation}

<<< @/.vitepress/excerpts/trace-parent.blood

`aws.Call.Traced(parent)` puts `parent` on every call made under it. The context is a
`std.log.SpanContext`, Blood's own, which is also what `otel` holds for a span:

```blood
provide { aws.Call.Traced(aws.TraceParent { context }), aws.sqs.Sqs.Live } {
    aws.sqs.Sqs.send_message(...)?
}
```

::: tip The clients go in the same `provide`
A layer is wired to what stands around it where it is provided. A client that was provided
outside this block sends through the `aws.Call` it found there, and never passes through
`aws.Call.Traced`. So the layers of the clients are provided with it. They hold nothing, and
providing one costs nothing.
:::

- **The headers are signed.** They are on the request before it is signed, and `traceparent` and
  `tracestate` are among the signed headers. That is what the OpenTelemetry semantic conventions
  ask of an AWS SDK instrumentation: "Propagation headers must be added before the signature is
  calculated to prevent errors on signed requests". Every try carries the same headers and is
  signed again.
- **`X-Amzn-Trace-Id` is sent when `xray` says so, and is not signed.** It is the header of AWS
  X-Ray, and the one AWS services read: they do not read `traceparent`. The signer leaves it out,
  as the AWS SDKs do, since a proxy on the way may rewrite it. X-Ray takes a trace id only when
  its first eight digits are a time, as the ids X-Ray and Lambda give are: an id the program made
  at random is written in X-Ray's form and may be refused by X-Ray.
- **A presigned URL carries none.** Whoever sends that request later is not in this trace, and a
  header signed into the URL would have to be sent with it.
- **A call that is begun carries them**, once, on its one request. The messages of a stream of
  events carry none.
- **Under `aws.Call.Observed`, the context is the parent.** The hook is told the context of
  `aws.Call.Traced` as `TelemetryCall.parent`, and what it answers with, the span it started for
  the call, is what the request carries in its place.

## Spans: `aws.otel` {#otel}

<div class="language-sh"><pre><code>blood pkg add otel --caps Clock,Env,Fs,Net,Process,Random,Scheduler
blood pkg add {{ $facts.package_source }}@v{{ $facts.library_version }} --path aws/otel --name aws.otel --caps Clock,Env,Fs,Net,Process,Random,Scheduler</code></pre></div>

`otel` is one of Blood's own packages, and a program that uses `aws.otel` depends on it directly:
the tracer and the place the spans wait in are `otel`'s, and the program makes them. Its exporters
send over HTTP with Blood's `http` package, which is where the capabilities come from: `aws.otel`
itself opens no socket and no file. The first command stops and prints the `Grant` lines that
`http` and what it depends on need. They go into `grants` of the project's `package.blood`, or of
its `workspace.blood`, and the command is run again:

```blood
grants: [
    Grant { via: ["otel", "http"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    Grant { via: ["otel", "http", "schedule"], caps: [.Clock] }
    Grant { via: ["otel", "http", "tls"], caps: [.Fs] }
    Grant { via: ["otel", "http", "tls.io"], caps: [.Fs, .Net] }
]
```

A project that depends on `http` itself leaves the first line out: Blood refuses a grant for a
direct dependency. The runtime, `aws`, depends on none of this.

<<< @/.vitepress/excerpts/telemetry-otel.blood

`aws.otel.Tracing` is a layer of `aws.Telemetry`. It copies `tracer` when it is provided, and
hands every span that ended to `spans`, which stays the program's.

### What a span holds {#otel-span}

The span follows the [semantic conventions for AWS SDK client
spans](https://opentelemetry.io/docs/specs/semconv/cloud-providers/aws-sdk/), as they stood when
this was written:

| | |
|---|---|
| Kind | `CLIENT` |
| Name | `Service.Operation`, as the model names them: `SQS.SendMessage`, `DynamoDB.GetItem` |
| `rpc.system` | `aws-api` |
| `rpc.service`, `rpc.method` | The service (its `sdkId`) and the operation |
| `cloud.region` | The region the call goes to: that of the configuration, or of the bucket for a call S3 redirected |
| `http.response.status_code` | The status of the last answer, when there was one |
| `aws.request_id`, `aws.extended_request_id` | `x-amzn-requestid` or `x-amz-request-id`, and `x-amz-id-2` |
| `error.type` | For a call that failed: the code of the error (`ThrottlingException`, `Timeout`), the status when it has none, `_OTHER` without either |
| Status | `ERROR` for a call that failed, with no description; unset for a call that succeeded, at whichever try |
| Start and end | The wall clock at the start, and the start plus what the clock that does not go back measured |

- **One span for a call, an event for each try.** The conventions describe one span for a call of
  an operation, and the instrumentations of the AWS SDKs make one. So a try is an event of the
  span, `aws.attempt`, with `http.response.status_code`, `aws.request_id` and `error.type` of
  that try, `http.request.resend_count` (0 for the first) and `aws.attempt.paused_ms` after a
  pause. The name of the event and `aws.attempt.paused_ms` are this library's: the conventions
  name none. `Options { attempt_events: false }` leaves the events out. A consequence: every try
  carries the same `traceparent`, that of the call, and a service cannot tell two tries apart by
  it.
- **A call that succeeds after a retry is not an error.** The failures of its earlier tries are in
  the events, and the status of the span is unset, as the conventions say of errors that were
  handled.
- **The message of an error is not recorded**: a service may put what it was sent into it.
- **No attribute of one service.** `aws.dynamodb.table_names`, `aws.s3.bucket`, `messaging.*`: the
  conventions have them, and [the hook does not see the input](#hook-limits).
- **The sampler of the tracer decides** whether a span is recorded. The context is sent either
  way, with what the sampler decided.

### The program of this page {#example}

<SourceLink path="examples/guide_telemetry.blood" /> is a whole program: it lists the queues of a
region under a span of its own, sends the spans to a collector, and prints the metrics. It is
compiled with the examples; CI does not run it, since there is no collector there.

What the program makes once, and the layers:

<<< @/../examples/guide_telemetry.blood#telemetry-setup{blood}

A span of the program around its calls, which become its children:

<<< @/../examples/guide_telemetry.blood#telemetry-work{blood}

The export is `otel`'s own, over OTLP/HTTP, as JSON or as protobuf, and reads the
`OTEL_EXPORTER_OTLP_*` variables:

<<< @/../examples/guide_telemetry.blood#telemetry-export{blood}

<<< @/../examples/guide_telemetry.blood#telemetry-collector{blood}

Nothing exports by itself: a span that ended waits in the `SharedBatchProcessor` until the
program flushes it, and one past what the processor holds is dropped and counted
(`BatchStats`). A program that runs for long flushes from a task of its own.

### Testing {#otel-testing}

A tracer made with `otel.Tracer.seeded` gives the same ids at every run, `std.sys.Clock.Test`
the same times, and a scripted `aws.Call` the same answers, so a test can hold the spans against
what it expects, to the byte:

<<< @/.vitepress/excerpts/test-telemetry-otel.blood

A seeded tracer says in the flags of its contexts that its trace ids are random, so a sampled
`traceparent` ends in `-03` there, and in `-01` for a context read from a header.

## Metrics: `aws.metrics` {#metrics}

<div class="language-sh"><pre><code>blood pkg add metrics
blood pkg add {{ $facts.package_source }}@v{{ $facts.library_version }} --path aws/metrics --name aws.metrics --caps Clock,Env,Random</code></pre></div>

`metrics` is another of Blood's own packages: counters and histograms in a registry, written in
the text formats of Prometheus and OpenMetrics. It asks for no capability and depends on nothing.

<<< @/.vitepress/excerpts/telemetry-metrics.blood

| Metric | Kind | Labels | What |
|---|---|---|---|
| `aws_call_duration_seconds` | Histogram, with the buckets of `metrics.default_buckets()`, 5 ms to 10 s | `service`, `operation`, `error_type` | How long each call took, tries and pauses included. `error_type` is empty for a call that succeeded |
| `aws_call_attempts_total` | Counter | `service`, `operation` | The tries, when `aws.Call.Observed.Attempts` is provided |
| `aws_call_errors_total` | Counter | `service`, `operation`, `error_type` | The calls that failed, by the code of the error |

`aws.metrics.Recorded` counts and passes on what it is told to the `aws.Telemetry` beneath it. So
it goes above `aws.otel.Tracing`, as in [the program of this page](#example), or above
`aws.Telemetry.Off` in a program that records nothing else. The program serves or prints
`registry.export_prometheus()`:

<<< @/../examples/guide_telemetry.blood#telemetry-metrics{blood}

The names are this library's. OpenTelemetry has no conventions for the metrics of an AWS SDK
client, and these are not OpenTelemetry metrics: nothing here sends them over OTLP. The labels
are names of services and operations and codes of errors, which the services decide: as many
series as the services called have operations and codes.

## In a Lambda function {#lambda}

Lambda says which trace an invocation belongs to in a header of the Runtime API, which
`aws.lambda_runtime` hands to the handler as `Context.trace_id`, in the form of X-Ray:
`Root=1-5bef4de7-ad49b0e87f6ef6c87fc2e700;Parent=9a9197af755a6419;Sampled=1`.

<<< @/.vitepress/excerpts/lambda-trace-parent.blood

`Context.trace_parent()` reads it into an `aws.TraceParent`: the trace, the segment of Lambda as
the parent, and whether the trace is sampled. It is `.None` when Lambda sent no header or one
without a parent. Provided around what the handler calls, it makes the calls part of the trace of
the invocation, and since it came as an X-Ray header it goes on as one:

<<< @/../examples/guide_telemetry.blood#telemetry-lambda{blood}

Under `aws.Call.Observed` and `aws.otel.Tracing`, the span of each call is a child of Lambda's
segment, and its context is sent in both headers. The function has to flush its spans before it
answers: Lambda may freeze the program as soon as the answer is in.

## What is not there {#missing}

- **No OpenTelemetry metrics and no logs over OTLP.** `aws.metrics` is Prometheus text.
- **No span for a try**, no span for reading a streamed body, none for resolving credentials or
  an endpoint, and no attribute of one service: see [above](#hook-limits).
- **No sampling by AWS X-Ray's rules**, no X-Ray id generator, and nothing that writes X-Ray
  segments: a program that wants its spans in X-Ray sends them to a collector that does.
- **No baggage**: `tracestate` goes on the requests, the `baggage` header does not.
- **Nothing was run against a collector or against AWS**: [Limits](/project/limits#telemetry).
