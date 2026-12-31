---
title: Errors
description: aws.Error - its kinds, codes, the constants generated from the model, the members of an error read with error.of, an answer without a code, the kind of a wait that fails, and what makes an error retryable.
---

# Errors

Every operation of every service fails with one type, `aws.Error`. It is an ordinary structure:

<<< @/.vitepress/excerpts/error.blood

<!--@include: @/.vitepress/excerpts/error.md-->

## Matching an error of the service

An error that AWS answered with has the kind `Service` and the service's own code, or an empty one
where [the service sent none](#status-codes). The generator
writes a constant for each code the model names, in the `error` namespace of the package:

<<< @/../examples/guide.blood#errors-match{blood}

`e.is(code)` is true only for an error of the kind `Service` with that code, so it never matches a
failure of the network that happens to carry the same text. It is the form for the codes of a
service and for no other: a failure the client made itself is matched with
[`e.failed_as(code)`](#codes-made-on-this-side).

<<< @/.vitepress/excerpts/error-functions.blood

This is the file the generator writes for EventBridge Scheduler, without four of its six errors:

<<< @/.vitepress/excerpts/generated-errors.blood

For the enum `Modeled` and the function `of`, see [the members of an error](#members).

The doc comment of each operation lists the errors its model names, and the page of each
[checked-in client](/services/) shows them. A code that is not in the model, such as `AccessDenied`,
is matched by its text: `e.code == "AccessDenied"`.

## The members of an error {#members}

The model gives an error a structure: what the service
sends with it beside its code. `error.of(e)`, in the `error` namespace of each generated package,
tells which error of the model an `aws.Error` is, and gives that structure:

<<< @/../examples/guide.blood#errors-members{blood}

The operation still fails with `aws.Error`, as every operation does. `of` takes that error and
returns a variant of the enum `Modeled` of the package: one variant for each error the model names,
which holds the structure of the error, and `Unknown`.

- **The code decides.** An error of the kind `Service` whose code is one the model names is the
  variant of that code. Any other is `Unknown`: an error the service has and its model does not,
  such as `AccessDeniedException` from DynamoDB, and every failure whose kind is not `Service`,
  whatever its code.
- **A variant is called as the shape is in the model**, and the structure too:
  `aws.dynamodb.error.of(e)` gives `.ConditionalCheckFailedException(failure)`, where `failure` is
  an `aws.dynamodb.ConditionalCheckFailedException`. Where the code of an error is not the name of
  its shape, the variant has the name of the shape: IAM answers `NoSuchEntity`, and the variant is
  `NoSuchEntityException`.
- **The members are read from the error response**, which `aws.Error` keeps in `headers` and
  `body`: from the JSON object of the body in the awsJson protocols, from the children of the
  `Error` element in restXml, awsQuery and ec2Query, from the CBOR map in rpcv2Cbor. In restJson1
  an error is read as an output is, so a member that travels in a header is read too:
  `retry_after_seconds` of Lambda's `TooManyRequestsException` is the `Retry-After` header.
- **Reading never fails, and every member is an `Option`.** `of` returns a value, with no `fails`.
  A member the service did not send is `.None`. A body that cannot be read, or that is not what the
  model describes, gives the variant of the code with no member of the body set.
- **The message of the structure is the message of the error.** A service may spell the member
  another way than its model does, `message` for `Message`. A text member of the body that the
  model calls `message` or `errorMessage`, in any case, takes `e.message` when it was not read.
- **An error that ends a stream of events has its members too.** Its `body` is the payload of the
  message that carried it. See [below](#in-a-stream).

What is not read is said under [Limits](/project/limits#errors-left): a member that travels in a
header of an awsJson or rpcv2Cbor error stays unset, and a body of more than 1 MiB is not kept.

Match `Modeled` with an arm for `_`: AWS adds errors to its models over time, and a client generated
from a newer model has more variants.

## Kinds

The kind says which stage failed, and so who has to act:

<<< @/../examples/guide.blood#errors-kind{blood}

| Kind | Meaning |
|---|---|
| `Service` | AWS answered, with a status that is not 2xx. `code`, `message`, `status` and `request_id` are the service's |
| `Transport` | No answer: the connection could not be opened, broke, or ran out of time. Also an answer whose body does not have [the checksum it states](/guide/s3#checksums), `ChecksumMismatch`, or states only one that cannot be computed here, `ChecksumNotVerified` |
| `Credentials` | No credentials were found, or they could not be resolved in time; or a service that takes a bearer token was given none. Also credentials that cannot be written into a header: `InvalidCredentials` |
| `Signing` | The request could not be signed |
| `Serialization` | A request could not be written, or an answer was not what the model describes |
| `Config` | The client is not set up, or cannot make this call: no region, an endpoint that is not a URL, [no endpoint for the call](/guide/endpoints#errors), a task that calls after [its layer has ended](/guide/pagination-concurrency#tasks-and-layers) |
| `Wait` | A [waiter](/guide/pagination-concurrency#waiters) ended without what was waited for. An answer said it will not come (`WaiterFailed`), or the time ran out (`WaiterTimeout`). |

### Codes made on this side

An error whose kind is not `Service` was made by the runtime or the binding. Each of its codes is
a constant of the namespace `aws.error`, named after its value: `aws.error.TIMEOUT` is
`"Timeout"`. Compare with the constant:

```blood
let quiet = e.failed_as(aws.error.TIMEOUT)
```

`e.failed_as(code)` is true for an error whose kind is not `Service` and whose code is `code`. It
is never true for an error response, whatever code the service sent: a service may have an error
that is called as one of the client's codes is, `InvalidRequest` for one, and `e.is` is the form
for those. `e.kind == .Transport && e.code == aws.error.TIMEOUT` says the same in more words, and
still works.

Each code has one of two promises, which its constant says in its comment
(<SourceLink path="aws/error_codes.blood" />):

- **Stable.** A program may react to it. For the whole of a major version the code keeps its value
  and its meaning, and the failure it names keeps this code.
- **Diagnostic.** It tells a person what went wrong, and a test what it provoked. A minor version
  may rename it, split it or make the failure another code. Do not branch on one in a program
  that has to keep working across a minor version: go by the kind.

A new code may appear in a minor version. So handle the codes you know and treat every other one
by its kind. [Compatibility](/project/compatibility#errors) has the rule.

These are all of them, read from the sources when this site is built:

<!--@include: @/.vitepress/excerpts/error-codes.md-->

### An error response without a code {#status-codes}

A service can answer with an error status and send no code with it, in a body or in a header. The
answer to a `HEAD` request is the common case, since it has no body: a missing object of Amazon S3
answers `head_object` with a bare 404. The error then has the kind `Service` and an empty
`code`: no name is made up for it. `e.has_code()` says so, `e.is("")` is false, and `describe()`
prints `service error without a code (HTTP 404)`. Ask for the status:

```blood
if e.kind == .Service && e.status == 404 { ... }
```

Two answers have a code all the same, the ones the AWS SDK for Java gives one: a 404 to S3's
`HeadObject` is `NoSuchKey`, and a 404 to `HeadBucket` is `NoSuchBucket`. Any other status of those
two operations has none.

Up to 1.8.1 such an error had a code named after its status, `NotFound` for one, with a constant in
`aws.error`. Those names and constants are gone: [Upgrading](/guide/upgrading#to-2-0-0) has the list.

Up to 0.7.0 the codes were texts written where they were made, and a few had constants in `aws`
and in `aws.rules`. Two codes have another value in 1.0.0: `CrtFailure` is `TransportFailed`, and
`CrtStartFailed` is `RuntimeStartFailed`. `NoUploads` was split in three, with `UploadClosed` and
`NoEventStreams`. And `NotProvided` is new. [Upgrading](/guide/upgrading#errors) has the list.

Some of them, in more words:

- `ChecksumMismatch`: the body of an answer does not have the checksum the answer states. The
  message names the algorithm, the checksum that was found and the one that was stated. `status` is
  that of the answer, 200 for one, when the answer came whole, and `request_id` is the answer's.
- `ChecksumNotVerified`: the answer states a checksum, and none that this library computes: an MD5
  or one of the XXHASH family alone. The AWS SDK for Java hands such an answer over unchecked. See
  [Checksums](/guide/s3#checksums).
- `InvalidFlag`: one of the five switches of the environment, `AWS_USE_FIPS_ENDPOINT` for one,
  holds something other than `true` or `false`. `aws.Config.from_env()` fails with it, and the
  message names the variable. See [Configuration](/guide/configuration#switches).
- `InvalidRetryPolicy`: `AWS_MAX_ATTEMPTS` or `AWS_RETRY_MODE` holds what [the function that reads
  it](/guide/retries-logging#retry-environment) does not take, or a number of tries or a delay of an
  `aws.RetryPolicy` is 0. The first call
  fails with it, and the message names the field.
- `NoRandomBytes`: the system gave no random bytes for an idempotency token, or for the pause or the
  invocation id of a retry layer. Nothing else is taken in their place.
- `PageTokenRepeated`: an answer names the token its page was asked with, or says that there is more
  and names no token. See [Pages from the model](/guide/pagination-concurrency#pages).
- `NoPresigning`: the `aws.Call` or the `aws.Signer` in scope [presigns nothing](/guide/s3#presigned).
- `InvalidRequest`, from `aws.Call.presign`: the request is marked as one whose body comes
  afterwards or as one of HTTP/2, and such a request is not presigned.
- `InvalidChecksumSetting`: `AWS_REQUEST_CHECKSUM_CALCULATION` or `AWS_RESPONSE_CHECKSUM_VALIDATION`
  holds a word that is neither `when_supported` nor `when_required`. `aws.Config.from_env()` fails
  with it, and the message names the variable.
- `InvalidEndpoint`: a request carries a discovered address (`Request.address`) that
  `aws.Call.Live` does not take: one that was discovered for another service, one on a call whose
  operation has no discovered endpoint, or one that is not `https://` and a host name. No other
  call is sent anywhere but where its rules say. Only `aws.Call.Discovery` makes such an address.
  See [Endpoint discovery](/guide/endpoints#discovery).
- `NoSigV4A`: every signature the endpoint of the call takes is one of Signature Version 4A, and
  the signer in the stack signs Signature Version 4 alone, as `aws.Signer.SigV4` does. The layers of `aws.crt` sign
  both. See [How an endpoint is signed](/guide/endpoints#sigv4a).
- `NoS3ExpressSession`: the call goes to a directory bucket, whose calls are signed with a
  session, and no `aws.Call.S3Express` is in the stack. The message names the layer and the setting
  that turns sessions off. Also a request that carries the session of another bucket. And a call
  whose `Api`, written by hand, gives the endpoint rules a `Bucket` of its own beside the bucket of
  the request: it is not signed with a session.
- `S3ExpressSessionFailed`: the answer to `CreateSession` holds no credentials, or credentials
  with a control character in them. A `CreateSession` that S3 refuses fails the call with S3's own
  error instead. See [Directory buckets](/guide/s3#directory-buckets).
- `NoSessionSigning`: a signer of your own that does not implement `sign_s3express` was asked to
  sign for a directory bucket.
- `InvalidCredentials`: the access key id or the session token holds a control character, a
  line break for one. Both are written into headers as they are, so nothing is signed with them.
  The message names the member and not what it holds. Made by the signer written in Blood.
- `ConcurrentWrite`: a `write`, a `finish` or an `end` came for an upload while another task was
  writing a piece of it, and the upload ends with a checksum of its pieces in order. The upload
  goes on undisturbed. See [A checksum behind a streamed upload](/guide/s3#trailer-checksums).
- `InvalidRequest`, from an upload: the upload names a checksum algorithm, or goes to an
  operation that requires a checksum, and no trailer can carry the checksum: the call goes over
  plain HTTP, or its options give a SHA-256, or it carries a token in place of a signature. Nothing
  is sent. The message says to state the checksum in the input or to send the body whole. Also an
  upload over plain HTTP whose bytes no signature would cover, checksum or not: see
  [Uploads](/guide/s3#upload-streamed).
- `InvalidRegionalEndpoints`: `AWS_S3_US_EAST_1_REGIONAL_ENDPOINT` or
  `AWS_STS_REGIONAL_ENDPOINTS` holds a word that is neither `regional` nor `legacy`.
  `aws.Config.from_env()` fails with it, and the message names the variable.
- `InvalidRegion`: also `AWS_SIGV4A_SIGNING_REGION_SET` or `sigv4a_signing_region_set` that is
  not `*` or region names with commas between them, a call to be signed with Signature Version 4A
  for which [neither the settings nor the endpoint name a region](/guide/endpoints#sigv4a), and a
  `source_region` of a
  [copy from another region](/guide/calling-services#presigned-copies) that is not a region name.
- `NotProvided`: an operation of a generated service was called on a layer that does not give it.
  The message names the operation. A layer that stands in for a service in a test gives the
  operations it writes, and every other one fails this way. A program that provides the `Live`
  layer of the service never sees it. New in 1.0.0: see [Testing](/guide/testing#streams).
- `NoUploads`, `UploadClosed` and `NoEventStreams`: the `aws.Call` or the transport in place takes
  a body whole. `NoUploads` is what `begin` fails with, `UploadClosed` what `write`, `finish`,
  `end` and `answer` fail with for an upload it does not have, and `NoEventStreams` what a call
  that [goes both ways](/guide/streams#duplex-layers) fails with. Up to 0.7.0 all three were
  `NoUploads`.
- `TransportFailed`: a failure of the CRT that is none of the other transport errors. The message
  has the CRT's own name for it. Up to 0.7.0 the code was `CrtFailure`.
- `RuntimeStartFailed`: the CRT could not be started, or
  [a proxy setting was refused](/guide/configuration#proxies). Up to 0.7.0 the code was
  `CrtStartFailed`.
- `NoToken`: also what `aws.crt.Live` answers as an `aws.TokenProvider` when the IAM Identity
  Center session of the profile has no token that holds: the message says to run `aws sso login`.
  See [A token that is asked for](/guide/credentials#token-provider). And
  [`AWS_BEARER_TOKEN_BEDROCK`](/guide/credentials#bearer) set to nothing or to blanks, or read
  for a service that has no such variable.
- `NoCredentials`: also a profile whose IAM Identity Center or `aws login` session gives no
  credentials. See [what you see when a session has ended](/guide/credentials#sso).
- `UnsupportedAuth`: no longer what a Multi-Region Access Point or a directory bucket fails
  with. It is a way of signing this client does not know, wherever it stands among those an endpoint
  takes, a stream of events or a presigned URL
  for an endpoint that is not signed with `sigv4`, and a copy from another region whose endpoint
  is not signed with `sigv4`.
- `NoEndpointDiscovery` and `EndpointDiscoveryFailed`: see
  [Where a call goes](/guide/endpoints#errors).
- `EndpointDiscoveryRequired`: the operation goes to a discovered endpoint and nowhere
  else, and `aws.Config.endpoint_discovery` is `.Disabled`. Nothing is sent. See [Endpoint discovery](/guide/endpoints#discovery-settings).
- `InvalidEndpointDiscovery`: `AWS_ENDPOINT_DISCOVERY_ENABLED` holds a word that is not
  `true`, `false` or `auto`. `aws.Config.from_env()` fails with it, and the message names the
  variable.
- `InvalidBucketRegion`: a request carries a region for its bucket (`Request.bucket_region`)
  and is not a call of Amazon S3 to that same bucket by its name, or the region is not one of the
  partition of the settings, or the `Api` of the call gives the endpoint rules a `Bucket` of its
  own, or the settings have an `endpoint_url`. Nothing is sent. Only `aws.Call.S3Redirect` makes
  such a value, and a program can put one it took from a request onto another call. A program
  sees this where that layer and `aws.Call.Live` were given different settings, or where it
  handed the value on to a call that does not take it. See
  [A bucket in another region](/guide/s3#region-redirect).

The [transfer manager](/guide/s3#transfer-manager), `aws.s3transfer`, makes codes of its own,
which the table above does not list: it is another package. Their constants are in `aws.error`
with the others, and all but `Cancelled` and `ChecksumMismatch` are diagnostic. `InvalidOptions`, `InvalidRequest`,
`NotARegularFile` and `ObjectTooLarge` are `Config` errors, made before anything is sent or, for
the last, once the length is known. `IncompleteBody` and `TooManyParts` are `Serialization`
errors for a body that cannot be sent as it turned out to be, and so are `NoUploadId`, `NoETag`
and `NoContentLength` for an answer of S3 that lacks what the transfer needs. `FileError`,
`Cancelled`, `PartsLost`, `RangeMismatch` and `ChecksumMismatch` are `Transport` errors.
[The errors of a transfer](/guide/s3#transfer-errors) says when each is made.

## How a service's answer becomes an error

`aws.Call.Live` fails a call whose status is not 2xx, and reads the error out of the response the way
the service's protocol writes it:

- **JSON protocols** (awsJson, restJson1): the code is the `x-amzn-errortype` header, or else the
  `__type` or `code` of the body, without its namespace: `com.amazonaws.sqs#QueueDoesNotExist` is
  `QueueDoesNotExist`. The message is the body's `message`, `Message` or `errorMessage`.
- **XML protocols** (restXml, awsQuery, ec2Query): the `Code` and `Message` of the `Error` element.
  A body that is not XML, as the page of a proxy is, is the message itself, and the code is empty:
  its first 4096 bytes since 1.7.1, with `... (cut: the first 4096 of N bytes)` after
  them where it is longer.
- **rpcv2Cbor**: the `__type` of the CBOR body, without its namespace, and its `message`. The header
  and the `code` member that name an error in the JSON protocols are not read here.
- **A response that names no code**, as the answer to a `HEAD` request does: an empty code, whatever
  the protocol. [An error response without a code](#status-codes) has the two exceptions of S3.

The request id is the `x-amzn-requestid` or `x-amz-request-id` header, or the `RequestId` of an XML
error document. Quote it when you ask AWS about a failed call.

## Retryable errors

`retryable` says whether sending the same request again can succeed. It is `true` for:

- throttling: status 429, and the codes the AWS SDK for Java takes for it, such as
  `ThrottlingException`, `TooManyRequestsException`, `ProvisionedThroughputExceededException`,
  `RequestLimitExceeded`, `LimitExceededException` and `SlowDown`;
- failures of the service itself: status 500, 502, 503 and 504, and the codes `InternalError`,
  `RequestTimeout`, `RequestTimeoutException` and `PriorRequestNotComplete`;
- credentials that ran out: `ExpiredToken` and `ExpiredTokenException`, except from a service whose
  model declares the code as an error of its own, as STS does;
- failures of the transport: `Timeout` and `ConnectionError`. A call that was ended from outside, by
  a `with_timeout` around it or by the cancellation of its task, fails as `Cancelled`, which is not
  retryable. Neither is one that was made when its scope was cancelled already, and was not sent.
- a signature that was refused for its time, where the answer shows that the clock of this machine
  is wrong: `RequestTimeTooSkewed` and its kin, once for a call.
  [A clock that is wrong](/guide/retries-logging#clock-skew) has the rule. *New in 1.7.0.*

It is also `true` for an error the model of the service marks as one another try can
get past (`smithy.api#retryable`), whatever its status, and since 1.7.1 for
`IDPCommunicationError` of AWS STS, which the AWS SDK for Java retries without a mark: see
[What a model marks retryable](/guide/retries-logging#model-marks).

`ChecksumMismatch` is retryable when the answer came whole. `aws.Call.Live` checks such an answer
before it hands it over, beneath the retry layers, so they send the call again. For an answer that
is [read as it arrives](#in-a-stream) the same code is not retryable: the bytes were handed over
before the end could be checked.

Nothing is retried unless a retry layer is in the stack: [`aws.Call.Retry`](/guide/retries-logging),
[`aws.Call.Retry.Adaptive`](/guide/retries-logging#adaptive) or
[`aws.Call.Retry.Simple`](/guide/retries-logging#simple). All three go by this
field, and also read it in
[an error S3 sends after answering 200](/guide/retries-logging#late-errors).

## An error in the middle of an answer {#in-a-stream}

An answer that is [read as it arrives](/guide/streams) can fail after its call has returned. The
failure is then that of the read, `next()` or `read()`, and it is an `aws.Error` like any other:

- A service that ends a stream of events with an error fails the `next()` that meets it, with
  `kind: .Service` and the code of the error, empty where the message names none. `status` is `0`, because the response began as a
  success, and `request_id` is that of the response. Its
  `body` is the payload of the message that carried the error, and
  [`error.of`](#members) reads the members of the error from it.
- A connection that breaks inside a body fails the read as `ConnectionError`, and a wait for more
  that runs out as `Timeout`, after which [the read can be asked again](/guide/streams#waiting).
  Both carry the `request_id` of the response, and no status.
- An event that cannot be read fails as `MalformedEvent`, a `Serialization` error, and so does a
  message that does not say what it is. An event the client does not know is
  [handed over](/guide/streams#events) and no failure.
- A body whose answer stated a checksum fails at its end as `ChecksumMismatch`, a `Transport`
  error with `retryable: false`, when the bytes that were handed over do not have it.
  The `next()` that would have answered `.None` fails, and fails again each time it is asked.
  [Streams](/guide/streams#checked) says what that means for a reader.

`retryable` says whether making the call again can succeed, as for any error. An error the service
sends in a stream comes without a status, so the client goes by the one the model gives that error:
Bedrock's `internalServerException`, a 500 in the model, is as retryable in a stream as it is in the
answer of a call. An error the model marks as retryable is
retryable in a stream whatever that status is: the union of the events says so in
`error_retryable`. `aws.Call.Retry` does not make the call again: it sends one again only until its
response has begun.

## Your own failures

Because `aws.Error` is a structure, your code can fail with one in the same channel:

<<< @/../examples/guide.blood#errors-own{blood}

## At the end of `main`

`describe()` gives one line for a log or for the last `catch` of a program. A program started without
a region prints:

```text
config error NoRegion: set AWS_REGION or AWS_DEFAULT_REGION
```

A service error also has its status and request id in that line.

## Testing how your code handles an error

A fake `aws.Call` can answer with any error, so the paths that are hard to reach against AWS are easy
to test:

<<< @/../examples/guide_tests.blood#test-error{blood}

[Testing your code](/guide/testing) shows the `Scripted` layer this uses.

A fake gives an error its members by giving it the body of
the answer. An error made from a code alone is its variant all the same, with no member set but
the message:

<<< @/../examples/guide_tests.blood#test-error-members{blood}

## What is not there

Each operation's model lists the errors it can answer with. A function's `fails` does not: it says
`aws.Error` whatever the function calls, and nothing in a signature says which errors one operation
has. The doc comment of the operation lists them.

`error.of` gives [the members of an error](#members) for the errors of the whole service, and not
for those of one operation. [Limits](/project/limits#errors) says why, and what is left.
