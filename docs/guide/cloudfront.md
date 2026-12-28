---
title: "Amazon CloudFront: signed URLs and signed cookies"
description: Signed URLs and signed cookies for a CloudFront distribution that restricts viewer access, with a canned or a custom policy, signed with the private key of a key pair. What is refused, how it is tested, and what has not met CloudFront.
---

# Amazon CloudFront: signed URLs and signed cookies

*New in 1.5.0.* A CloudFront distribution that restricts viewer access serves a file only to a
request that proves it may have it: with three parameters behind its URL, or with three cookies.
Either is a **policy**, which says what may be read and until when, and a **signature** of that
policy under the private key of a key pair whose public key CloudFront holds.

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

The text may hold lines before its first block, and the first block is the one that is read. A
key of 1024 to 4096 bits is signed with; CloudFront takes a public key of 2048 bits. A refusal
is an `aws.Error` of the kind `Signing` with the code `InvalidRequest`, where the layer is
provided and before any URL is made: the layer signs once with the key to find out. No failure
quotes the key.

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
number of seconds from now, and the second it is in is what is signed.

With a **canned policy**, CloudFront writes the policy again from the request it gets, and
compares signatures. So the URL has to be the one the viewer sends, character for character:
write it percent-encoded, as a browser sends it. That is also why a URL with a space, a
quotation mark, a backslash or a character outside ASCII is refused, here and in the resource
of a custom policy.

Whoever has a signed URL can read the file until it expires, so the URL is a secret for that
long.

## A custom policy {#policy}

A custom policy says what a canned one cannot: a pattern of URLs, a start, and where a request
may come from. It travels with the request, in Base64, so the URL is longer.

<<< @/.vitepress/excerpts/cloudfront-policy.blood

`url_with_policy` does not look whether the policy allows the URL it signs: CloudFront refuses
a request its policy does not cover. `Policy.statement()` gives the text that is signed.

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
- **Not there:** a key of ECDSA, a key behind a passphrase, a key that stays in AWS KMS or in
  another program (a `KeyPair` layer of your own can ask one), and a policy with more than the
  three conditions above.

See [Limits](/project/limits#presigned).
