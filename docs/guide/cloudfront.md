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
CloudFront does with it is not: the project has no AWS account, and the CloudFront Developer
Guide could not be opened from where this was written. Where this page says what CloudFront
does, it says so from memory of that guide and from what botocore writes, and marks it with
"as far as we know".
:::

This has nothing to do with the credentials of an account, and nothing to do with
[Signature Version 4](/guide/credentials): the signature is RSA with SHA-1, and the key is yours.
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

**The key is 2048 to 4096 bits long.** Both bounds are this layer's own. A shorter key is too
weak to sign with, and as far as we know 2048 bits is what CloudFront asks of an RSA key: that
is from memory of its Developer Guide, and has not been checked against the guide or against
CloudFront. 4096 bits is the longest key aws-c-cal's header names.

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
number holds. Which times CloudFront takes is not known here.

With a **canned policy** the policy is not sent: the URL carries `Expires` alone, as botocore
writes it. As far as we know, CloudFront writes the policy again from the request it gets and
checks the signature against that, so the URL has to be the one the viewer sends, character
for character: write it percent-encoded, as a browser sends it. A URL with a space, a quotation
mark, a backslash or a character outside ASCII is refused, here and in the resource of a
custom policy: the statement is written without escapes, so none of them can stand in it. A
URL with a fragment (`#`) is refused by `url` and by `cookies`: no viewer sends one.

Whoever has a signed URL can read the file until it expires, so the URL is a secret for that
long.

## A custom policy {#policy}

A custom policy says what a canned one cannot: a pattern of URLs, a start, and where a request
may come from. It travels with the request, in Base64, so the URL is longer.

<<< @/.vitepress/excerpts/cloudfront-policy.blood

`url_with_policy` does not look whether the policy allows the URL it signs: that is
CloudFront's to refuse. `Policy.statement()` gives the text that is signed.

What the three members of a policy mean to CloudFront is, again, as far as we know, from
memory of its Developer Guide, and none of it has been tried:

- **`resource`** is written into the statement as it is. CloudFront is said to read `*` as any
  run of characters and `?` as one, and to compare the pattern with the URL of the request, its
  query string included.
- **`source_ip`** is one address of IP version 4, or a range in CIDR form. This library refuses
  anything else: a number over 255, a length over 32, a number with a zero in front
  (`010.0.0.1`, which some programs read as octal), and an address of IP version 6, which
  CloudFront is said not to take in a policy.
- **The key pair** has its public key in a key group of the distribution, or, the older way,
  is a CloudFront key pair of the AWS account. `Key-Pair-Id` is the id of the public key in the
  first case.

## Signed cookies {#cookies}

Cookies do for many files what a signed URL does for one: a viewer that has them reads every
file the policy covers, and the URLs stay as they are. The usual form is a custom policy over a
path, as `member_cookies` above.

The functions give three names and values. Sending them is the program's: one `Set-Cookie`
header each, with the attributes it chooses. Those are not signed, and decide where a browser
sends the cookies, so `Domain` and `Path` should cover the distribution and no more, with
`Secure` and `HttpOnly`.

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
- **Not there:** a key of ECDSA; a signature with SHA-256 (`Hash-Algorithm=SHA256` behind a
  URL and the cookie `CloudFront-Hash-Algorithm`, which `@aws-sdk/cloudfront-signer` of the AWS
  SDK for JavaScript writes when it is asked for the algorithm `SHA256`: so its `sign.ts` had
  it on 2026-12-28. Every signature here is made with SHA-1, which is that signer's default
  and the only one botocore's makes); a key behind a passphrase; a key that stays in AWS KMS or in another
  program (a `KeyPair` layer of your own can ask one); and a policy with more than the three
  conditions above.

See [Limits](/project/limits#presigned).
