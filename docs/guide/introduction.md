---
title: Introduction
description: What blood-aws is, what is in it, and how far it goes.
---

# Introduction

blood-aws is a native AWS SDK and a Lambda runtime for [Blood](https://github.com/anomalyco/blood): one client for each AWS service, generated
from AWS's own service models, provided as a layer, on top of AWS's C runtime, and a runtime that
makes a Blood program an AWS Lambda function.

A function says which services it calls and how it can fail, and nothing else:

<<< @/../examples/guide.blood#hero{blood}

Which transport, signer, credentials and retry policy stand behind those two clients is decided
once, where the program starts:

<<< @/../examples/guide.blood#wiring-main{blood}

## What is in it

- **Clients.** The generator writes a client for {{ $n($t.generated_services) }} of AWS's
  {{ $n($t.services) }} services: {{ $n($t.generated_operations) }} of {{ $n($t.operations) }}
  operations, over the protocols {{ $list($spoken) }}. [Every one of them type-checks](/project/testing).
  {{ $facts.clients.length }} are checked into the repository, ready to depend on:

<ClientList />

  Any other client is [generated](/guide/generating):
  [one command](/guide/your-project#any-service), `baws add`, generates it into a project
  of your own.

- **A runtime**, in Blood: errors, configuration, the protocols, an XML and a CBOR reader and writer, retries,
  idempotency tokens, a Signature Version 4 signer, and the derivers that write a client from a
  declaration. See the [runtime API](/reference/api/).
- **A binding to the AWS Common Runtime (CRT)**, the C libraries under most official AWS SDKs. It does
  HTTP, TLS, signing and the default credential chain, through one C file and
  {{ $facts.native_functions }} functions. See [The C shim](/reference/shim).
- **A generator**, written in Blood, that turns the Smithy model of a service into a package of
  declarations. See [Generating a service](/guide/generating).
- **A runtime for AWS Lambda**, `aws.lambda_runtime`, new in 1.3.0: a Blood program as a Lambda
  function or an extension, with typed events, and `baws lambda package` writes the zip Lambda
  takes. See [AWS Lambda](/guide/lambda).
- **A transfer manager for Amazon S3**, `aws.s3transfer`: a file goes up in parts and comes back
  in ranges, several at once. See [Amazon S3](/guide/s3).
- **Telemetry**, new in 1.4.0, in packages of their own: the calls as OpenTelemetry spans
  (`aws.otel`), as metrics (`aws.metrics`, and over OTLP with `aws.otlp`), and a sampler by the
  rules of AWS X-Ray (`aws.xray_sampler`), which is experimental. See
  [Telemetry](/guide/telemetry).
- **`baws`, a command-line tool**, new in 1.1.0: `baws add kinesis` writes the
  client of a service into a project of your own, `baws doctor` says what the project needs on
  its machine, and `baws crt install` installs the CRT from a release. It needs no Blood and no
  clone. See [`baws`](/reference/baws).
- **{{ $facts.examples.length }} example programs** that run end to end against AWS's own local
  emulator in CI. See [The example programs](/guide/examples).
- **A promise, from 1.0.0 on**: a program written against one release keeps compiling with the
  later ones of the same major version. [Compatibility](/project/compatibility) says what that
  covers and what it cannot. A program on 1.6.0 moves to Blood 0.0.26 with 1.7.0:
  [From 1.6.0 to 1.7.0](/guide/upgrading#to-1-7-0). 2.0.0 is a new major version, and a program on
  1.x changes for it: [From 1.x to 2.0.0](/guide/upgrading#to-2-0-0). Code written for 0.7.0 changes first:
  [Upgrading from 0.7 to 1.0](/guide/upgrading#to-1-0-0).

## What the research found

The full write-up is on the [Research](/research) page. In brief:

- **C is the right target, but there is no AWS SDK for C.** The thing to bind is the AWS Common
  Runtime: the C libraries under most official AWS SDKs. It provides HTTP, TLS, SigV4 signing and the
  default credential chain.
- **Not the Rust SDK, and not the C++ one.** Neither has a C ABI. Each of the
  {{ $n($t.operations) }} operations in AWS's models would need a C wrapper and then a Blood binding,
  to reuse code that is itself generated from those models. Generating Blood from the models directly is less work.
- **Service clients come from AWS's Smithy models**, the way they do in the AWS SDKs for Swift and
  Kotlin. A generator written in Blood turns a model into a Blood package.
- **Blood's derivers do the rest.** A generated package holds only declarations: types, and a
  `service` whose operations carry an `@aws.op` attribute. The `aws.Client` deriver writes the client
  layer from that at compile time. A service declared by hand gets a client the same way, with no
  generator.

## What it is not

It is young, and the language under it is early pre-alpha:

- Blood makes no compatibility promise before 1.0. This was written against Blood
  {{ $facts.blood_version }}, and a later Blood may not compile it. The promise of blood-aws holds
  for the Blood a release names, and [a minor version follows Blood](/project/compatibility#blood)
  when it moves.
- Streaming has met AWS in part. An answer can be [read as it arrives](/guide/streams), and a request
  body that is a stream of bytes [written piece by piece](/guide/streams#uploads): both have met
  AWS Emulator, and Amazon S3 in the part `transfer` of the
  [proof on AWS](/project/aws-proof#ran); in its part `streams`, streams of events were read from
  Amazon Bedrock, Kinesis and CloudWatch Logs. An operation that sends a stream of events while it is answered is generated, and
  goes over HTTP/2: [such calls](/guide/streams#duplex) meet scripted peers, without TLS, on every
  push, and one of them has met a service, Amazon Transcribe, over TLS; the others have met none.
- It has been run against AWS itself since 1.7.0, and in part: a [workflow](/project/aws-proof)
  makes real things in a real account and asks them through the library. Each of its seventeen
  parts has passed, over three runs, in one account and one region, with the code of 1.7.0, and
  all but one, `refresh`, over three more with the code of 2.0.0, and in one with the code of 2.1.0. On every push
  AWS Emulator stands in for AWS: the signatures rest on AWS's published test vectors and on the
  emulator, which verifies every request it is sent. What neither the emulator serves nor a
  part of that workflow calls has met scripted peers alone: [Limits](/project/limits#not-verified).
- Only the latest release gets fixes.
- It runs on Linux and macOS. On Windows it builds and passes its tests inside a clone of this
  repository, and a program of your own cannot depend on it yet. The CRT is built from source by a
  script, or taken from [the archive of a release](/guide/your-project#crt-archive).
- Of [`baws`](/reference/baws) the commands, options and exit statuses are promised from 1.3.0;
  what it prints is not.

[Limits](/project/limits) has the whole list, and [Roadmap](/project/roadmap) what separates it from
an SDK you would run in production.

::: warning Unofficial
This project is not affiliated with, endorsed by or sponsored by Amazon Web Services or Anomaly. It
uses AWS's public API models and AWS's open-source C libraries.
:::

## Where to go next

| If you want to | Read |
|---|---|
| Call AWS from a project of your own | [Getting started](/guide/getting-started) |
| Build the library from source, or run its tests | [Working in a clone](/project/contributing#clone) |
| Move a program from 1.6.0 to 1.7.0 | [From 1.6.0 to 1.7.0](/guide/upgrading#to-1-7-0) |
| Move code written for 0.7.0 | [Upgrading from 0.7 to 1.0](/guide/upgrading#to-1-0-0) |
| Know what a release may change | [Compatibility](/project/compatibility) |
| Understand the code above without knowing Blood | [Blood in ten minutes](/guide/blood-concepts) |
| Know what each layer of `provide` does | [Wiring a program](/guide/wiring) |
| Build requests and read answers | [Calling services](/guide/calling-services) |
| See whether a service is covered | [Coverage](/services/) |
| Know how it works inside | [Architecture](/project/architecture) |
