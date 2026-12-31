---
title: FAQ
description: Short answers - is it official, can I use it in production, what 1.0.0 promises, why C, why Smithy models, which services, which platforms.
---

# FAQ

## Is this an official AWS or Anomaly project?

No. It is an independent project. It is not affiliated with, endorsed by or sponsored by
Amazon Web Services or Anomaly. It uses AWS's public API models and AWS's open-source C libraries.

## Can I use it in production?

Weigh these before you do:

- **Blood is early pre-alpha** and makes no compatibility promise. A later Blood may refuse this
  code, and a release of blood-aws has to follow it.
- **It has been run against AWS itself in part, and since 1.7.0 only.** A workflow runs it in a
  real account: each of its seventeen parts has passed, in one account and one region, over
  three runs of 29 December 2026 with the code of 1.7.0, and all but `refresh` again with that
  of 2.0.0, over three runs of 31 December 2026, and with that of 2.1.0, in one run of the same day
  ([What has run on AWS](/project/aws-proof#ran)). A part shows
  nothing of what it does not call, and on every push AWS's own emulator stands in for AWS.
- **Of the calls that send a stream of events, over HTTP/2, one has met a service**, Amazon
  Transcribe's. Of what else [the emulator cannot serve](/project/testing#emulator-cannot),
  some has met AWS in that workflow and some has met nothing: [Limits](/project/limits#met).
- **No program is known to have run on it for long.** CI runs it
  [under load](/project/testing#load) for some minutes, 64 tasks at once against the emulator with
  every answer checked. On AWS, in the [proof](/project/aws-proof#ran), the part `load` had 200
  tasks call DynamoDB at once for 150 s, and the part `refresh` ran one program for sixteen
  minutes, until its credentials had been renewed. Those are the widest and the longest it is
  known to have run.
- **One maintainer, and only the latest release gets fixes.**

What 1.0.0 adds is a promise about source code, not a proof against AWS:
[Compatibility](/project/compatibility). [Limits](/project/limits) has the whole list of what is
missing, and [Roadmap](/project/roadmap) what remains.

## What does 1.0.0 promise? {#promise}

That a program written against one release keeps compiling and keeps working with every later
release of the same major version, for the declarations the policy covers and under the rules it
gives a program. Two things break that in a minor version, and both are listed in its notes: a
model of AWS that changed in a way that is no addition, and a Blood that refuses code it took.
[Compatibility](/project/compatibility) is the whole of it: what is covered, what is not, which
platforms are supported, and how the promise is checked.

It does not promise that AWS accepts what the library sends. That is
[not verified](/project/limits#not-verified).

## I have code written for 0.7.0. What changes? {#upgrading}

A timestamp is `std.time.Timestamp`, some functions and generated fields have other names,
`aws.Call.Retry` is the retry of the AWS SDKs, and clients you generated are generated again.
[Upgrading from 0.7 to 1.0](/guide/upgrading#to-1-0-0) lists every change, and the compiler finds most.

## Which releases get fixes? {#fixes}

The latest one, and no other. A fix is a new release on top of it, a security fix included.
[Compatibility](/project/compatibility#maintained) says so, and
<SourceLink path="SECURITY.md" /> says how to report a vulnerability: in private, through the
repository's security advisories.

## What is it good for, then?

For trying AWS from Blood, and for seeing what a native AWS SDK for Blood looks like: a client for
{{ $n($t.generated_services) }} of {{ $n($t.services) }} services is generated and type-checks, and
{{ $facts.examples.length }} programs run end to end against AWS's own emulator.
[Roadmap](/project/roadmap) lists what separates it from an SDK you would run in production.

## Why bind C, and not the AWS SDK for Rust or C++?

There is no AWS SDK for C. The Rust and C++ SDKs have every service client, but neither has a C ABI:
each operation would need a C wrapper and then a Blood binding, and every structure would cross the
boundary twice, to reuse code that is itself generated from models.

What C does offer is the AWS Common Runtime: the libraries under most official AWS SDKs, with HTTP,
TLS, Signature Version 4 and the credential chain. So the hard, security-sensitive parts are AWS's own
code, and the clients are generated directly in Blood. [Research](/research#which-native-library)
compares the candidates.

## Where do the clients come from?

From AWS's [Smithy models](https://github.com/aws/api-models-aws), the way they do in the AWS SDKs for
Swift and Kotlin. A generator written in Blood turns one model into one package of declarations, and
derivers write the implementation when it is compiled. See [Generating a service](/guide/generating).

## Which services are supported?

{{ $n($t.generated_services) }} of {{ $n($t.services) }}. The runtime speaks {{ $list($spoken) }},
which is every protocol of AWS's models, and the generator writes a client for every model it can
serve whole: on today's models, {{ $t.refused_services === 0 ? 'all of them' : 'all but ' + $n($t.refused_services) }}.
<template v-if="$t.skipped_operations === 0">Of the {{ $n($t.operations) }} operations, none is left out.</template>
<template v-else>Operations left out: {{ $n($t.skipped_operations) }}. [Coverage](/services/) names them.</template>
Generated is not the same as tried: see [What is tested](/project/testing).
{{ $facts.clients.length }} clients are checked into the repository, and any other can be
[generated](/guide/generating). [Coverage](/services/) has the table.

## How much of it is actually tested?

The runtime has unit tests for every protocol, the signer is checked against AWS's test vectors, what
reads the bytes of a service is fuzzed, the C shim runs under sanitizers, every generated client is
type-checked, and the endpoint rules of every service pass the tests its model carries. {{ $facts.clients.length }} clients are called by tests, and
{{ $word($facts.clients.filter((c) => c.in_examples).length) }} of them by examples against AWS
Emulator. The others are known to compile and to find their endpoints.
[What is tested](/project/testing) is precise about the difference.

## Has it been run against real AWS?

Yes, since 1.7.0, and in part. [Proof on AWS itself](/project/aws-proof) is a workflow that
makes real things in a real account, asks them through the library and deletes them: a
function and an extension on AWS Lambda, real events, signing, credentials, the examples, a
trace in AWS X-Ray, streams of events over HTTP/2, 300 MiB through Amazon S3, signed URLs of
CloudFront, tokens for two caches and a database. Each of its seventeen parts has passed,
over three runs of 29 December 2026 and not in one, with the code of 1.7.0, and all but
`refresh` have passed with the code of 2.0.0, over three runs of 31 December 2026 and not in one,
and with the code of 2.1.0, in one run of the same day:
[What has run on AWS](/project/aws-proof#ran) says in which, and what the runs found. It was run in one account and one
region, and what no part calls was not run against AWS at all: [Limits](/project/limits#not-verified).

On every push CI sends one request to the real Amazon SQS, signed with
credentials AWS does not know, and AWS answers as expected, with `UnrecognizedClientException`: see
[What is tested](/project/testing#not-verified). Everything else of a push is answered by AWS's emulator.

## Does it work on macOS or Windows?

On macOS, yes, on arm64, since `v0.2.0`: CI runs the tests there on every push, and builds a program
of its own that depends on the packages from Git.

On Windows, inside a clone of this repository: CI builds the CRT there, runs the tests and sends a
request to AWS on every push. A program of your own that depends on the packages from Git does not
link there yet: Blood, as of 0.0.25, refuses a directory outside the package on Windows, and it
was not tried again on 0.0.26. Blood calls its
toolchain for Windows experimental, and so does [this project's policy](/project/compatibility#platforms):
Linux on x86-64 and arm64 and macOS on arm64 are supported, Windows is not promised.
[Limits](/project/limits#platform) has the detail.

## Do I need Go, Perl or Rust to build it?

No. `scripts/build-crt.sh` needs `git`, `cmake`, `ninja` or `make`, and a C compiler. The rest is
Blood.

## Do I have to build the C libraries myself? {#build-c}

No, on Linux with glibc, on macOS 15 on arm64, and in a clone on Windows.
Each release carries the CRT as an archive, and
[`baws crt install --version <tag>`](/reference/baws#crt), with the tag of the release, checks it
and installs it, without a clone: [Getting started](/guide/getting-started#crt).
`scripts/install-crt.sh --prebuilt --version <tag>` does the same. With `--vendor` either puts it
into a clone in place of the build.
[In a project of your own](/guide/your-project#crt-archive) says what is checked and whom you then
trust. Building from source, with `scripts/build-crt.sh`, in
{{ $facts.measured.timings.build_crt }}, is what a clone does by default and what trusts the
pinned sources alone, and it is the only way on a Linux with musl and on
another processor. On macOS on x86-64 there is nothing to build for: Blood has no toolchain for
that system.

## Why does every program wire `aws.crt.Live` itself?

Because Blood only lets a layer of a package that binds C be provided from the `main`, or a test, of a
package that was granted that capability. A library cannot hide C code behind a convenience function.
It is a sound rule, and it costs two lines in `main`.

## How do I point it at an emulator?

Set `AWS_ENDPOINT_URL`, and `AWS_CA_BUNDLE` if the emulator has its own certificate, and use
`aws.Config.from_env()` and `aws.crt.Options.from_env()`. An emulator of Amazon S3 that is reached by
a name, and not by an address such as `127.0.0.1`, also needs `s3_addressing_style: .Path` in the
`aws.Config`: a bucket goes into the host name otherwise. `scripts/integration.sh` does exactly that
for AWS Emulator. See [Testing your code](/guide/testing#against-aws-emulator).

## Does it reach IAM, Route 53 and the other global services?

Yes. A client carries the endpoint rule set of its service, so IAM is called at `iam.amazonaws.com`
and signed for `us-east-1` from every commercial region, and FIPS and dual-stack endpoints are
settings of `aws.Config`. [Where a call goes](/guide/endpoints) shows it, and Limits what is missing:
[endpoints that only accept SigV4A](/project/limits#sigv4) need the signer of `aws.crt`.
The layers of `aws.crt` [sign SigV4A](/guide/endpoints#sigv4a), and
[DynamoDB's endpoints per account](/guide/endpoints#account) are reached too.

## Can I call a service that has no checked-in client?

Yes, in two ways: [generate it](/guide/generating), or
[declare the operations you need by hand](/guide/handwritten-service).

Generating it is one command. In [a project of your own](/guide/your-project#any-service) it is
`baws add kinesis`, with [`baws`](/reference/baws), which needs no clone and no Blood build of the
generator; in a clone it is [`blood run aws.codegen.main -- add kinesis`](/guide/generating#add).

## Why are not all the clients checked in? {#why-not-all}

<span class="capitalize">{{ $word($facts.clients.length) }}</span> are. All
{{ $n($t.generated_services) }} would be {{ $n($t.generated_lines) }} lines to host and to generate
again at each release. The decision is not to publish them generated:
[one command](/guide/your-project#any-service) generates the one a program needs, from the model at
the commit the release pins.

## Why is there no `async`?

Blood has none: a function runs when it is called, and a call returns when AWS has answered. The task
that makes it waits without keeping a worker of the pool, so many can wait at once. Calls made at once
use `std.tasks.for_n_bounded` or `fork`. See
[Pagination and parallel calls](/guide/pagination-concurrency).

## Why are some clients written out instead of derived?

Blood bounds the work of one derive. The deriver that writes a client looks at every type its
operations reach, and for the largest services
({{ $list($facts.coverage.written_out.clients.map((c) => c.title)) }}) that is more than the bound
allows, or close to it. The generator writes the same code out for them. See
[Generated packages](/reference/generated-packages#written-out).

## What is `baws`? {#baws}

The project's command-line tool, new in 1.1.0: one program a release carries for Linux x86-64 and
arm64, macOS arm64 and Windows x86-64. `baws add kinesis` writes the client of a service into a
project of your own, `baws list` reads the catalog, `baws doctor` says what the project needs on
its machine, and `baws crt install` installs the CRT archive of a release. It was experimental in
1.1.0 and 1.2.0. From 1.3.0 its commands, options and exit statuses are under
[the compatibility promise](/project/compatibility#baws); the script
`install-crt.sh` stays through 2.x, and `add-client.sh`, which `baws add` stands for, was
[removed in 1.7.0](/project/compatibility#deprecation). [`baws`](/reference/baws) is its reference,
and [Limits](/project/limits#baws) says what it does not do.

## How big is it?

| Part | Lines |
|---|---:|
| The runtime, in Blood | {{ $n($facts.lines.runtime) }} |
| The binding to the CRT, in Blood | {{ $n($facts.lines.crt_binding) }} |
| The C shim | {{ $n($facts.lines.shim) }} |
| The generator | {{ $n($facts.lines.generator) }} |
| The endpoint conformance program | {{ $n($facts.lines.conformance) }} |
| `baws`, the command-line tool | {{ $n($facts.lines.baws) }} |
| The {{ $facts.clients.length }} checked-in clients, generated | {{ $n($facts.lines.clients) }} |
| All {{ $n($t.generated_services) }} clients, generated | {{ $n($t.generated_lines) }} |

## Is it published somewhere? Is there a registry?

Blood has no registry. A package is a folder of a Git repository, `blood pkg add` fetches it as
source at a tag or a commit, and `package.lock` pins what was fetched. So "published" means pushed and
tagged, and no package is distributed compiled. A release also carries the C
libraries built, as [archives](/guide/your-project#crt-archive). A release of this project is a tag of its repository,
`v{{ $facts.library_version }}` being the latest, and Blood {{ $facts.blood_version }} fetches it
from GitHub: [In a project of your own](/guide/your-project) has the commands.

## Which version of Blood?

{{ $facts.blood_version }}, pinned in `workspace.blood`. A later Blood may not compile it. When
that happens a minor version follows Blood, and lists what a program has to change:
[Compatibility](/project/compatibility#blood).

## How do I update to newer AWS models?

Fetch another commit of the models, regenerate, and read the diff:
[Generating a service](/guide/generating#updating-the-models). For the checked-in clients a
release does it: as a patch when the new models only add, as a minor when they change or remove
something, which [`scripts/check-models-update.sh`](/reference/scripts#check-models-update) tells
apart.

## What is the licence?

Apache License 2.0.
