---
title: "Amazon CloudFront: signed URLs and signed cookies"
description: Signed URLs and signed cookies for a CloudFront distribution that restricts viewer access, with a canned or a custom policy, signed with a private key of RSA or of ECDSA over SHA-1 or SHA-256. What is refused, how it is tested, and what a distribution of CloudFront took.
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
guide documents, this page says both. One distribution has been shown what is made here, in
the part `cloudfront` of the [proof on AWS](/project/aws-proof#ran), which passed: [How it is checked](#checked) says what it
took and what it refused.
:::

This has nothing to do with the credentials of an account, and nothing to do with
[Signature Version 4](/guide/credentials): the key is yours, [of RSA or of ECDSA](#key), and
the signature is over SHA-1 unless you ask for [SHA-256](#hash).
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

It needs no `aws.crt.Live` beside it, and no credentials, region or network. The key is one of
the two kinds the guide asks for: "It must be either an SSH-2 RSA 2048 or ECDSA 256 key pair",
"in base64-encoded PEM format"
([Specify signers](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-trusted-signers.html)).
What the private key may be:

| The PEM text | Is |
|---|---|
| `-----BEGIN RSA PRIVATE KEY-----` | Read: an RSA key in PKCS#1, what `openssl genrsa -traditional` writes |
| `-----BEGIN EC PRIVATE KEY-----` | Read: a key of ECDSA on P-256 in SEC 1, what the guide's `openssl ecparam -name prime256v1 -genkey -noout` writes, with its public key or without it (`openssl ec -no_public`). *ECDSA is new in 1.5.0* |
| `-----BEGIN PRIVATE KEY-----` | Read: either kind in PKCS#8, what `openssl genrsa` of OpenSSL 3 and `openssl pkcs8 -topk8 -nocrypt` write |
| Any of them, encrypted with a passphrase (`Proc-Type: 4,ENCRYPTED`, or `BEGIN ENCRYPTED PRIVATE KEY`) | Refused. Decrypt it first: this signer asks for no passphrase |
| `-----BEGIN EC PARAMETERS-----` first, which `openssl ecparam -genkey` writes in front of the key without `-noout` | Refused, with a message that says so: take that block out |
| A key of ECDSA on another curve (P-384, secp256k1) | Refused, and the message names the curve: CloudFront documents ECDSA 256 alone |
| A key of ECDSA whose document is damaged: its public key is not the one of its private key, as after one changed character | Refused where the layer is provided. Such a key never signs |
| `-----BEGIN EC PRIVATE KEY-----` that names no curve | Refused: OpenSSL does not read it either. The same key in PKCS#8, which names the curve outside, is read |
| A block that holds more than one key: bytes after the key, or the Base64 of a key twice | Refused, for RSA and for ECDSA |
| Anything else first: a certificate, a public key, a key in OpenSSH's own format | Refused |
| An RSA key under 2048 or over 4096 bits | Refused, with its length in the message |

The text may hold lines before its first block, and the first block is the one that is read.

**A key of ECDSA is read the same way on every system.** This library reads the document of
such a key itself, in the C file of the binding, and hands the library of the system the
private number alone. aws-c-cal has a reader of its own, which is not used: what it makes of
a document differs between Linux, macOS and Windows (see [what is checked](#checked)). So
what the table says holds on all three. Three more things are read: a private number written
with fewer than 32 bytes, where its leading zeros were left out, or with 33, one zero in
front; and a key in PKCS#8 with attributes behind it. And three more are refused: a private
number that is zero or not below the order of the curve, a public key written as a
compressed point (`openssl ec -conv_form uncompressed` writes it in full), and a curve that
is written out instead of named. When the document holds the public key, each signature is
verified under it before it is handed out, which is how a damaged document is told.

**A key that lost its line ends is read too.** A key that went through an environment variable
or a JSON text often arrives on one line: with spaces where the line ends were, with the two
characters `\n` in their place, or with nothing between its parts. All three are read, and so
is a byte order mark in front of the text.

**A key of RSA is 2048 to 4096 bits long.** Both bounds are this layer's own, and they are
wider than what CloudFront documents. Use a key of 2048 bits unless you know your signer takes
another:

| | CloudFront documents ([Specify signers](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-trusted-signers.html)) | This library |
|---|---|---|
| A key in a trusted key group, which the guide recommends | "It must be either an SSH-2 RSA 2048 or ECDSA 256 key pair", "in base64-encoded PEM format" | Signs with RSA of 2048 to 4096 bits, and with ECDSA on P-256 |
| A CloudFront key pair of the AWS account, made by the root user | "CloudFront key pairs support 1024, 2048, or 4096-bit keys" | Signs with 2048 and 4096 bits. Refuses 1024 as too weak |
| RSA of 3072 bits | Not named for either | Signs with it. Whether CloudFront takes its public key is not known here |

4096 bits is the longest key aws-c-cal's header names.

**A signature with a key of ECDSA is another each time.** ECDSA signs with a random number,
so the same URL signed twice is two different texts, and both are good. With a key of RSA the
same URL is the same text. The signature of ECDSA is written as the DER document of its two
numbers, which is what `openssl dgst -sign` writes for such a key and what the guide's
[OpenSSL commands](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-linux-openssl.html)
give: "The private key signature can be either RSA 2048 or ECDSA 256". It is about 96
characters in a URL, where the signature of RSA 2048 is 344.

A refusal is an `aws.Error` of the kind `Signing` with the code `InvalidRequest`, where the
layer is provided and before any URL is made: the layer signs once with the key to find out.

**No failure quotes the key**, of RSA or of ECDSA. The one part of the text a message repeats is
the label of its first block (`RSA PRIVATE KEY`, `CERTIFICATE`), and only when it looks like a
label: capital letters, digits and spaces, 40 at most. A text whose dashes or line ends were lost, so that the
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

Each takes the hash as one more argument, [`.Sha256`](#hash), and signs over SHA-1 without it.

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
- **An unencoded `*` or `?` in the resource is a wildcard**, in a canned policy too: "If the
  URL for your resource contains an asterisk (`*`) or question mark (`?`) character (for
  instance, in the object key name), you must URL-encode those characters (`%2A` for `*` and
  `%3F` for `?`). This is because CloudFront interprets unencoded `*` and `?` characters as
  wildcard characters in the resource path. If these characters are not URL-encoded, the
  signed URL might grant broader access than intended." So `url`, `cookies` and
  `canned_policy` **refuse a URL with a `*`**, and one with **a second `?`**, behind the one
  that begins its query string: write `%2A` and `%3F`, or use a [custom policy](#policy) for
  a pattern. The first `?` is no wildcard: the guide's own example of a resource is
  `https://d111111abcdef8.cloudfront.net/images/horizon.jpg?size=large&license=yes`. This
  library encodes nothing itself. The guide says this of a signed URL; the statement of
  canned cookies is the same one, and is held to the same here.
- **A `?` with nothing behind it is refused** too, with a canned policy: "If you have no
  query string parameters, omit the question mark."
- **A parameter of your own cannot be named as one of CloudFront's.** With a canned policy:
  "Your query string parameters can't be named `Expires`, `Signature`, `Key-Pair-Id`, or
  `Hash-Algorithm`"; with a custom one: "`Policy`, `Signature`, `Key-Pair-Id`, or
  `Hash-Algorithm`"
  ([custom policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-creating-signed-url-custom-policy.html)).
  `url` and `url_with_policy` **refuse a URL that has one of the five**, each for both kinds
  of policy, since `Expires` or `Policy` is how a URL says which kind it was signed with.
  A name is refused more widely than the guide writes it: in any capitals (`expires`), with
  percent-encoded letters (`%45xpires`, `Key%2DPair%2DId`), and behind a `;` in place of an
  `&`. CloudFront documents no rule on the case of these names, nor on the other two: this
  is the library's caution, not a rule of CloudFront. A parameter of yours that is refused
  so needs another name.
- **A URL begins with `http://` or `https://`.** Of the resource of a canned policy the guide
  says: "The value must begin with `http://` or `https://`." `url`, `url_with_policy`,
  `cookies` and `canned_policy` **refuse a URL that begins otherwise**, as one without its
  scheme (`d111111abcdef8.cloudfront.net/a.jpg`) or with the scheme in capitals: it would be
  signed and would match no request.
- **A query string that is added to a signed URL later** makes CloudFront answer 403.
- **The Base64 of a signature and of a policy** has `-` for `+`, `_` for `=` and `~` for `/`,
  which is what `aws.cloudfront_signer.encode` writes.

A URL with a space, a quotation mark, a backslash or a character outside ASCII is refused,
here and in the resource of a custom policy: the statement is written without escapes, so
none of them can stand in it. A URL with a fragment (`#`) is refused by `url` and by
`cookies`: no viewer sends one. These two refusals are this library's own; the ones in the
list above are the guide's rules, held to before anything is signed. Every refusal is an
`aws.Error` of the kind `Signing` with the code `InvalidRequest`.

Whoever has a signed URL can read the file until it expires, so the URL is a secret for that
long.

## A custom policy {#policy}

A custom policy says what a canned one cannot: a pattern of URLs, a start, and where a request
may come from. It travels with the request, in Base64, so the URL is longer.

<<< @/.vitepress/excerpts/cloudfront-policy.blood

`url_with_policy` does not look whether the policy allows the URL it signs: that is
CloudFront's to refuse. Nor does it refuse a `*` in that URL, as `url` does: with a custom
policy the resource of the policy says what may be read, not the URL. `Policy.statement()`
gives the text that is signed.

What the members of a policy mean to CloudFront is from
[Create a signed URL using a custom policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-creating-signed-url-custom-policy.html);
none of it has been tried here:

- **`resource`** is written into the statement as it is. "The value must begin with
  `http://`, `https://`, or `*://`", and it "can omit the protocol section and start with an
  asterisk in the domain section", as `*example.com`. So this library **refuses a resource
  that begins with none of `http://`, `https://` and `*`**: `example.com/*`, `/images/*` or
  `HTTPS://...` would be signed and would match no request. `*` "matches zero or more characters" and `?` "matches exactly one character".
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

## SHA-256 {#hash}

*New in 1.5.0.* CloudFront takes a signature over SHA-1 or over SHA-256, and takes it for one
over SHA-1 unless it is told. The guide, of `Hash-Algorithm` in a signed URL: "Supported
values are `SHA1` and `SHA256`. If you don't specify this parameter, CloudFront defaults to
`SHA1`"
([canned policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-creating-signed-url-canned-policy.html));
"If you use SHA-256, you must include `&Hash-Algorithm=SHA256` in the signed URL"
([custom policy](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-creating-signed-url-custom-policy.html));
and, of cookies: "You can optionally include a fourth name-value pair,
`CloudFront-Hash-Algorithm`"
([signed cookies](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-setting-signed-cookie-canned-policy.html)).

The hash is the last argument of each of the four functions, an
`aws.cloudfront_signer.Hash`, and `.Sha1` unless it is said:

<<< @/../examples/guide_tests.blood#cloudfront-sha256{blood}

| | `.Sha1`, or nothing | `.Sha256` |
|---|---|---|
| A signed URL ends with | `&Key-Pair-Id=..` | `&Key-Pair-Id=..&Hash-Algorithm=SHA256`: last, as in the guide's example |
| Signed cookies | Three | Four: `CloudFront-Hash-Algorithm` with the value `SHA256` is the last |
| The key pair is asked for | `KeyPair.sign(message, .Sha1)` | `KeyPair.sign(message, .Sha256)` |

What is signed is the same policy statement either way: the hash is no part of it. With SHA-1
nothing is added, so the URL is still the one botocore's `CloudFrontSigner` gives, which knows
no other hash. `getSignedUrl` and `getSignedCookies` of `@aws-sdk/cloudfront-signer`, of the
AWS SDK for JavaScript, write the same parameter and the same cookie when they are asked for
`SHA256`, and neither for `SHA1`: so its `sign.ts` had it on 2026-12-28. Both hashes go with
both kinds of key: for a signed URL the guide says "Use the SHA-1 or SHA-256 hash function and
the generated RSA or ECDSA private key to hash and sign the policy statement". Its two pages
on cookies say "the SHA-1 or SHA-256 hash function and RSA" in that place, and its page on
signers asks for the same key pairs for URLs and for cookies: whether CloudFront takes cookies
signed with ECDSA was not tried, like everything else here.

## Signed cookies {#cookies}

Cookies do for many files what a signed URL does for one: a viewer that has them reads every
file the policy covers, and the URLs stay as they are. The usual form is a custom policy over a
path, as `member_cookies` above.

The functions give three names and values, or four [with SHA-256](#hash), which are the ones
of the guide:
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

- **With a key of RSA the URLs are botocore's, byte for byte.** The tests sign five URLs with
  a key made for them and expect what `CloudFrontSigner` of botocore gives for the same key,
  id, times and address: two with a canned policy, three with a custom one
  (<SourceLink path="aws/crt/cloudfront_tests.blood" />). Each signature in them was made a
  second time with the `openssl` command. The policy statements are held to botocore's as text
  (<SourceLink path="aws/cloudfront_signer_tests.blood" />).
- **Over SHA-256 the signatures are botocore's too**, from an RSA signer that was told to hash
  with SHA-256, and again the bytes `openssl dgst -sha256 -sign` gives. Where
  `Hash-Algorithm=SHA256` stands has no reference that was run: botocore knows no such
  parameter. It is where the guide's example has it and where the source of
  `@aws-sdk/cloudfront-signer` writes it.
- **With a key of ECDSA each signature is verified, not compared**, since it is another each
  time: the tests verify every signature, of a message and of the statement of each URL and
  cookie, under the public key that `openssl` wrote out for the test key, over the hash that
  was asked for, and check that it is no signature of another message or over the other hash.
  aws-c-cal verifies there. Outside it, on Linux x86-64 on 2026-12-28, the `cryptography`
  package of Python verified: 640 signatures the shim made with 21 keys, in SEC 1 and in
  PKCS#8, with the public key and without, the private number written with 32 bytes, with
  fewer and with 33, over both hashes; the signature of each of 4,085 documents that were
  still read out of 120,000 changed ones, under the public key of the number the document
  held; and, before the reader was rewritten, 18 URLs and sets of cookies made through this
  library.
- **The document of a key of ECDSA is read by this library, not by aws-c-cal.** aws-c-cal
  1.0.0 has a reader, `aws_ecc_key_pair_new_from_asn1`, and it is not called. Handed a document
  without its public key, it does not do the same on every system: on Linux it refuses one
  in SEC 1, and for one in PKCS#8 it makes a new key pair, which would sign with a key of
  chance; on macOS and Windows it takes both, which is how CI came upon it. On
  Linux it also loses 176 bytes each time it is handed a private number that is none of the
  curve or a public key that is no point of it. It never compares the public key with the
  private one, takes a private number of exactly 32 bytes only, and does not mind what
  follows the document. The reader of this library is some 300 lines of C that take DER and
  nothing wider; it was run under AddressSanitizer and LeakSanitizer on those 120,000
  changed documents, and lost and overran nothing. What is still aws-c-cal's: making a key
  from the 32 bytes of a private number, signing, making a key from the two coordinates of a
  public point, and verifying. The first two are what Signature Version 4A does on every
  system.
- **The cookies have no such reference.** botocore signs no cookies. Their values are the
  `Expires`, `Policy` and `Signature` of those URLs under CloudFront's names for them.
- **One distribution has taken them.** In the part `cloudfront` of the [proof on AWS](/project/aws-proof#ran), which
  passed, `curl` got a file from a distribution with each of sixteen: a signed URL and signed
  cookies, with a canned and a custom policy, over SHA-1 and over SHA-256, under a key of RSA
  and one of ECDSA. It was answered 403 with what was past its time, signed for another file
  or another site, or not signed. A policy with an address or a start time was not tried.
- **The signature is made by aws-c-cal**: with AWS-LC on Linux, with the Security framework on
  macOS and with BCrypt on Windows. The tests have run on Linux x86-64; on the other systems
  they run in CI. That matters most for ECDSA, which is new: that the two other libraries
  sign with such a key over a SHA-1 as over a SHA-256, and verify under a public point, was
  read in the source of aws-c-cal 1.0.0. Which documents are read does not depend on the
  system any more; the arithmetic does.
- **Not there, of this library's own choosing:** a key behind a passphrase; a key that stays
  in AWS KMS or in another program (a `KeyPair` layer of your own can ask one, and is told
  the hash); and a policy with more than the three conditions above.

### What CloudFront documents and this library does not make {#documented-not-made}

- **A policy without a resource**, and **a time after 2038-01-19T03:14:07Z**: see
  [above](#policy).
- **`Hash-Algorithm=SHA1` written out.** The guide allows it; this library leaves the
  parameter and the cookie out for SHA-1, which CloudFront documents as what it then takes
  the signature for, and which keeps the URL the one botocore writes.

See [Limits](/project/limits#presigned).
