---
title: Pure emulator helpers
description: The pure aws.emulator package of this fork - protocol claiming, 153-service catalog, router dispatch, SigV4 signing/verification, eventstream framing, and S3 Tables / Iceberg REST helpers with zero capabilities.
---

# Pure emulator helpers (`aws.emulator`)

*Added by the `adonm/blood-aws-sdk` integration fork.* `aws.emulator` is a pure (`caps: []`, zero FFI, zero external dependencies) package of reusable AWS emulator/server building blocks, reconciled from [adonm/blood-aws](https://github.com/adonm/blood-aws) and [blood-floci](https://github.com/adonm/blood-floci) with attribution in [NOTICE](https://github.com/adonm/blood-aws-sdk/blob/main/NOTICE).

The fork preserves the upstream [guizmaii-opensource/blood-aws](https://github.com/guizmaii-opensource/blood-aws) history and release line (base commit `84b962b`, 2.1.0). The existing [adonm/blood-aws](https://github.com/adonm/blood-aws) package remains untouched so DuckBlood's pinned pure SigV4/S3/S3 Tables dependency is unaffected.

## What it contains

- **Protocol and catalog** (`aws.emulator`): `AwsRequest` / `AwsResponse`, `CallerContext`, `QueryParams`, `AwsError` serializers (JSON 1.0/1.1, Query XML, S3 XML, REST JSON), `XmlWriter`, `all_services_catalog()` with 153 services, `claim_protocol` / `WireProtocol` / `ProtocolClaim`.
- **Server dispatch** (`aws.emulator`): `Router`, `Route`, `DispatchResult`, and `error_response_for_claim`; handlers are `fn(AwsRequest) -> AwsResponse` and the first matching protocol/service/operation route wins.
- **SigV4** (`aws.emulator`): `sign_v4` / `presign_v4` (reconciled with adonm/blood-aws), parsing helpers (`parse_authorization`, `parse_presigned`, `extract_sigv4`), hashing helpers, and verification (`verify_header`, `verify_presigned`, `verify_request`, `verify_sigv4`, `Verification`).
- **Eventstream** (`aws.emulator.eventstream`): `Message`, `Header`, `Value`, `encode`, `decode`, streaming `Decoder`, tested against shared AWS SDK/C vectors.
- **S3 Tables / Iceberg REST** (`aws.emulator.s3tables`): `S3TableBucketArn`, endpoint overrides, signed request builders, JSON response parsers, `IcebergRoute` / `parse_iceberg_route`, namespace/primitive/metadata-version helpers, Table S3 config and LoadTable/commit response JSON builders.

## Example

```blood
let router = aws.emulator.Router.new()
    .on(.AwsJson10, "dynamodb", "PutItem", handler)

let result = router.dispatch(move req)
let verdict = aws.emulator.verify_request(req_for_verify, credentials)
```

See [`aws/emulator/README.md`](https://github.com/adonm/blood-aws-sdk/blob/main/aws/emulator/README.md) for the full module/API notes and test commands.

## Testing

```sh
PATH="$HOME/.blood/bin:$PATH" TMPDIR=/home/bazzite/tmp blood test aws.emulator
```