# `aws.emulator` — pure AWS emulator/server building blocks

`aws.emulator` is the pure (`caps: []`, zero FFI, zero external dependencies) integration package added by the **adonm/blood-aws-sdk** fork of [guizmaii-opensource/blood-aws](https://github.com/guizmaii-opensource/blood-aws). It extracts reusable pieces of an AWS emulator/server into a compact, tested package without `floci_*` dependencies.

The sibling repository [adonm/blood-aws](https://github.com/adonm/blood-aws) is a separate pure SigV4/S3/S3 Tables/multi-cloud package pinned by DuckBlood. It is **not** overwritten, renamed, or depended on here. Because the fork's root package is also named `aws` (with `.Clock`/`.Env`/`.Random` capabilities), the pure helpers below are reconciled/vendored with explicit attribution in [NOTICE](../../NOTICE) so `aws.emulator` can stay at `caps: []`.

## Modules

| Module | What it provides |
|---|---|
| `aws.emulator` (`protocol.blood`, `wire.blood`, `query.blood`, `identity.blood`, `catalog.blood`, `errors.blood`, `xml_writer.blood`) | Transport-independent `AwsRequest` / `AwsResponse`, `CallerContext`, `QueryParams`, `AwsError` JSON/Query/REST/S3 serializers, `XmlWriter`, and the 153-service canonical catalog (`all_services_catalog`, `ServiceMeta`). |
| `aws.emulator` (`sigv4.blood`) | AWS SigV4 signing (`sign_v4`, `presign_v4`) reconciled with adonm/blood-aws, plus parsing/verification (`parse_authorization`, `parse_presigned`, `extract_sigv4`, `compute_sigv4_signature`, `verify_header`, `verify_presigned`, `verify_request`, `verify_sigv4`, `Verification`). |
| `aws.emulator` (`dispatch.blood`) | Pure protocol claimer (`claim_protocol`, `WireProtocol`, `ProtocolClaim`) and `Router` / `Route` / `DispatchResult` for routing claimed operations to `fn(AwsRequest) -> AwsResponse` handlers, with protocol-appropriate `UnknownOperationException` fallbacks. |
| `aws.emulator.eventstream` (`eventstream.blood`) | `application/vnd.amazon.eventstream` frame codec: `Message`, `Header`, `Value`, `encode`, `decode`, streaming `Decoder`, with AWS SDK/C test vectors. |
| `aws.emulator.s3tables` (`s3tables.blood`) | AWS S3 Tables ARN/endpoint/request builders, JSON response parsers, Iceberg REST route parser, namespace/primitive/metadata-version helpers, and Table S3 config / LoadTable / commit response JSON builders. |
| `aws.emulator` (`json_util.blood`) | Small `std.json.Value` parsing/access helpers used by tests and callers. |

## Usage

Claim a request and dispatch it:

```blood
let router = aws.emulator.Router.new()
    .on(.AwsJson10, "dynamodb", "PutItem", put_item_handler)
    .any_protocol("s3", "*", s3_handler)

let result = router.dispatch(move req)
if result.matched {
    // result.claim: ProtocolClaim, result.response: AwsResponse
}
```

Verify an incoming SigV4 request:

```blood
let creds = aws.emulator.Credentials {
    access_key_id: "AKIDEXAMPLE"
    secret_access_key: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
}
let verdict = aws.emulator.verify_request(req, creds)
if !verdict.ok {
    // verdict.reason, verdict.canonical_request, verdict.string_to_sign
}
```

Sign and presign:

```blood
let signed = aws.emulator.sign_v4(
    aws.emulator.SigV4Request {
        method: "GET"
        service: "s3"
        aws_region: "us-east-1"
        host: "examplebucket.s3.amazonaws.com"
        path: "/test.txt"
        amz_date: "20130524T000000Z"
    },
    creds,
)
assert signed.signed_headers == "host;x-amz-content-sha256;x-amz-date"
```

S3 Tables request + Iceberg REST route:

```blood
let arn = aws.emulator.s3tables.S3TableBucketArn.parse(
    "arn:aws:s3tables:us-east-1:123456789012:bucket/lake",
)?
let route = aws.emulator.s3tables.parse_iceberg_route(
    .Get,
    aws.emulator.s3tables.iceberg_load_table_path(arn, "analytics", "events"),
)
assert route is .Some(r) && r.op is .LoadTable
```

## Verification and tests

Targets Blood 0.0.28. From the repository root:

```sh
PATH="$HOME/.blood/bin:$PATH" TMPDIR=/home/bazzite/tmp blood check
PATH="$HOME/.blood/bin:$PATH" TMPDIR=/home/bazzite/tmp blood test aws.emulator
PATH="$HOME/.blood/bin:$PATH" TMPDIR=/home/bazzite/tmp blood lint
```

`aws.emulator` has unit tests for official AWS SigV4 header and presigned test vectors, signature tampering detection, protocol claiming across all wire families, dispatch matches/misses, eventstream framing and test vectors, S3 Tables builders/parsers, Iceberg REST route parsing, and metadata/response JSON helpers.

## Provenance and license

Apache-2.0. This package is part of a narrow integration fork of [guizmaii-opensource/blood-aws](https://github.com/guizmaii-opensource/blood-aws) (upstream base commit `84b962b`, release 2.1.0, preserving upstream git history and `LICENSE`/`NOTICE`). Portions reconcile pure helpers from [adonm/blood-aws](https://github.com/adonm/blood-aws) and [blood-floci](https://github.com/adonm/blood-floci), both Apache-2.0; see [NOTICE](../../NOTICE).