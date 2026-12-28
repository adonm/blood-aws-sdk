---
title: "Amazon CloudFront: signed URLs and signed cookies"
description: Signed URLs and signed cookies for a CloudFront distribution that restricts viewer access, with a canned or a custom policy, signed with the private key of a key pair. What is refused, how it is tested, and what has not met CloudFront.
---

# Amazon CloudFront: signed URLs and signed cookies

*New in 1.5.0.* A CloudFront distribution that restricts viewer access serves a file only to a
request that proves it may have it: with three parameters behind its URL, or with three cookies.
Either is a **policy**, which says what may be read and until when, and a **signature** of that
policy under the private key of a key pair whose public key CloudFront holds.

::: info Where this page has its facts from
What this library writes is held to botocore, byte for byte, and that is checked. What
CloudFront does with it is from the CloudFront Developer Guide, as it read on 2026-12-28, and
each statement links the page it is from. Where this library does something else than the
guide documents, this page says both. Nothing made here has been shown to CloudFront: the
project has no AWS account.
:::

This has nothing to do with the credentials of an account, and nothing to do with
[Signature Version 4](/guide/credentials): the signature is RSA with SHA-1, and the key is yours.
CloudFront documents ECDSA and SHA-256 as well, which this library
[does not make](#documented-not-made).
So it is not made by `aws.Signer`. [`aws.cloudfront_signer`](/reference/api/cloudfront_signer)
makes the URLs and the cookies, and asks a service of its own for the signature:

<<< @/.vitepress/excerpts/cloudfront-keypair.blood

Nothing is sent to make a signed URL or a cookie. This is not the client of the CloudFront API,
which creates distributions and key groups: that one is [generated](/guide/generating), as
`baws add cloudfront`.

## The key pair {#key}

[`aws.crt.CloudFrontKey`](/reference/api/crt#aws-crt-CloudFrontKey) is the key pair over the
[AWS Common Runtime](/reference/shim): it takes the id CloudFront gave the public key, and the
private key as PEM text. Like every layer of `aws.crt` it is provided in `main`, or in the body
of a test, next to `aws.crt.Native`:

<<< @/../examples/guide_tests.blood#cloudfront-key{blood}

It needs no `aws.crt.Live` beside it, and no credentials, region or network. What the private
key may be:

| The PEM text | Is |
|---|---|
| `-----BEGIN RSA PRIVATE KEY-----` | Read: an RSA key in PKCS#1, what `openssl genrsa -traditional` writes |
| `-----BEGIN PRIVATE KEY-----` | Read: an RSA key in PKCS#8, what `openssl genrsa` of OpenSSL 3 writes |
| Either, encrypted with a passphrase (`Proc-Type: 4,ENCRYPTED`, or `BEGIN ENCRYPTED PRIVATE KEY`) | Refused. Decrypt it first: this signer asks for no passphrase |
| `-----BEGIN EC PRIVATE KEY-----`, or a key of ECDSA in PKCS#8 | Refused: the signer signs with RSA only |
| Anything else first: a certificate, a public key, a key in OpenSSH's own format | Refused |
| An RSA key under 2048 or over 4096 bits | Refused, with its length in the message |

The text may hold lines before its first block, and the first block is the one that is read.

**A key that lost its line ends is read too.** A key that went through an environment variable
or a JSON text often arrives on one line: with spaces where the line ends were, with the two
characters `\n` in their place, or with nothing between its parts. All three are read, and so
is a byte order mark in front of the text.

**The key is 2048 to 4096 bits long.** Both bounds are this layer's own, and they are wider
than what CloudFront documents. Use a key of 2048 bits unless you know your signer takes
another:

| | CloudFront documents ([Specify signers](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-trusted-signers.html)) | This library |
|---|---|---|
| A key in a trusted key group, which the guide recommends | "It must be either an SSH-2 RSA 2048 or ECDSA 256 key pair", "in base64-encoded PEM format" | Signs with RSA of 2048 to 4096 bits. Refuses ECDSA |
| A CloudFront key pair of the AWS account, made by the root user | "CloudFront key pairs support 1024, 2048, or 4096-bit keys" | Signs with 2048 and 4096 bits. Refuses 1024 as too weak |
| RSA of 3072 bits | Not named for either | Signs with it. Whether CloudFront takes its public key is not known here |

4096 bits is the longest key aws-c-cal's header names.

A refusal is an `aws.Error` of the kind `Signing` with the code `InvalidRequest`, where the
layer is provided and before any URL is made: the layer signs once with the key to find out.

**No failure quotes the key.** The one part of the text a message repeats is the label of its
first block (`RSA PRIVATE KEY`, `CERTIFICATE`), and only when it looks like a label: capital
letters, digits and spaces, 40 at most. A text whose dashes or line ends were lost, so that the
key stands where a label would, gets a message that says so and repeats nothing. The tests hold
every refusal to that: no message has 16 characters of the key in a row
(<SourceLink path="aws/crt/cloudfront_tests.blood" />).

The key is as much a secret as the credentials of an account are: whoever has it signs URLs for
every file of the distributions that trust its public key. The layer keeps it in the memory of
the program for as long as its block runs.

## A signed URL {#url}

<<< @/../examples/guide_tests.blood#cloudfront-url{blood}

| Function | Policy | Gives |
|---|---|---|
| `url(url, expires)` | Canned: this URL, until `expires` | The URL with `Expires`, `Signature` and `Key-Pair-Id` behind it |
| `url_with_policy(url, policy)` | Custom | The URL with `Policy`, `Signature` and `Key-Pair-Id` behind it |
| `cookies(url, expires)` | Canned | `CloudFront-Expires`, `CloudFront-Signature`, `CloudFront-Key-Pair-Id` |
| `cookies_with_policy(policy)` | Custom | `CloudFront-Policy`, `CloudFront-Signature`, `CloudFront-Key-Pair-Id` |

`url` is the whole URL a viewer asks for, with its query string where it has one: the parameters
are written behind what is there. `expires` is a `std.time.Timestamp`, an instant and not a
number of seconds from now, and the second it is in is what is signed. A time after
2038-01-19T03:14:07Z (second 2147483647) is refused, for the end and for the start of a custom
policy alike: the bound is this library's own and a careful one, the most a signed 32-bit
number holds. CloudFront documents more: `Expires` is
["a 64-bit integer for a date that's no later than 9223372036854775807"](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-creating-signed-url-canned-policy.html).
CloudFront checks the time when the request arrives: a download that began before it goes on,
and a later request, a range request included, fails
([Use signed URLs](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-signed-urls.html)).

With a **canned policy** the policy is not sent: the URL carries `Expires` alone. The guide
says CloudFront "constructs one" for a canned policy and checks the signature against it
([Use signed URLs](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-signed-urls.html)). What
[Create a signed URL using a canned policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-creating-signed-url-canned-policy.html)
says of it:

- **The resource is the URL of the request**, beginning with `http://` or `https://`, with
  your query string and without the parameters of CloudFront, and `DateLessThan` "must match
  the value of the `Expires` query string parameter". So the URL you sign has to be the one
  the viewer sends: write it percent-encoded, as a browser sends it.
- **An unencoded `*` or `?` in the resource is a wildcard**, in a canned policy too: "If these
  characters are not URL-encoded, the signed URL might grant broader access than intended."
  The guide asks for `%2A` and `%3F` where one is part of the name of a file. This library
  writes the URL as it is given and encodes nothing, so that is yours to do.
- **A parameter of your own cannot be named** `Expires`, `Signature`, `Key-Pair-Id` or
  `Hash-Algorithm`, nor `Policy` with a custom policy. This library does not look for one: a
  URL that has one is signed, and CloudFront is not documented to take it.
- **A query string that is added to a signed URL later** makes CloudFront answer 403.
- **The Base64 of a signature and of a policy** has `-` for `+`, `_` for `=` and `~` for `/`,
  which is what `aws.cloudfront_signer.encode` writes.

A URL with a space, a quotation mark, a backslash or a character outside ASCII is refused,
here and in the resource of a custom policy: the statement is written without escapes, so
none of them can stand in it. A URL with a fragment (`#`) is refused by `url` and by
`cookies`: no viewer sends one. Both refusals are this library's own.

Whoever has a signed URL can read the file until it expires, so the URL is a secret for that
long.

## A custom policy {#policy}

A custom policy says what a canned one cannot: a pattern of URLs, a start, and where a request
may come from. It travels with the request, in Base64, so the URL is longer.

<<< @/.vitepress/excerpts/cloudfront-policy.blood

`url_with_policy` does not look whether the policy allows the URL it signs: that is
CloudFront's to refuse. `Policy.statement()` gives the text that is signed.

What the members of a policy mean to CloudFront is from
[Create a signed URL using a custom policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-creating-signed-url-custom-policy.html);
none of it has been tried here:

- **`resource`** is written into the statement as it is. It begins with `http://`, `https://`
  or `*://`. `*` "matches zero or more characters" and `?` "matches exactly one character".
  CloudFront matches the pattern against the URL of the request as it was sent, not decoded,
  and a wildcard matches within one part of it: protocol, domain, path or query string. There
  are exceptions: a `*` at the end of the path also covers the query string, a `*` at the end
  of the domain also covers the path and the query string, and `*` alone "matches any URL".
  So `https://d111111abcdef8.cloudfront.net/training/*` is every file under `training/`, with
  any query string.
- **A policy without a resource** is documented: it lets whoever has the signed URL read "all
  of the files in any distribution that is associated with the key pair". This library does
  not write one: an empty `resource` is refused. Say `*` if that is what you mean.
- **`expires`** is `DateLessThan`, the one condition CloudFront requires. **`starts`** is
  `DateGreaterThan`: access is not allowed "on or before the specified date and time". Both
  are seconds since 1970, written without quotation marks. This library refuses a start that
  is not before the end.
- **`source_ip`** is one address of IP version 4, or one range in CIDR form: the guide takes
  one or the other, and writes one address as `/32`. "IP addresses in IPv6 format ... are not
  supported", and the guide says not to enable IPv6 for a distribution whose policies name
  `IpAddress`. This library refuses an address of IP version 6, and also a number over 255,
  a length over 32 and a number with a zero in front (`010.0.0.1`, which some programs read
  as octal).
- **The order of the conditions** "doesn't matter" to CloudFront. This library writes them in
  the order botocore does.

**The key pair** has its public key in a trusted key group of the distribution, which the
guide recommends, or is a CloudFront key pair of the AWS account, which only the root user of
the account can make and of which an account has two active ones at most. `Key-Pair-Id` is
the ID of the public key in the first case and the ID of the key pair in the second
([Specify signers](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-trusted-signers.html)).

## Signed cookies {#cookies}

Cookies do for many files what a signed URL does for one: a viewer that has them reads every
file the policy covers, and the URLs stay as they are. The usual form is a custom policy over a
path, as `member_cookies` above.

The functions give three names and values, which are the ones of the guide:
`CloudFront-Expires` with a canned policy
([Set signed cookies using a canned policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-setting-signed-cookie-canned-policy.html))
or `CloudFront-Policy` with a custom one
([Set signed cookies using a custom policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-setting-signed-cookie-custom-policy.html)),
with `CloudFront-Signature` and `CloudFront-Key-Pair-Id`. Sending them is the program's: one
`Set-Cookie` header each, since a header holds one name and value. The attributes are not
signed. What the guide says of them
([Use signed cookies](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-signed-cookies.html)):

- **`Domain` and `Path`** are optional. Without `Domain` the cookie goes to the domain of the
  URL and not to its subdomains; with it, to the subdomains too. So say the most precise
  domain you can.
- **`Secure` and `HttpOnly`** are in every example of the guide. Send the `Set-Cookie`
  headers over HTTPS.
- **Leave out `Expires` and `Max-Age`**, so that the browser drops the cookies when it is
  closed. When access ends is said by the policy, not by the cookie.
- **The policy of cookies with a custom policy** is the one of a signed URL, with a resource
  that begins with `http://` or `https://`.

## In a test {#testing}

Code that makes signed URLs `needs { aws.cloudfront_signer.KeyPair }`, and a test provides one of
its own, with no key and no C library:

<<< @/../examples/guide_tests.blood#cloudfront-test{blood}

## How it is checked, and what is not {#checked}

- **The URLs are botocore's, byte for byte.** The tests sign five URLs with a key made for them
  and expect what `CloudFrontSigner` of botocore gives for the same key, id, times and address:
  two with a canned policy, three with a custom one
  (<SourceLink path="aws/crt/cloudfront_tests.blood" />). Each signature in them was made a
  second time with the `openssl` command. The policy statements are held to botocore's as text
  (<SourceLink path="aws/cloudfront_signer_tests.blood" />).
- **The cookies have no such reference.** botocore signs no cookies. Their values are the
  `Expires`, `Policy` and `Signature` of those URLs under CloudFront's names for them.
- **Nothing has met CloudFront.** The project has no AWS account, so no distribution has been
  shown a URL or a cookie made here.
- **The signature is made by aws-c-cal**: with AWS-LC on Linux, with the system's own library
  on macOS and on Windows. The tests have run on Linux x86-64; on the other systems they run in
  CI, and had not when this was written.
- **Not there, of this library's own choosing:** a key behind a passphrase; a key that stays
  in AWS KMS or in another program (a `KeyPair` layer of your own can ask one); and a policy
  with more than the three conditions above.

### What CloudFront documents and this library does not make {#documented-not-made}

- **A key of ECDSA.** "CloudFront supports signed URLs with RSA 2048 and ECDSA 256 key
  signatures" ([Use signed URLs](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-signed-urls.html)),
  and the guide makes such a key with `openssl ecparam -name prime256v1`
  ([Specify signers](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-trusted-signers.html)).
  This library refuses a key of ECDSA.
- **A signature with SHA-256.** A signed URL may end with `Hash-Algorithm=SHA1` or
  `Hash-Algorithm=SHA256`, and cookies may have a fourth one, `CloudFront-Hash-Algorithm`:
  "If you don't specify this parameter, CloudFront defaults to SHA1", and "If you use SHA-256,
  you must include `&Hash-Algorithm=SHA256` in the signed URL"
  ([canned policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-creating-signed-url-canned-policy.html),
  [OpenSSL commands](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-linux-openssl.html)).
  Every signature here is made with SHA-1 and the parameter is left out, which is what the
  guide documents as the default and what botocore's signer does.
  `@aws-sdk/cloudfront-signer` of the AWS SDK for JavaScript writes the parameter when it is
  asked for `SHA256`: so its `sign.ts` had it on 2026-12-28.
- **A policy without a resource**, and **a time after 2038-01-19T03:14:07Z**: see
  [above](#policy).

See [Limits](/project/limits#presigned).
