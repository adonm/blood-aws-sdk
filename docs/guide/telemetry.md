---
title: "Telemetry: traces and metrics"
description: Observing the calls of a program - the aws.Telemetry hook of the runtime, W3C trace context and X-Ray headers on the requests, OpenTelemetry spans with aws.otel, Prometheus metrics with aws.metrics, the same metrics over OTLP with aws.otlp, sampling by the rules of AWS X-Ray with aws.xray_sampler, adding them with baws add, the trace of a Lambda invocation, and what of it has met AWS X-Ray and what has not.
---

# Telemetry: traces and metrics

*New in 1.4.0.* A program can be told of every call it makes and of every try of each call, can
have its requests carry the trace they belong to, and can have both recorded as OpenTelemetry
spans and as metrics. There are three parts, and from 1.6.0 two more, and a program takes as
many as it wants:

| Part | Where | What it is |
|---|---|---|
| [The hook](#hook) | `aws`, the runtime | The service `aws.Telemetry`, and two layers that tell it of the calls and of the tries. It knows nothing of OpenTelemetry |
| [Trace propagation](#propagation) | `aws`, the runtime | `aws.TraceParent` and the layer `aws.Call.Traced`: `traceparent`, `tracestate` and `X-Amzn-Trace-Id` on the requests |
| [Spans](#otel) | `aws.otel`, a package of its own | `aws.Telemetry` written on Blood's `otel` package: one CLIENT span for each call |
| [Metrics](#metrics) | `aws.metrics`, a package of its own | `aws.Telemetry` written on Blood's `metrics` package: a histogram and two counters |
| [Metrics over OTLP](#otlp-metrics) | `aws.otlp`, a package of its own, from 1.6.0 | What the registry of those metrics holds, sent to a collector as OpenTelemetry metrics |
| [Sampling by X-Ray's rules](#xray-sampling) | `aws.xray_sampler`, a package of its own, from 1.6.0 | A sampler that fetches the sampling rules of AWS X-Ray and decides by them which traces are recorded |

A program that provides none of the layers of this page is the program it was in 1.3.0: nothing
is recorded and nothing is added to a request. No generated client changes, and a client written
by the generator of 1.0.0 is observed like one of today: the layers stand around `aws.Call`, which
every client sends through.

::: warning A Collector on every push, and AWS X-Ray once
On AWS, in the part `telemetry` of the [proof on AWS](/project/aws-proof#ran), which passed,
[the program of this page](#example) was sampled by a rule of AWS X-Ray, sent its trace
through the AWS Distro for OpenTelemetry Collector to X-Ray, and the trace was read back from
X-Ray. That is one trace in one backend. No other backend has shown the spans, no backend has
stored the metrics, and what an AWS service does with a header this page puts on a request was
not looked at ([Not verified](/project/limits#telemetry)). What is run, on every push: the tests, which are
offline; and [the program of this page](#example) against a local stand-in that answers as SQS,
with its spans sent to a stand-in that takes what is posted to `/v1/traces` and, from 1.5.0, to
the OpenTelemetry Collector itself, a pinned release of `otelcol` that takes them as protobuf
and as JSON and writes out what it read
([`scripts/check-telemetry.sh`](/reference/scripts#check-telemetry)). So a real Collector accepts
the exports and finds in them what this page says a span holds. That the names are those of the
semantic conventions was compared by reading: no tool checks it.

From 1.6.0 the same program sends its metrics over OTLP, to the stand-in and to the Collector,
which takes them in both encodings and writes out the sum and the histogram this page says they
are. And it asks for the sampling rules of AWS X-Ray, which a stand-in answers on a push: **the
sampler has met AWS X-Ray in the proof alone.** Its matching and its reservoirs are held, test by
test, against the OpenTelemetry sampler for X-Ray
([Sampling by X-Ray's rules](#xray-sampling)).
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
Without a retry layer above it, most calls have one try.

The whole order, from the wire up, with the layers a program may have besides:

| Layer | Where | Why there |
|---|---|---|
| `aws.Call.Live` | At the bottom | It signs and sends |
| `aws.Call.Observed.Attempts` | Next to it | It sees every request that is sent, and numbers them |
| `aws.Call.Retry`, `aws.Call.S3Redirect` | Above it | Each request they send is a try |
| `aws.Call.Observed` | Above them | One call, however many requests it took |
| `aws.Call.Traced` | Above `aws.Call.Observed`, around the calls of one span | Its context is the parent the hook is told |
| The clients | With `aws.Call.Traced` | A layer is wired where it is provided |

- **Every call has a number of its own in the program**, `TelemetryCall.id`, which the tries
  carry too. One layer of `aws.Telemetry` can be told by several `aws.Call.Observed`, one for
  each region or each set of settings, and keeps what it knows of a call under that number. The
  numbers grow and are otherwise arbitrary: they do not start at 1.
- **A try is a request, and `aws.Call.Observed.Attempts` counts them.** `TelemetryAttempt.number`
  is which request of its call that layer saw, from 1, whatever stands above it. One retry layer:
  1, 2, 3. Two retry layers, one above the other: every request has the next number, 1 to 5 where
  the lower one tried twice for each of the upper one's first two tries. A call that
  `aws.Call.S3Redirect` sends to a second region: 1 and 2, and a `HeadBucket` between them has a
  number too. It is not the number in `amz-sdk-request`, which is the count of the retry layer
  that wrote the header. The layer counts for the 1024 calls it saw a request of last: a call
  that is retried keeps its count however many calls start meanwhile, unless 1024 others had a
  request between two of its tries.
- **What a layer sends of its own for a call is part of that call.** The `HeadBucket` with which
  `aws.Call.S3Redirect` asks where a bucket is, the `CreateSession` of a directory bucket and the
  question of endpoint discovery carry the trace headers of the call they are sent for, and are
  told as tries of it, under their own operation (`TelemetryAttempt.operation`).
- **`paused_ms` is what the retry layer waited before the try**: its pause after the try before,
  and under `aws.Call.Retry.Adaptive` the wait for its rate limit as well, which the first try of
  a call can have.
- **`region_name` is the region of the settings**, of the `Config` that `aws.Call.Observed` was
  given. A call to a bucket in another region, which `aws.Call.S3Redirect` sends there, is still
  told with the region it was made in: the call is told before it is sent, and the redirect
  happens beneath. Provided under `aws.Call.S3Redirect` instead, `aws.Call.Observed` tells each
  request as a call of its own, the second with the region of the bucket.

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
  that the client cannot read fails the operation with `aws.error.MALFORMED_RESPONSE`, and the hook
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

A retry layer of a program's own needs to do nothing to have its tries told and numbered:
`aws.Call.Observed.Attempts` counts the requests it sees. The pause before a try travels on the
request, in `Request.attempt`, where the three retry layers of the runtime write it: a layer that
wants its pauses told sets `attempt.paused_ms` on the request of each try after the first, and
leaves the rest of `attempt` as it found it, which is what says which call the request belongs
to. `Request.attempt` and its type are [support items](/project/compatibility#not-covered): they
may change in a minor version.

### What it costs {#hook-cost}

Without the layers, nothing: the runtime does not call the service. With them, each call is one
copy of the request, two readings of the clock, four calls of the service and, for each try, one
lock taken for the count. Measured on the machine this was first written on, with a release
build, against an `aws.Call` that answers at once: 0.59 µs for a call through `aws.Call.Retry`
alone, and 0.86 to 1.02 µs through `aws.Call.Retry`, both layers of this page and
`aws.Telemetry.Off`. That was before the tries were counted by the layer, and was not measured
again. A request to AWS takes milliseconds.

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
- **A request carries one context, whole.** `TraceParent.apply`, which the layers use, puts
  `traceparent` on the request, `tracestate` when the context has one and `X-Amzn-Trace-Id` when
  `xray` says so, and takes away a header of those names that the context has nothing for. So
  the three never name two spans.
- **A `tracestate` that is not one is not sent.** It has to be written as the W3C Trace Context
  writes it: 1 to 32 members `key=value`, keys in lower case, values in printable ASCII, and no
  key twice. One with a line break, a byte that is not ASCII, a key in upper case or a key that
  stands twice (`a=1,a=2`) is left out, and the call is made without it: no call fails for it,
  and nothing a program put into a `TraceParent` can add a line to a request. `X-Amzn-Trace-Id`
  is written from the ids of the context, in hexadecimal, and what it carries besides
  (`TraceParent.xray_fields`, the `Lineage` of Lambda) is sent only as printable ASCII of at most
  256 bytes.
- **Reading is lenient where it can be.** `TraceParent.from_headers` takes the context of
  `traceparent`, and of `X-Amzn-Trace-Id` when there is no `traceparent` or one that names no
  context. A `tracestate` that came as several headers is read as one, their values in order
  with commas between them, and held to the rules as a whole; one that is not a `tracestate` is
  dropped and the context read all the same. *From 2.1.0* `TraceParent.refused_tracestate` has the text
  that was dropped, as it came. It is not sent.
  `TraceParent.from_xray` reads the digits of an X-Ray header in either case, and what is written
  from the context is in lower case. It keeps what the header holds beside `Root`, `Parent` and
  `Sampled`, so that it goes on with the new parent, and whether the header said `Sampled=?` or
  nothing of sampling (`TraceParent.xray_sampling`), so that the header written from the context
  says the same and not `Sampled=0`.
- **The context nearest to the call is the one that is sent.** `aws.Call.Traced` leaves a request
  that already carries the context of a layer of this page: of another `aws.Call.Traced` in a
  block inside its own, or of `aws.Call.Observed`. A `traceparent` put among the headers by hand
  is replaced.
- **Above `aws.Call.Observed`, the context is the parent.** The hook is told the context of
  `aws.Call.Traced` as `TelemetryCall.parent`, and what it answers with, the span it started for
  the call, is what the request carries in its place: all of it, with no header of the parent
  left beside it.
- **Under `aws.Call.Observed`, it stands back.** There the hook has been told no parent, so the
  span of the call is the first of a trace of its own, and that span is what the requests carry:
  `aws.Call.Traced` does not write the span of the program over it. Only the calls the hook
  answered no context for get the context of `aws.Call.Traced`. To have the span of a call under
  a span of the program, provide `aws.Call.Traced` above `aws.Call.Observed`, with the clients.

## Spans: `aws.otel` {#otel}

```sh
baws add otel
```

*New in 1.5.0.* [`baws add otel`](/reference/baws#add-telemetry) makes the project in the current
directory depend on `aws.otel`: it writes the grants below into the project's `package.blood`, or
into the `workspace.blood` of the workspace the project is in, and runs the `blood pkg add`
commands below, in the order Blood takes them. A project that does not depend on the runtime yet
gets it too, at the release of that `baws`; one that does gets `aws.otel` from the same commit.
`baws add otel metrics` adds [`aws.metrics`](#metrics) in the same run, and `--dry-run` says what
would be written and run, and changes nothing. What follows is what it does, for a project that
does it by hand, as every project did in 1.4.0:

<div class="language-sh"><pre><code>blood pkg add tls --caps Fs
blood pkg add http --caps Clock,Fs,Net,Process,Random,Scheduler
blood pkg add otel --caps Clock,Env,Random
blood pkg add otel.http --caps Clock,Env,Fs,Net,Process,Random,Scheduler,Stdio
blood pkg add {{ $facts.package_source }}@v{{ $facts.library_version }} --path telemetry/otel --name aws.otel --caps Clock,Env,Fs,Net,Process,Random,Scheduler</code></pre></div>

`otel` is one of Blood's own packages, and a program that uses `aws.otel` depends on it directly:
the tracer and the place the spans wait in are `otel`'s, and the program makes them. Its exporters
are, from Blood 0.0.26, a package of their own, `otel.http`, and they send over HTTP with Blood's
`http` package, which is where the capabilities come from: `aws.otel` itself opens no socket and
no file. The program depends on `http` directly too: it provides `http.ClientFetch` for the
exporter, and Blood lets a package name only what its own manifest lists.

And it depends on Blood's `tls`, from Blood 0.0.27. Blood's HTTP client asks for a service
there, `tls.Tls`, where up to 0.0.26 it used Blood's own TLS without being told, and the program
that provides `http.ClientFetch` provides a layer of `tls.Tls` beside it:
[TLS for the exporter](#otel-tls) says which. `tls` is added first. Blood takes no grant on
the way to a package the project depends on itself, and refuses to add `tls` to a project that
still grants on the way from `http` to it.

The second command stops and prints the `Grant` lines that the packages `http` depends on need,
the first two below. They go into `grants` of the project's `package.blood`, or, for a package
of a workspace, of its `workspace.blood`: Blood reads grants from the root alone. Then the
command is run again. The fourth command stops the same way, for the third line, which is for
Blood's `log`. That line is written then and not before: Blood takes a grant only on a way that
starts at a package the project depends on, or is being given by that command.

```blood
grants: [
    Grant { via: ["http", "schedule"], source: .Blood, caps: [.Clock] }
    Grant { via: ["http", "tls.io"], source: .Blood, caps: [.Fs, .Net] }
    Grant { via: ["otel.http", "log"], source: .Blood, caps: [.Clock, .Env, .Fs, .Stdio] }
]
```

Each line says where its package comes from, `source: .Blood`: Blood 0.0.27 asks that of every
grant, and refuses a manifest with one that does not say. Up to Blood 0.0.26 there were four
lines, without a source, and the fourth was on the way from `http` to `tls`: a project that was
set up then has [three lines to change](/guide/your-project#blood-0-0-27-telemetry).

The order of the commands is what keeps the grants at three: `otel.http` asked for before `http`
and `otel` are there has Blood ask for grants on the ways through `otel.http` to each of them,
and `http` asked for before `tls` for one on the way to `tls`. The way through `aws.otel` needs
none of its own.

`aws.otel` is in the directory `telemetry/otel` of the repository, not under `aws/` with the
other packages, hence the `--path`. The runtime, `aws`, depends on none of this, and neither does
anything else at the root of the repository: the packages that need one of Blood's own, which
have to be fetched, are in [a workspace of their own](/project/contributing#telemetry-workspace).
The last command has to come after the project depends on the runtime, `aws`: Blood otherwise
asks for a grant for the runtime too.
[`scripts/check-consumer-telemetry.sh`](/reference/scripts#check-consumer-telemetry) runs
`baws add otel metrics` in a new project on every push, and then builds and runs a program that
provides the layers of this page.

<<< @/.vitepress/excerpts/telemetry-otel.blood

`aws.otel.Tracing` is a layer of `aws.Telemetry`. It copies `tracer` when it is provided, and
hands every span that ended to `spans`, which stays the program's.

### What a span holds {#otel-span}

The span follows the [semantic conventions for AWS SDK client
spans](https://opentelemetry.io/docs/specs/semconv/cloud-providers/aws-sdk/) of version 1.46.0 of
the conventions, the newest that was released when this was written. The package names it,
`aws.otel.SEMCONV_VERSION`, and its schema URL, `aws.otel.SCHEMA_URL`, which a program can give
the scope of its tracer: `otel.Scope.new("my-program", "1.0.0", aws.otel.SCHEMA_URL)`.

::: warning In development upstream
OpenTelemetry marks the conventions for AWS SDK spans as "Development": they can change from one
version to the next, and `aws.otel` then follows, in a minor version of this library. One change
is on its way. The registry of the conventions marks `rpc.system` and `rpc.service` as
deprecated, in favour of `rpc.system.name` and of an `rpc.method` that names the service too. The
page for AWS SDK spans has not followed, in 1.46.0 or on the main branch: it still requires
`rpc.system` with the value `aws-api`, recommends `rpc.service`, gives `rpc.method` as the name
of the operation alone, and no value of `rpc.system.name` is defined for AWS. The spans are
written as that page has them.
:::

| | |
|---|---|
| Kind | `CLIENT` |
| Name | `Service.Operation`, as the model names them: `SQS.SendMessage`, `DynamoDB.GetItem` |
| `rpc.system` | `aws-api` |
| `rpc.service`, `rpc.method` | The service (its `sdkId`) and the operation |
| `cloud.region` | The region of the settings the call is made under. A call that `aws.Call.S3Redirect` sent on to the region of its bucket still has the one it was made in: [the hook](#hook) is told before the call is sent |
| `http.response.status_code` | The status of the last answer, when there was one |
| `aws.request_id`, `aws.extended_request_id` | `x-amzn-requestid` or `x-amz-request-id`, and `x-amz-id-2` |
| `error.type` | For a call that failed: the code of the error (`ThrottlingException`, `Timeout`), the status when it has none, `_OTHER` without either |
| Status | `ERROR` for a call that failed, with no description; unset for a call that succeeded, at whichever try |
| Start and end | The wall clock at the start, and the start plus what the clock that does not go back measured |

- **One span for a call, an event for each try.** The conventions describe one span for a call of
  an operation, and the instrumentations of the AWS SDKs make one. So a try is an event of the
  span, `blood_aws.attempt`, with `http.response.status_code`, `aws.request_id` and `error.type` of
  that try, `blood_aws.attempt.number` (1 for the first request of the call, 2 for the second,
  [as `aws.Call.Observed.Attempts` counts them](#hook)) and `blood_aws.attempt.paused_ms` after a
  pause. The conventions name neither the event nor those two attributes, so they are this library's and
  carry its name: *from 2.0.0*, in the place of `aws.attempt` and `aws.attempt.paused_ms`, which stood in the
  namespace of the conventions, and of `http.request.resend_count`, which they define for the resending
  of one HTTP request. `aws.otel` has the names as constants, `ATTEMPT_EVENT`, `ATTEMPT_NUMBER` and
  `ATTEMPT_PAUSED_MS`. `Options { attempt_events: false }` leaves the events out. A consequence: every try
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
- **A `tracestate` that is not one is not sent, and the span says so.** Where the parent has a
  `tracestate` the W3C's rules refuse, the call is made without it, and *from 2.0.0* its span has the
  attribute `blood_aws.tracestate.discarded`, `true` (`TRACESTATE_DISCARDED`). *From 2.1.0* it
  has it too where `TraceParent.from_headers` had dropped the `tracestate` before. `aws.Call.Traced` alone
  records no span and leaves it out: [`refused_tracestate`](#propagation) is where a program reads it.
- **A clock before 1970 gives no span.** OpenTelemetry counts the times of a span from 1970. *From 2.1.0*
  a call that starts while the clock is before that is made, with the trace context it came with, and
  has no span, and a try that ends then adds no event. 2.0.0 recorded the time as 1970.
- **The request carries the span of the call and nothing of its parent.** `traceparent`, the
  `tracestate` of the span, and `X-Amzn-Trace-Id` when `Options.xray` says so or the parent came
  with one. A `tracestate` or an X-Ray header of the parent does not stay on the request; what
  the X-Ray header of the parent held beside its three parts (`Lineage`) goes on the one of the
  span.
- **One `aws.otel.Tracing` for the whole program.** Several `aws.Call.Observed`, one for each
  region, can tell the same layer: the spans are kept by `TelemetryCall.id`, which is a call's
  own in the program.

### The program of this page {#example}

<SourceLink path="telemetry/example/example.blood" /> is a whole program: it lists the queues of
a region under a span of its own, sends the spans to a collector, and prints the metrics; from
1.6.0 it also [sends the metrics to the collector](#otlp-metrics) and has the
[sampling rules of AWS X-Ray](#xray-sampling) decide whether its trace is recorded. It is a
package of the telemetry workspace, not one of the examples: in a clone,
`scripts/telemetry.sh build telemetry.example.main -o telemetry-example` builds it. CI runs it on
every push, against a stand-in for Amazon SQS that fails the first try and a stand-in for a
collector, and reads what both received; and, from 1.5.0, against the OpenTelemetry Collector,
whose `file` exporter writes out the spans it accepted, and from 1.6.0 the metrics, which are
read the same way ([`scripts/check-telemetry.sh`](/reference/scripts#check-telemetry)).

What the program makes once, and the layers. The two at the end of the outer `provide` are the
[sampler](#xray-sampling) of 1.6.0 and the client it asks through; a program that samples
everything leaves them out, and has one `provide`:

<<< @/../telemetry/example/example.blood#telemetry-setup{blood}

A span of the program around its calls, which become its children:

<<< @/../telemetry/example/example.blood#telemetry-work{blood}

The export is Blood's own, of its `otel.http` package, over OTLP/HTTP, as JSON or as protobuf,
and reads the `OTEL_EXPORTER_OTLP_*` variables:

<<< @/../telemetry/example/example.blood#telemetry-export{blood}

An export fails in two ways, with `otel.Error` and with `otel.http.Error`, and `try` takes a
call that fails in one: the program catches the two by name, here and, in `metrics_taken`,
around the export of [the metrics](#otlp-metrics):

<<< @/../telemetry/example/example.blood#telemetry-export-failed{blood}

<<< @/../telemetry/example/example.blood#telemetry-collector{blood}

Nothing exports by itself: a span that ended waits in the `SharedBatchProcessor` until the
program flushes it, and one past what the processor holds is dropped and counted
(`spans.stats().dropped`): a program that must know whether it lost spans reads that. A program that runs for long flushes from a task of its own.

### TLS for the exporter {#otel-tls}

The layer of `tls.Tls` is the program's to choose, from Blood 0.0.27, and Blood has two that
need nothing installed. `tls.Unaudited` is Blood's own TLS 1.3, written in Blood: it is what
the client used up to 0.0.26, and Blood says of it that it is not audited and not for
production. `tls.Disabled` makes no TLS connection at all, and fails a request to an address
that starts with `https`: it is enough for a collector on the same machine or in the next
container, reached over plain HTTP. The calls to AWS are not concerned: they go through the AWS
Common Runtime, which has its own TLS ([s2n-tls or the system's](/project/compatibility#crt-releases)),
and no layer of `tls.Tls` is asked for by a program that exports nothing over Blood's `http`.

### Testing {#otel-testing}

A tracer made with `otel.Tracer.seeded` gives the same ids at every run, `std.sys.Clock.Test`
the same times, and a scripted `aws.Call` the same answers, so a test can hold the spans against
what it expects, to the byte:

<<< @/.vitepress/excerpts/test-telemetry-otel.blood

A seeded tracer says in the flags of its contexts that its trace ids are random, so a sampled
`traceparent` ends in `-03` there, and in `-01` for a context read from a header.

## Metrics: `aws.metrics` {#metrics}

```sh
baws add metrics
```

*New in 1.5.0.* [`baws add metrics`](/reference/baws#add-telemetry) runs the two commands below,
after the one that adds the runtime where the project has none. It writes no grant: `metrics`
asks for none.

<div class="language-sh"><pre><code>blood pkg add metrics
blood pkg add {{ $facts.package_source }}@v{{ $facts.library_version }} --path telemetry/metrics --name aws.metrics --caps Clock,Env,Random</code></pre></div>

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

<<< @/../telemetry/example/example.blood#telemetry-metrics{blood}

The names are this library's: OpenTelemetry has no conventions for the metrics of an AWS SDK
client. [`aws.otlp`](#otlp-metrics) sends the same series over OTLP, from 1.6.0. The labels
are names of services and operations and codes of errors, which the services decide: as many
series as the services called have operations and codes. The text is one a Prometheus scraper
reads: CI has the OpenTelemetry Collector scrape what [the program of this page](#example)
printed, with its `prometheus` receiver, and finds the counter and the histogram of the call in
what the Collector read.

## Metrics over OTLP: `aws.otlp` {#otlp-metrics}

```sh
baws add otlp
```

*New in 1.6.0.* `aws.otlp` sends what a registry of Blood's `metrics` holds to a collector as
OpenTelemetry metrics, over OTLP/HTTP, in protobuf or in JSON: the three metrics of
[`aws.metrics`](#metrics), and every other counter, gauge and histogram the program made in the
same registry. Blood's `otel.http` exports metrics too, as protobuf, from an
`otel.ExportMetricsRequest` the program has built, and its `metrics` writes text for a scraper:
this package is what is between the two. It takes a `metrics.Registry`, writes the request
itself, with Blood's `proto`, as protobuf or as JSON, cumulative or as deltas, and sends it with
Blood's `http`.

[`baws add otlp`](/reference/baws#add-telemetry) adds Blood's `tls`, `http`, `otel`, `otel.http` and
`metrics`, with [the grants above](#otel), and then the package. By hand, after those:

<div class="language-sh"><pre><code>blood pkg add {{ $facts.package_source }}@v{{ $facts.library_version }} --path telemetry/otlp --name aws.otlp --caps Clock,Env,Fs,Net,Process,Random,Scheduler,Stdio</code></pre></div>

It asks for no grant beyond those three. The capabilities are what `otel.http` and `http` ask for:
the package opens no socket itself, and does not depend on the runtime.

<<< @/../telemetry/example/example.blood#telemetry-otlp-metrics{blood}

| In the registry | Over OTLP |
|---|---|
| A counter | A `Sum` that is monotonic, and cumulative or, from 1.7.0, [a delta](#otlp-deltas) |
| A gauge | A `Gauge` |
| A histogram | A `Histogram`, cumulative or a delta, with the bounds of its buckets, the count of each bucket by itself, and one more bucket for what is above the last bound |
| The labels of a series | The attributes of its data point |
| The name and the help text | The name, as it is, and the description. The unit is the one the program names for it, [below](#otlp-units), and none otherwise |

- **The names stay.** `aws_call_duration_seconds` is `aws_call_duration_seconds` over OTLP, so
  that what a scrape reads and what a collector is sent are one series under one name. They
  are not names of the OpenTelemetry semantic conventions, which have none for an AWS SDK.
- <a id="otlp-units"></a>**A unit is named, not guessed.** *From 2.0.0* `Exporter.units` says the unit
  of a metric, by its name, in the codes of UCUM, and `aws.metrics.units()` has those of
  `aws.metrics`: `s` for the duration of a call. A metric it does not name is sent without a unit: a
  registry of Blood's `metrics` holds none. Up to 1.8.1 `_seconds` and `_bytes` at the end of a name
  were read as one. A test or a program that builds a request itself has the same in `Points.units`.
- **Cumulative, unless the program asks for deltas.** `Exporter.export` carries the totals
  since the exporter's `start_ns`, which is what a registry keeps. So an export that fails
  loses nothing: the next one carries what it would have. [Deltas](#otlp-deltas) are new in
  1.7.0, and a program has them by calling `Exporter.export_as`, as the one above does.
- **The values are doubles**, which is what `metrics.Registry.gather` gives: a counter that
  counted 2 is sent as `2.0`.
- **Nothing exports by itself**, as with the spans: the program calls `Exporter.export`, from
  a task of its own every minute or so, and once more before it ends. A registry in which
  nothing counted sends no request.
- **The resource and the scope are the program's.** Give the exporter the resource the spans
  have, so that a backend puts the two together.

`aws.otlp.Settings.from_env()`, new in 1.7.0, reads the variables the specification of the OTLP
exporters names, the ones `otel.http.Config.from_env` reads for the spans, and the two of
the metrics alone. A variable of the metrics signal goes before the one of every signal:

| Variable | What it sets |
|---|---|
| `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT` | The whole address, taken as it is |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | The address of the collector, to which `/v1/metrics` is added, whatever its path ends with: an address that is to be used as it is goes in the variable above, as [the specification](https://opentelemetry.io/docs/specs/otel/protocol/exporter/#endpoint-urls-for-otlphttp) has it. Without either: `http://localhost:4318/v1/metrics` |
| `OTEL_EXPORTER_OTLP_METRICS_PROTOCOL`, `OTEL_EXPORTER_OTLP_PROTOCOL` | `http/protobuf`, the default, or `http/json`. `grpc` is refused |
| `OTEL_EXPORTER_OTLP_METRICS_COMPRESSION`, `OTEL_EXPORTER_OTLP_COMPRESSION` | `gzip` or `none` |
| `OTEL_EXPORTER_OTLP_METRICS_HEADERS`, `OTEL_EXPORTER_OTLP_HEADERS` | `key=value` pairs between commas, sent with every export |
| `OTEL_EXPORTER_OTLP_METRICS_TIMEOUT`, `OTEL_EXPORTER_OTLP_TIMEOUT` | How long one request may take, in milliseconds |
| `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE` | `cumulative`, the default, `delta` or `lowmemory`, in any case of letters: `Settings.temporality`. [Below](#otlp-deltas) |
| `OTEL_EXPORTER_OTLP_METRICS_DEFAULT_HISTOGRAM_AGGREGATION` | `explicit_bucket_histogram`, the default. `base2_exponential_bucket_histogram` is refused: [below](#otlp-deltas) |

`aws.otlp.config_from_env()`, of 1.6.0, is as it was, so that no program changes what it
sends: it gives the `Config` alone, refuses `delta` and `lowmemory` with the
`otel.Error.InvalidConfig` it had, since `Exporter.export` sends totals, and does not read the
last variable.

An export that the collector answers with 429, 502, 503 or 504, or that does not reach it, is
tried again, as often as `otel.http.Config.max_retries` says, after the pause the answer
names in `Retry-After` or the one of the settings, which doubles from one try to the next and
has jitter: each pause is between half of it and all of it. *From 2.0.0* a `Retry-After` is waited
whole or not at all: one that is longer than `max_backoff`, which was cut to it before, and one that
is no number of seconds, which was passed over, fail the export with what the collector said. Both are
this library's own choice. A collector that took the request and
rejected some of its points says so in its answer, which is `Exported.rejected`, the number as the
collector sent it (an `i64`; from 2.1.0 a negative number fails the export), and `Exported.message`. A program that ends with points rejected has not
sent its metrics whole, and an answer that cannot be read as one fails.

### Deltas {#otlp-deltas}

*New in 1.7.0.* A delta is what was counted since the export before, in place of the total.
[The specification of the OTLP metrics exporter](https://github.com/open-telemetry/opentelemetry-specification/blob/v1.56.0/specification/metrics/sdk_exporters/otlp.md)
names three preferences, and `Settings.temporality` is the one the variable says:

| Preference | What the specification says | Here |
|---|---|---|
| `cumulative` | "Choose cumulative aggregation temporality for all instrument kinds." | Totals: `Exporter.export` |
| `delta` | "Choose Delta aggregation temporality for Counter, Asynchronous Counter and Histogram instrument kinds, choose Cumulative aggregation for UpDownCounter and Asynchronous UpDownCounter instrument kinds." | Deltas for counters and histograms: `Exporter.export_delta` |
| `lowmemory` | "This configuration uses Delta aggregation temporality for Synchronous Counter and Histogram and uses Cumulative aggregation temporality for Synchronous UpDownCounter, Asynchronous Counter, and Asynchronous UpDownCounter instrument kinds." | The same as `delta`: a registry of Blood's `metrics` has counters, gauges and histograms, all synchronous, so the two differ in nothing it holds |

`Exporter.export_as(temporality, registry, mut state)` calls the one or the other.
`state` is an `aws.otlp.DeltaState`, made once with `DeltaState.new()` and given to every
export: it holds the totals of the last export that was taken, which is what a delta is the
difference to.

- **A delta is made by the exporter, from two totals.** The registry counts totals and goes on
  counting them, so a scrape of the same registry reads what it read before. So `lowmemory`
  saves no memory here: the exporter keeps one more reading of the registry, where an SDK
  that counts in deltas would keep less. It is accepted because a backend that asks for it is
  sent what it expects.
- **An export that fails loses nothing.** The state moves on only when the collector took the
  request, so the next delta covers the time of the one that failed as well.
- **The start of a point is the time of the export before**, and that of the first is the
  exporter's `start_ns`. A gauge is sent as it is, with `start_ns`.
- **A series that did not move is left out**, and so is a metric none of whose series moved; an
  export in which nothing moved sends no request. A series that is new is sent whole. One
  whose total is less than it was, or a histogram whose bounds changed, is sent whole too, as a
  series that started anew.
- **A histogram has no `min` and no `max`**, as before: the registry keeps neither.

**No exponential histograms.** The specification has the variable honoured ["if it is
implemented"](https://github.com/open-telemetry/opentelemetry-specification/blob/v1.56.0/specification/metrics/sdk_exporters/otlp.md),
and it is not: a histogram of `metrics` keeps a count for each bound it was made with, and the
buckets of a base-2 exponential histogram cannot be had from those counts without inventing
where in a bucket each value lay. So `base2_exponential_bucket_histogram` is refused with an
`otel.Error.InvalidConfig` that says so, rather than sent as something it is not. A collector
can make the conversion itself, and says then what it assumed.

The tests hold a request of deltas against the protobuf and the JSON of OTLP, read back field
by field; the Python package `opentelemetry-proto` 1.46.2 decodes one to
`AGGREGATION_TEMPORALITY_DELTA` sums and histograms with the same values, which was checked by
hand and is no step of CI; and [`check-telemetry.sh`](/reference/scripts#check-telemetry)
has the OpenTelemetry Collector take the metrics of the program of this page as deltas, as
protobuf and as JSON. No backend has stored them.

CI sends the metrics of [the program of this page](#example) to the OpenTelemetry Collector,
as protobuf and as JSON, and reads what the Collector wrote out: the sum with its two tries,
cumulative and monotonic, and the histogram in seconds with one call in it. Nothing has sent
them to a backend that draws them.

## Sampling by the rules of AWS X-Ray: `aws.xray_sampler` {#xray-sampling}

```sh
baws add xray_sampler
```

*New in 1.6.0.* An account of AWS X-Ray has sampling rules, which say what share of which
requests is recorded, and X-Ray hands each program that asks a share of every rule's
reservoir. `aws.xray_sampler` is a sampler that fetches those rules, decides by them, tells
X-Ray what it decided and takes the quotas it answers with. It is written on the generated
client of X-Ray, `aws.xray`, and depends on nothing of Blood's own and on no tracing library:
it answers with a decision, and [`aws.otel.start_decided`](#xray-sampling-span) starts a span
by one.

::: warning Experimental
The sampler is tested with the test layer of the generated
client, which scripts X-Ray's answers; and [the program of this page](#example) fetches its
rules from a stand-in on every push, over HTTP, signed. On AWS, in the part `telemetry` of the
[proof on AWS](/project/aws-proof#ran), which passed, it fetched the rules of an account from
X-Ray, decided by one of them, and X-Ray took its report twice. X-Ray assigns a quota when it
chooses to, and assigned none in the first run. On the run of 29 December 2026 it assigned the
rule of the run one after the second report, and the rule no longer borrowed. Those runs were of
1.7.0, whose rules did not go back to borrowing once a quota had ended. That quotas are
read as X-Ray means them is not claimed from that
([Not verified](/project/limits#telemetry)).

`aws.xray_sampler` ships as **experimental**, [outside the compatibility
promise](/project/compatibility#xray-sampler): its declarations and
what it decides may change in a minor release, and the release notes say when they do.
:::

[`baws add xray_sampler`](/reference/baws#add-telemetry) adds the client of X-Ray and then the
sampler, in that order: Blood asks for a grant for a package whose dependency the project does
not have yet. It writes no grant. By hand:

<div class="language-sh"><pre><code>blood pkg add {{ $facts.package_source }}@v{{ $facts.library_version }} --path aws/xray --name aws.xray --caps Clock,Env,Random
blood pkg add {{ $facts.package_source }}@v{{ $facts.library_version }} --path aws/xray_sampler --name aws.xray_sampler --caps Clock,Env,Random</code></pre></div>

A project that has generated a client of X-Ray of its own (`baws add xray`) keeps it:
`aws.xray_sampler` asks through whichever `aws.xray` the project depends on.

The sampler is a service with two operations. `Sampler.decide(request)` says whether the trace
a request starts is recorded; it never waits for a network. *From 2.0.0* it can fail, as
`InvalidInput`: where the system gives no random bytes for the draw, and where the clock is before
1970. `Sampler.refresh()` does what is
due against X-Ray and says how long nothing is. The layer `Sampler.Live` is the one that asks
X-Ray; the credentials of the program have to be allowed `xray:GetSamplingRules` and
`xray:GetSamplingTargets`.

<<< @/../telemetry/example/example.blood#telemetry-sampling{blood}

A program that runs for long calls `refresh` from a task of its own, in a loop:

<<< @/../telemetry/example/example.blood#telemetry-sampling-refresh{blood}

Provide `aws.xray.XRay.Live` and `Sampler.Live` beneath the layers that observe, as
[the program of this page](#example) does, in a `provide` of their own around the one with
`aws.Call.Observed`: what the sampler asks X-Ray every ten seconds is then neither a span nor a
count among the calls of the program. Provided in the same `provide` as `aws.Call.Observed`,
the client is wired to the observed calls, and every report is a trace of its own.

### What it does, and where AWS says so {#xray-sampling-rules}

What a client does with the rules is on two pages of the X-Ray Developer Guide:
[Configuring sampling rules](https://docs.aws.amazon.com/xray/latest/devguide/xray-console-sampling.html)
and
[Using sampling rules with the X-Ray API](https://docs.aws.amazon.com/xray/latest/devguide/xray-api-sampling.html).

| What | How | Where AWS says so |
|---|---|---|
| Which rule decides | The rules are tried in ascending order of priority, two of one priority by name, and the first that matches decides | "Evaluate rules against incoming requests in ascending order of priority" ([API page](https://docs.aws.amazon.com/xray/latest/devguide/xray-api-sampling.html)). The order by name is the OpenTelemetry sampler's |
| What a rule matches on | The name and the type of the service, the host, the HTTP method, the path of the URL, the ARN of the resource, and attributes, each against a pattern | [Sampling rule options](https://docs.aws.amazon.com/xray/latest/devguide/xray-console-sampling.html#xray-console-sampling-options), and the fields of [`SamplingRule`](https://docs.aws.amazon.com/xray/latest/api/API_SamplingRule.html) |
| Patterns | `*` is any run of characters, an empty one too; `?` is one character; anything else is itself. Upper and lower case do not differ: `get` matches `GET` | "String values can use wildcards to match a single character (?) or zero or more characters (*)" ([same page](https://docs.aws.amazon.com/xray/latest/devguide/xray-console-sampling.html#xray-console-sampling-options)). AWS's page does not say whether case counts; the AWS X-Ray SDKs match without regard to it, [below](#xray-sampling-differs) |
| The reservoir, before a quota | A rule with a reservoir records the first request of each second of the clock, and its fixed rate decides for the others | "borrow one trace per second from the reservoir until X-Ray assigns a quota. Before receiving a quota, record the first request each second, and apply the fixed rate to decide whether to record additional requests" ([API page](https://docs.aws.amazon.com/xray/latest/devguide/xray-api-sampling.html)) |
| The quota | So many requests in each second of the clock, from the start of it, until the time the quota holds to. Then the rule borrows one request a second again, until the next quota. A target that has a time and no quota, or a quota and no time, changes the one it has | "ReservoirQuota", "ReservoirQuotaTTL" of [`SamplingTargetDocument`](https://docs.aws.amazon.com/xray/latest/api/API_SamplingTargetDocument.html). The borrowing after a quota, and the counting by seconds of the clock, are the AWS X-Ray SDK for Java's (`CentralizedRule`, `CentralizedReservoir`) |
| The report | Every 10 seconds, or the interval X-Ray names: for each rule, how many requests matched, how many were recorded, and how many of those were borrowed | [`GetSamplingTargets`](https://docs.aws.amazon.com/xray/latest/api/API_GetSamplingTargets.html), [`SamplingStatisticsDocument`](https://docs.aws.amazon.com/xray/latest/api/API_SamplingStatisticsDocument.html): "Results are for the last 10 seconds unless the service has been assigned a longer reporting interval" |
| When the rules are fetched again | Every 5 minutes, and at once when an answer to a report says a rule changed since (`LastRuleModification`) | "If the sampling rule configuration changed since the service last retrieved it, the service should call GetSamplingRules" ([`GetSamplingTargets`](https://docs.aws.amazon.com/xray/latest/api/API_GetSamplingTargets.html)). The 5 minutes are the OpenTelemetry sampler's |
| The default | One request a second, of a second that starts with the first request after the last one ended, and 5% of the others: before the rules were fetched, when they cannot be, an hour after they last were, and for a request no rule matches | "By default, the SDK records the first request each second, and five percent of any additional requests" ([Configuring sampling rules](https://docs.aws.amazon.com/xray/latest/devguide/xray-console-sampling.html)). The hour is the OpenTelemetry sampler's |

Where AWS's pages leave a case open, the sampler does what the remote sampler of the
OpenTelemetry SDK for Python does
([`opentelemetry-sdk-extension-aws`](https://github.com/open-telemetry/opentelemetry-python-contrib/tree/90085e176fc807c390a349a196b214325259dd58/sdk-extension/opentelemetry-sdk-extension-aws/src/opentelemetry/sdk/extension/aws/trace/sampler),
at the commit of that link). Its tests of matching, of the reservoir, of the order and of the
targets are in <SourceLink path="aws/xray_sampler/rules_tests.blood" />, each under the name
of the file and the test it was taken from, with the numbers of the original. What a reservoir gives, and
which rules are left out, follow the AWS X-Ray SDK for Java
([`aws-xray-sdk-java`](https://github.com/aws/aws-xray-sdk-java/tree/4cfad39/aws-xray-recorder-sdk-core/src/main/java/com/amazonaws/xray/strategy/sampling),
at commit `4cfad39`) *from 2.0.0*.

<a id="xray-sampling-differs"></a>It differs from that sampler in eight things:

- **A reservoir counts, and saves nothing up.** So many requests are taken in each second of the
  clock, from its start, and the count begins anew with the next one. So a program records the first
  request it sees, as AWS's sentence above says, and a quota gives all of its requests at once where
  they come at once. The OpenTelemetry sampler, and this one up to 1.8.1, spread a quota over the second;
  that sampler starts every reservoir empty, and records nothing in its first second.
- **The fixed rate is a draw, not a function of the trace id.** `decide` is asked before the
  span, and so before its trace id, exists. Two services that each decide for the same trace
  by a fixed rate would not agree; X-Ray has only the first service of a trace decide, and
  so does [`start_decided`](#xray-sampling-span).
- **A pattern matches without regard to case.** A rule whose method is `get` matches a `GET`
  request. That is what AWS's own X-Ray SDKs do: `SearchPattern.wildcardMatch` of
  [`aws-xray-sdk-java`](https://github.com/aws/aws-xray-sdk-java/blob/master/aws-xray-recorder-sdk-core/src/main/java/com/amazonaws/xray/entities/SearchPattern.java)
  lowers the pattern and the text before it compares them, and the SDKs for Python and Go do
  the same. The OpenTelemetry sampler for Python compares by case; the one for Java
  ([`SamplingRuleApplier`](https://github.com/open-telemetry/opentelemetry-java-contrib/blob/main/aws-xray/src/main/java/io/opentelemetry/contrib/awsxray/SamplingRuleApplier.java))
  ignores case for a pattern without a wildcard and not for one with. The names of
  attributes are compared as they are.
- **A report that did not reach X-Ray goes with the next one, once.** That sampler drops the
  statistics of a report that failed. Here they are added to the next report; if that fails
  too, they are dropped, so a report never holds more than the decisions of two intervals,
  however long X-Ray cannot be reached. *From 2.0.0* `Refreshed.dropped_requests` counts the requests
  they were of. A rule that changed starts over and one that did not
  keeps its reservoir, as in that sampler.
- **A quota that has ended turns back into borrowing.** After `ReservoirQuotaTTL`, and until X-Ray
  assigns the next quota, the reservoir gives one request a second, as in the AWS X-Ray SDK for
  Java. In the OpenTelemetry samplers, and here up to 1.8.1, it gives nothing then.
- **A rule X-Ray sent in part is left out, and named.** A rule without its name, its priority, its
  fixed rate, the size of its reservoir or one of its six patterns decides nothing, and neither does
  one whose version is not 1: no value is made up for it. *From 2.0.0* `Refreshed.left_out` has each
  such rule with the reason, `name: why`. The SDK for Java leaves out the same rules, but for a rule that
  names an ARN or attributes, which it cannot match and this sampler can.
- **An interval that is no time to wait is not followed, and is named.** Where X-Ray answers with an
  `Interval` of 0 or less, the sampler reports again after its own ten seconds, and *from 2.1.0*
  `Refreshed.refused_interval` says which rule had it, `name: Interval is 0`. 2.0.0 waited one second.
- **No sampling boost.** A rule's `SamplingRateBoost`, which has X-Ray raise the rate of a
  rule while it sees anomalies, is read and not acted on: the sampler reports no boost
  statistics and takes no boost from the targets.

Two things more fail that went unsaid up to 1.8.1. The sampler reports to X-Ray under a random name: where
the system gives no random bytes for one, it fails as `InvalidInput`, and `client_id` of its options
takes a name of yours. And an account whose rules take more than 100 pages fails the fetch, where
the rules of the first hundred stood for all of them.

`Sampler.refresh` says in `wait_ms` when something is due again, and never less than a
second: a loop that sleeps what it is told does not spin, whatever state the sampler is in.

A request is what the program knows when a trace starts:

| Field of `Request` | Matched against | From OpenTelemetry attributes (`Request.from_attributes`) |
|---|---|---|
| `service_name` | `ServiceName` | `service.name` of the resource |
| `service_type` | `ServiceType` | `cloud.platform` of the resource: `aws_ec2` is `AWS::EC2::Instance`, `aws_ecs` `AWS::ECS::Container`, `aws_eks` `AWS::EKS::Container`, `aws_elastic_beanstalk` `AWS::ElasticBeanstalk::Environment`, `aws_lambda` `AWS::Lambda::Function` |
| `host` | `Host` | `server.address`, or `http.host` |
| `http_method` | `HTTPMethod` | `http.request.method`, or `http.method` |
| `url_path` | `URLPath` | `url.path`, or `http.target`, or the path of `url.full` or `http.url`. `/` for a span that names none of them, as in both OpenTelemetry samplers; empty for a URL without a scheme, which they take for a fault of the instrumentation |
| `resource_arn` | `ResourceARN` | `aws.ecs.container.arn` of the resource; on AWS Lambda `cloud.resource_id`, or `faas.id` |
| `attributes` | `Attributes`: every attribute the rule names has to be there, with a value its pattern matches | The attributes of the span |

A field that is empty matches a rule that says `*` there, and no rule that names a value.

### A span by a decision {#xray-sampling-span}

`aws.otel.start_decided(mut tracer, name, kind, parent, sampled, start_time_unix_nano)` starts
a span of Blood's `otel` that is recorded as `sampled` says, whatever the sampler of the tracer
is. With a `parent`, the parent decides: X-Ray's sampling is decided once for a trace, "by the
first X-Ray-enabled service that handles the request"
([Configuring sampling rules](https://docs.aws.amazon.com/xray/latest/devguide/xray-console-sampling.html)),
and a service that is called with a decision keeps it. So a server asks the sampler for a
request that came without a trace, and passes the parent on for one that came with one.

The spans of the calls made under such a span follow it: `aws.otel.Tracing` makes each a child
of the context `aws.Call.Traced` names, and the sampler of its tracer, parent-based unless the
program said otherwise, records a child when its parent is recorded. A call that is made under
no span of the program is still a root span, and the sampler of the tracer decides for it, not
the rules of X-Ray.

### Testing {#xray-sampling-testing}

`Sampler.Scripted(decisions)` answers the requests with the decisions a test gives it, in
their order, and `Asked.requests()` says what it was asked. Nothing is sent and no clock is
read. To test what the sampler makes of rules, provide `Sampler.Live` over
`aws.xray.XRay.Test` of `aws.xraytest`, which scripts the answers of `GetSamplingRules` and
`GetSamplingTargets`, with `std.sys.Clock.Test` and `std.sys.Random.Fixed`: the tests of the
package, <SourceLink path="aws/xray_sampler/sampler_tests.blood" />, do. `Rules` is the state
of the sampler without a clock: every function of it takes the time and the draw.

## In a Lambda function {#lambda}

Lambda says which trace an invocation belongs to in a header of the Runtime API, which
`aws.lambda_runtime` hands to the handler as `Context.trace_id`, in the form of X-Ray:
`Root=1-5bef4de7-ad49b0e87f6ef6c87fc2e700;Parent=9a9197af755a6419;Sampled=1`.

<<< @/.vitepress/excerpts/lambda-trace-parent.blood

`Context.trace_parent()` reads it into an `aws.TraceParent`: the trace, the segment of Lambda as
the parent, and whether the trace is sampled. It is `.None` when Lambda sent no header or one
without a parent. What else the header holds (`Lineage`) is kept as it came and is on the header
the calls carry, after the trace, the new parent and the sampling, which are written anew
([what is kept](/project/limits#telemetry)). Provided around what the handler calls, it makes the calls part of the trace of
the invocation, and since it came as an X-Ray header it goes on as one:

<<< @/../telemetry/example/example.blood#telemetry-lambda{blood}

Under `aws.Call.Observed` and `aws.otel.Tracing`, the span of each call is a child of Lambda's
segment, and its context is sent in both headers. The function has to flush its spans before it
answers: Lambda may freeze the program as soon as the answer is in. From 1.7.0 a function
that is [an internal extension of itself](/guide/lambda#after) can flush after it answered
instead.

## What is not there {#missing}

- **No logs over OTLP**, and no metrics with exemplars or as exponential histograms, and none
  over gRPC: [`aws.otlp`](#otlp-metrics) sends sums, gauges and histograms with explicit
  bounds, cumulative or, from 1.7.0, [as deltas](#otlp-deltas).
- **No span for a try**, no span for reading a streamed body, none for resolving credentials or
  an endpoint, and no attribute of one service: see [above](#hook-limits).
- **No X-Ray id generator, and nothing that writes X-Ray segments**: a program that wants its
  spans in X-Ray sends them to a collector that does. The [sampler](#xray-sampling) decides by
  X-Ray's rules and takes no sampling boost; and it is no `otel.Sampler`, which is a value
  that knows the trace id and nothing of the request, so the program asks it and starts the
  span by its answer.
- **No baggage**: `tracestate` goes on the requests, the `baggage` header does not.
- **A second backend.** The OpenTelemetry Collector
  takes the spans and the metrics, in CI. In the part `telemetry` of the
  [proof on AWS](/project/aws-proof#ran) one trace went through the AWS Distro for OpenTelemetry
  Collector to AWS X-Ray and was read back, and X-Ray answered the sampler: its rules, and a
  quota after the second report. No other backend has shown the spans, and none has stored the
  metrics: [Limits](/project/limits#telemetry).
