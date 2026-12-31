---
title: Credentials
description: The default credential chain, SSO and login profiles, static keys, a provider of your own, operations sent without a signature and services that take a bearer token.
---

# Credentials

Almost every request is signed with Signature Version 4, so a stack needs something that provides
`aws.CredentialsProvider`. There are two ready-made answers, and the service is small enough to write
a third. The exceptions come last: the operations [sent without a signature](#unsigned), and the
services that take [a bearer token](#bearer).

<<< @/.vitepress/excerpts/credentials.blood

## The default chain

`aws.crt.Live(options)` provides credentials from the default provider chain of the AWS Common
Runtime. It looks at:

- the environment: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and, for temporary credentials,
  `AWS_SESSION_TOKEN`. The account that `AWS_ACCOUNT_ID`
  names is taken with them: [The account of the credentials](#account);
- a profile in `~/.aws`: static keys, `role_arn`, `credential_process`;
- a profile that signs in through [IAM Identity Center or `aws login`](#sso);
- a web identity token;
- a container role, or the role of the instance.

Nothing in the program names a source. The same binary runs on a laptop with a profile and in a
container with a role.

The list is in the order the chain asks, and the first source that has credentials is the answer.
So keys in the environment come before a profile, also before the one `AWS_PROFILE` names: with
`AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` set, `AWS_PROFILE` selects the profile the region
and an IAM Identity Center session are read from, and its credentials are not asked for. That is
the order of the AWS CLI and of the AWS SDKs
([Precedence of settings](https://docs.aws.amazon.com/sdkref/latest/guide/settings-reference.html#precedenceOfSettings):
"If you configure an environment variable with a setting and value, it would override that setting
in both the `credentials` and `config` files"). A program that wants a profile whatever the
environment holds [names it](#profile).

Resolution is bounded by `credentials_timeout_ms` of [`aws.crt.Options`](/guide/configuration#aws-crt-options),
because it may have to ask a metadata service or STS. When the chain finds nothing, or does not answer
in time, a call fails with a `Credentials` error, code `NoCredentials`, which
[`aws.Call.Retry`](/guide/retries-logging) does not send again.

What the chain fetches goes through the [proxy the environment names](/guide/configuration#proxies),
like every other request. On a machine that sets a proxy variable, keep the metadata addresses out of
it with `NO_PROXY=169.254.169.254,169.254.170.2,169.254.170.23`, or the role of an instance, of a
container or of a pod is asked for through the proxy. The three are the instance metadata service, the
container credentials of ECS and EKS Pod Identity; [Proxies](/guide/configuration#proxies) has their
addresses of IP version 6.

### A profile the program names {#profile}

*New in 1.7.0.* `aws.crt.Options.profile` names the profile of the shared files to take credentials
from:

<<< @/../examples/guide.blood#creds-profile{blood}

Such a profile is asked first. The keys of the environment do not come before it, and `AWS_PROFILE`
is not read. This is what the AWS SDKs do with a profile named in code, and the AWS CLI with
`--profile`: botocore takes the environment out of its chain for it, and the AWS SDK for Go resolves
the profile before it looks at the keys of the environment. What the default chain asks after a
profile is still asked after this one, and its [IAM Identity Center session or `aws login`](#sso)
is used as for a profile the environment selects, with the bearer token of that session.
[`Options.config()`](/guide/configuration#profile-region) reads the region of the same profile.

It is also the one way to a profile that assumes a role with the keys of the environment:

```ini
[profile deploy]
role_arn = arn:aws:iam::111122223333:role/deploy
credential_source = Environment
```

Selected by `AWS_PROFILE`, this profile is never reached: the chain stops at the keys of the
environment, which is the documented order, and without them the profile has nothing to assume its
role with. Named in the options, the profile is asked first, takes `AWS_ACCESS_KEY_ID` and
`AWS_SECRET_ACCESS_KEY` as its source, and the credentials are those of the role.

### A role a profile assumes {#assume-role}

A profile with `role_arn` is resolved by the CRT's profile provider, which calls `AssumeRole` of
STS and keeps the credentials of the role. Of the settings the AWS SDKs share for it
([Assume role credential provider](https://docs.aws.amazon.com/sdkref/latest/guide/feature-assume-role-credentials.html)):

| Setting | |
|---|---|
| `role_arn`, `source_profile`, `role_session_name`, `external_id` | Read |
| `credential_source` | Read: `Environment`, `Ec2InstanceMetadata`, `EcsContainer`. `Environment` needs a [profile the program names](#profile) |
| `web_identity_token_file` | Read |
| `duration_seconds` | Not read. The session of the role lasts 900 seconds, the shortest STS gives, and is asked for again before it ends. The AWS SDKs for C++ and for Java 2.x do not read it either |
| `mfa_serial` | Not read: nothing here asks for a code |

Session tags have no setting in a profile, in any SDK. A program that needs a longer session, tags
or a policy for the session calls `AssumeRole` itself with the generated client `aws.sts`, and hands
the answer to [`aws.CredentialsProvider.Static`](#keys-the-program-holds) or to
[a provider of its own](#a-provider-of-your-own).

Temporary credentials are kept until five minutes before they end, and for a quarter of an hour at
most, and then asked for again. Neither time is a setting, here or in the CRT. The AWS SDKs do not
make them one either
([Credential refresh behavior](https://docs.aws.amazon.com/sdkref/latest/guide/feature-credential-refresh.html):
"This behavior does not add settings for configuring the refresh windows").

### IAM Identity Center (SSO) and `aws login` profiles {#sso}

A profile that signs in through IAM Identity Center, or through `aws login`, gives credentials
through `aws.crt.Live` like any other profile. Nothing changes in the program. The profile is the
one `AWS_PROFILE` names, or `default`:

```ini
[profile dev]
sso_session = my-sso
sso_account_id = 111122223333
sso_role_name = Reader
region = eu-west-1

[sso-session my-sso]
sso_region = us-east-1
sso_start_url = https://example.awsapps.com/start
```

Sign in once with `aws sso login --profile dev`, or with `aws login` for a profile that has a
`login_session`. The program then reads what the AWS CLI cached.

**What decides.** aws-c-auth {{ $facts.crt.find((l) => l.name === 'aws-c-auth').tag }} has a
provider for each kind of session, and its profile provider does not reach them. The shim reads the
profile and builds the chain for it, in the order botocore and the AWS CLI read a profile:

| The profile has | Where the credentials come from |
|---|---|
| keys in the environment, whatever the profile says | The environment, as in the default chain |
| `role_arn` | The CRT's default chain, which assumes the role. See [what is not supported](#sso-not-supported) |
| `sso_account_id` or `sso_role_name` | IAM Identity Center, also when the profile has static keys beside them, in either file |
| `login_session`, and no `aws_access_key_id` in the credentials file | The session of `aws login`, also when the config file has static keys for the profile |
| `login_session`, and an `aws_access_key_id` in the credentials file | Those keys |
| none of these | The CRT's default chain, as before |

`AWS_WEB_IDENTITY_TOKEN_FILE` with `AWS_ROLE_ARN` in the environment comes before the session of a
profile: such a program gets the default chain.

For a profile that signs in through a session, the chain is the environment and then that session,
and nothing after it. A session that gives no credentials fails the call. The instance metadata
service is not asked instead, which on a laptop would be a wait of seconds for an answer that says
nothing of the session. The credentials are kept until they are about to expire, and for fifteen
minutes at most, as the default chain keeps its own.

**Renewal.** The access token of an IAM Identity Center session lasts some hours. `aws sso login`
leaves a refresh token beside it for a session declared with `sso_session`, and the shim renews with
it, as the AWS SDKs do:

- A token that has expired is renewed before credentials are asked for again: `CreateToken` of SSO
  OIDC, with the refresh token. The new token is written back to the cache file, where the AWS CLI
  and the other SDKs find it.
- One caller renews at a time, and the others wait for it. After an attempt none is made for a
  minute, whatever came of it.
- The cache file is read again when it was written again, by a login or by the AWS CLI, so a login
  in another terminal is seen by the next call.
- A login that another program finishes while a renewal is under way is not written over.
- A cache directory that cannot be written does not cost the token: it is kept in memory and used
  until it expires. Credentials cannot be had with it, since the CRT's provider reads the file, and
  the error says so.
- A profile of the older form, with `sso_start_url` and `sso_region` of its own and no
  `sso_session`, gives credentials while its token holds. It has no refresh token.

An `aws login` session is renewed by the CRT's provider, which writes the refresh token it gets
back to its cache.

**What you see when a session has ended.** The call fails with a `Credentials` error, code
`NoCredentials`, which no retry layer sends again. The message names the command to run:

```text
the token of the IAM Identity Center session `my-sso` (profile `dev`) expired at 2026-12-26T09:00:00Z: run `aws sso login --profile dev`
the token of the IAM Identity Center session `my-sso` (profile `dev`) is not in the cache: run `aws sso login --profile dev`
the token of the IAM Identity Center session `my-sso` (profile `dev`) expired at 2026-12-26T09:00:00Z, and could not be renewed: the registration of its client has expired too: run `aws sso login --profile dev`
IAM Identity Center gave no credentials for the role of the profile (sso_account_id, sso_role_name): ...
the `aws login` session of the profile (login_session) gave no credentials: ...
```

The first three say that the session is over. The fourth comes when the token holds and IAM
Identity Center still gives no credentials: the rest of the message is the CRT's reason, the network
or a role the session may not take. No message holds a token, a refresh token or a client secret.

**Files and hosts.** This is new for a program that had neither:

| What | Read | Written | Called |
|---|---|---|---|
| IAM Identity Center credentials | `~/.aws/config`, `~/.aws/sso/cache/<SHA-1 of the session name>.json` | | `portal.sso.<sso_region>.amazonaws.com`, `GetRoleCredentials` |
| Renewal of the token | the same cache file | the same cache file | `oidc.<sso_region>.amazonaws.com`, `CreateToken`, not signed |
| `aws login` credentials | `~/.aws/config`, `~/.aws/login/cache` | `~/.aws/login/cache` | `<region>.signin.aws.amazon.com`, `CreateOAuth2Token` |

The first two host names end as the partition of the region does, `amazonaws.com.cn` in China for
one. A profile of the older form has its cache file named after the SHA-1 of its start URL. All
three calls go through the [proxy the environment names](/guide/configuration#proxies).
`AWS_ENDPOINT_URL_SSO_OIDC` moves the address of SSO OIDC, as it does for the AWS SDKs. It has to be
an `https` URL, or an address of this machine, because a client secret and a refresh token are sent
there. `AWS_ENDPOINT_URL` and the `endpoint_url` of a profile are not read for it.

#### What is not supported {#sso-not-supported}

- **`role_arn` over a `source_profile` that is an SSO profile.** The role is assumed by the CRT's
  profile provider, which takes such a source for a profile without keys: the call fails with
  `NoCredentials`, and neither IAM Identity Center nor STS is asked. The AWS CLI signs in to the
  source profile and assumes the role with what it gets. Use the profile of the session itself, or
  the [export below](#sso-export).
- **Signing in.** Nothing here opens a browser: `aws sso login` and `aws login` do that.

#### What has been tested, and what has not {#sso-tested}

The checks of the shim and the tests of `aws.crt` play SSO OIDC themselves, on this machine, and
watch what a profile asks for through a proxy of their own. They cover: reading the cached token,
renewing an expired one and writing it back, every rule of renewal above, each message above, the
order in a profile, and which host each kind of profile connects to. They do not cover a success of
`GetRoleCredentials` or of `aws login`: the checks see the connection to `portal.sso` and to
`signin` set out and refuse it. Whether credentials come back from either service has not been
seen, from AWS or from an emulator.

#### Credentials from the AWS CLI {#sso-export}

For a profile the chain does not resolve, let the AWS CLI resolve it and hand its credentials over
through the environment:

```sh
eval "$(aws configure export-credentials --profile my-sso-profile --format env)"
```

The credentials are temporary: run it again when they expire.

## Keys the program holds

To decide the keys yourself, provide `aws.CredentialsProvider.Static` and use
`aws.crt.Live.WithProvider`, which provides the transport and the signer and takes credentials from
the layer before it:

<<< @/../examples/guide.blood#wiring-static{blood}

`aws.Credentials` is a plain structure:

<!--@include: @/.vitepress/excerpts/credentials.md-->

`aws.Credentials.from_env()` reads `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and
`AWS_SESSION_TOKEN` itself, and fails with `NoCredentials` when the first two are not both set. It
reads `AWS_ACCOUNT_ID` as well, into `account_id`:

<<< @/../examples/guide.blood#creds-env{blood}

### The account of the credentials {#account}

`account_id` is the account the credentials belong to, twelve digits, or empty when their source
does not say. It is not sent and not signed. It is there for the four services that have
[an endpoint for each account](/guide/endpoints#account): `aws.Call.Live` asks the signer for it
with `aws.Signer.account_id()`, and the rules of the service put it in the host name.

| Layer | Where `account_id()` gets the account |
|---|---|
| `aws.crt.Live` | From the credentials of the default chain, through the CRT's `aws_credentials_get_account_id`. It resolves the credentials to ask, so a call to one of the four services resolves them twice. Only the access key id and the account are read for it: the secret key stays in the CRT. An account longer than the binding has room for reads as empty |
| `aws.crt.Live.WithProvider`, `aws.Signer.SigV4` | From `aws.CredentialsProvider.credentials()`: the `account_id` of the credentials your provider returns |
| A signer of your own | Nothing, unless it implements `account_id()`: the operation has a default that answers the empty string |

A provider that knows the account sets the field, and one that leaves it empty keeps the calls on the
regional endpoints. So does `account_id_endpoint_mode: .Disabled` of `aws.Config`, which also keeps
`aws.Call.Live` from asking. With `endpoint_url` set nobody is asked either.

Credentials that cannot be had fail a call to one of the four services where the account is asked
for, with their own error, in every mode but `.Disabled`: the call could not be signed without
them either.

The same layers answer `aws.Signer.key_id()`, the access key id the signer signs with, which is no
secret. [`aws.Call.Discovery`](/guide/endpoints#discovery) keeps a discovered address for the
caller it names.

Of the default chain, one source has been seen to name an account: the environment, with
`AWS_ACCOUNT_ID`, in the checks of the shim. Whether a profile, an assumed role or a metadata service
hands one through is not tested here.

::: warning Keep keys out of the source
A literal key in a program ends up in its repository and in its binary. Read keys from the
environment or from a file the program is given, and prefer temporary credentials.
:::

## A provider of your own

`aws.CredentialsProvider` has one operation, `credentials()`. A layer that provides it can read a
vault, call a company's token service, or cache: `aws.CredentialsProvider.Static` above is the whole
pattern, in three lines. Put your layer where `Static` stands in the stack, followed by
`aws.crt.Live.WithProvider`.

The signer asks the provider every time it signs, so a provider that fetches temporary credentials
should keep them until they are about to expire.

## Asking who signs

Whatever provides the service can be asked for the credentials it resolves:

<<< @/../examples/guide.blood#creds-ask{blood}

To ask AWS who the credentials belong to, call STS `GetCallerIdentity`, as
<SourceLink path="examples/iam.blood" /> does.

## Operations without a signature {#unsigned}

Some operations are called before there is anything to sign with: trading the token of an identity
provider for credentials, signing a user in. The models say which. The generator passes it on, as
`auth: "none"` on the operation:

<<< @/.vitepress/excerpts/unsigned-operation.blood

`aws.Call.Live` sends such a request as it is, and does not ask the signer. Nothing changes in the
code that calls it:

<<< @/../examples/guide_tests.blood#test-unsigned{blood}

`Signpost` is the recording signer and transport of [Where a call goes](/guide/endpoints#tested).
In the generated clients, {{ $n($t.unsigned_operations) }} operations of
{{ $word($t.services_with_unsigned) }} services are sent this way:

<ul>
  <li v-for="s in $facts.coverage.auth.unsigned" :key="s.model">{{ s.title }}: {{ $n(s.operations) }} {{ s.operations === 1 ? 'operation' : 'operations' }}</li>
</ul>

## A bearer token {#bearer}

A service can take a token in the `Authorization` header instead of a signature. The generator
declares such a service with `auth: "bearer"`, and today writes that for:

<ul>
  <li v-for="s in $facts.coverage.auth.bearer" :key="s.model">{{ s.title }}</li>
</ul>

The layer `aws.Call.Bearer(signing_name, token)` gives the calls of one service their token. Provide it
after `aws.Call.Live`. The test below declares a service by hand the way the generator declares those:

<<< @/../examples/guide_tests.blood#test-bearer{blood}

- **One layer for each service.** The layer names a service by the name it signs as,
  `{Service}.api().signing_name`. Every other request passes untouched, so one scope can hold clients
  that sign and clients that take a token, and no token goes to a service it is not for.
- **Services that take either.** A service that takes a signature or a token, as Amazon Bedrock does
  with its API keys, is signed unless an `aws.Call.Bearer` names it.
- **Where the token comes from** is the program's business. `aws.bearer_token_from_env("bedrock")`
  reads `AWS_BEARER_TOKEN_BEDROCK`, without the blanks around it. Amazon Bedrock is the one service
  the AWS SDK for Java reads such a variable for, and any other name fails as `NoToken`. So does a
  variable that is not set, and one that is set and empty.
- **What is refused.** A call to such a service without a token fails with a `Credentials` error, code
  `NoToken`. A token is only sent over HTTPS: to any other address the call fails with a `Config`
  error, code `InvalidEndpoint`. Nothing is sent in either case.

### A token that is asked for {#token-provider}

`aws.Call.Bearer` sends the token it was given for as long as it is provided. A token that expires
needs a source that is asked at each call, and that is `aws.TokenProvider`:

<<< @/.vitepress/excerpts/token-provider.blood

The layer `aws.Call.Bearer.WithProvider(signing_name)` is `aws.Call.Bearer` with such a source. Each
call of the service gets the token `aws.TokenProvider.token()` gives at that moment. Provide it
after `aws.Call.Live` and after the provider:

```blood
provide {
    aws.crt.Native,
    aws.crt.Live(options),
    aws.Call.Live(config),
    aws.Call.Bearer.WithProvider("codecatalyst"),
    aws.codecatalyst.CodeCatalyst.Live,
} { ... }
```

- **`aws.crt.Live` is a token provider.** It provides the access token of the IAM Identity Center
  session the profile names with `sso_session`, from the cache of `aws sso login`. That is the token
  the services above take.
- **It is renewed before it expires.** A token within fifteen minutes of its end is renewed with
  the refresh token of the session and written back to the cache, once a minute at most. While the
  token still holds, a call waits for that for five seconds at most and never fails of it: it is
  sent with the token it has.
- **A token that has expired and cannot be renewed fails the call** as `NoToken`, a `Credentials`
  error, with a message that says to run `aws sso login`. So does a profile that names no
  `sso_session`: the older form of an SSO profile has credentials and no bearer token. Nothing is
  sent.
- **Asking for an expired token blocks a worker**, like a lookup of credentials, for
  `credentials_timeout_ms` of [`aws.crt.Options`](/guide/configuration#aws-crt-options) at most.
- **A provider of your own** is a layer with one operation, `token()`. `aws.TokenProvider.Static`
  serves a fixed one. A provider that has no token fails the call with its own error.
- **The token of an API key is not renewed by anything.** That is the one `aws.bearer_token_from_env`
  reads from `AWS_BEARER_TOKEN_BEDROCK`, for `aws.Call.Bearer`.
- **The rules of `aws.Call.Bearer` hold**: one layer for each service, and HTTPS only.

The runtime's own test, in the package `aws`, where the names are written without their `aws.`:

<<< @/.vitepress/excerpts/test-bearer-provider.blood

No token from a real IAM Identity Center session has been sent to a service.

## A token for a database {#database-tokens}

A database of Amazon RDS or Amazon Aurora that has IAM database authentication on takes a token
in place of a password, and so do a cluster of Amazon Aurora DSQL, a cache of
[Amazon ElastiCache](#elasticache-tokens) and a cluster of
[Amazon MemoryDB](#memorydb-tokens). The token is a presigned
request without its scheme: the `aws.Signer` in scope signs it with the credentials it has, and
nothing is sent.

| Function | The token of | Good for |
|---|---|---|
| `aws.tokens.rds(host, port, user, signing_region)` | Amazon RDS and Aurora, for the database user `user` | 15 minutes |
| `aws.tokens.dsql(host, signing_region, expires_s)` | Aurora DSQL, for a role other than `admin` (`DbConnect`) | `expires_s` seconds, 15 minutes unless said |
| `aws.tokens.dsql_admin(host, signing_region, expires_s)` | Aurora DSQL, for the role `admin` (`DbConnectAdmin`) | The same |
| `aws.tokens.elasticache(cache, user, signing_region)`. *New in 1.5.0* | Amazon ElastiCache, a replication group, for the user `user` | 15 minutes |
| `aws.tokens.elasticache_serverless(cache, user, signing_region)`. *New in 1.5.0* | Amazon ElastiCache, a serverless cache | 15 minutes |
| `aws.tokens.memorydb(cluster, user, signing_region)`. *New in 1.5.0* | Amazon MemoryDB, a cluster, for the user `user` | 15 minutes |

<<< @/../examples/guide_tests.blood#tokens-rds{blood}

`host` and `port` are those the program connects to, and `signing_region` is the region of the
database, which need not be the program's. The token is the password of the connection, so
the connection is to use TLS: a token sent in the clear can be used by whoever reads it.

**Make a fresh token for each new connection, and keep none.** Making one is signing on this
machine: no request is sent, so it costs no call to AWS and cannot be throttled. A token is good
for 15 minutes from when it was signed, so one that is kept and given to a later connection, by
a pool that opens connections over hours for instance, is refused once it has run out, and the
database says no more than that the login failed. So call the function where the connection is
opened, each time, and do not cache its result across connections. A connection that is open
stays open when its token has run out: the token is read when the connection is made, and not
again.

For Amazon RDS both are in its User Guide: a token is
["valid for 15 minutes before it expires"](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.IAMDBAuth.Connecting.html),
and it
["is only used for authentication and doesn't affect the session after it is established"](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.IAMDBAuth.html).
The guide does not say what the service does with a token signed for longer than 900 seconds,
and `rds` offers no other lifetime. A cache of ElastiCache and a cluster of MemoryDB do close
a connection, after 12 hours: see [below](#elasticache-tokens).

The tokens are the ones boto3 makes: the tests hold `rds` to the vector of botocore's
`generate_db_auth_token`, and `dsql` and `dsql_admin` to those of its
`generate_db_connect_auth_token` and `generate_db_connect_admin_auth_token`
(<SourceLink path="aws/tokens_tests.blood" />). No test gives a token to a database: this
library has no database driver. On AWS, in the part `rds` of the
[proof on AWS](/project/aws-proof#ran), which passed, `psql` signed a user of a PostgreSQL
instance in with the token of `rds`, over TLS, and one that was changed was refused. The tokens
for MySQL, Aurora and Aurora DSQL have been given to no database.

A host that is more than a name (a scheme, a port, a path) fails as `InvalidRequest`, and so
does a lifetime the signer does not take, before anything is signed.

### Amazon ElastiCache {#elasticache-tokens}

*New in 1.5.0.* A replication group or a serverless cache of Amazon ElastiCache, with Valkey or
Redis OSS, takes a token as the password of a user whose authentication mode is IAM:

<<< @/../examples/guide_tests.blood#tokens-elasticache{blood}

What follows is from the page
[Authenticating with IAM](https://docs.aws.amazon.com/AmazonElastiCache/latest/dg/auth-iam.html)
of the ElastiCache User Guide, as it read on 2026-12-28.

| | A replication group | A serverless cache |
|---|---|---|
| Function | `aws.tokens.elasticache` | `aws.tokens.elasticache_serverless` |
| `cache` | The replication group ID | The name of the serverless cache |
| The token says `ResourceType=ServerlessCache` | No | Yes |

**Use the function that matches the cache.** The guide: "For a serverless cache, the query
string also contains `ResourceType=ServerlessCache`. Don't add this parameter for a replication
group, because ElastiCache rejects the token."

**What the token is.** The guide describes it as a presigned request with the scheme removed:
`GET http://cache-name/` with `Action=connect` and `User=user-id` in the query string, signed
with Signature Version 4 in the query string, for the service `elasticache` and the region of
the cache, with "an expiration of 900 seconds or less", and with the `host` header alone
signed. That is what the two functions make, for 900 seconds. They presign `https://` where
the guide writes `http://`: the scheme is not part of what is signed and is cut from the
token, so the token is the same.

**What is checked.** The tests hold the tokens, byte for byte, to what the Python sample of
that page ("Connect with Python and botocore") gives with botocore 1.45.8 for the same keys
and time, for a replication group and for a serverless cache
(<SourceLink path="aws/tokens_tests.blood" />). The Java sample of the page signs the same
request with the AWS SDK for Java.

**Other ways to make this token.** boto3 has no function for it, as it has
`generate_db_auth_token` for RDS (botocore 1.45.8 has none), and the guide's own Java and
Python samples build the request by hand and presign it with the SDK's signer. The guide does
name two libraries that make the token: Valkey GLIDE 2.2 and later, a client that makes and
renews it itself, and the Developer Toolkit for ElastiCache, a Python library and command
(`developer-toolkit-elasticache generate_iam_auth_token`). Neither was run to compare with:
the reference of the tests is the guide's botocore sample.

**What the guide asks of the cache, the user and the connection:**

- **The engine** is Valkey 7.2 or later, or Redis OSS 7.0 or later.
- **`cache` is a name, not an address**, in lowercase. It is the replication group ID or the
  name of the serverless cache, and the program still connects to the endpoint of the cache.
  The guide: "Cache names are converted to lowercase at cache creation time. Ensure
  authenticating code supplies the cache name in lowercase to avoid authentication errors."
  The functions do not change the name they are given.
- **The user is one of ElastiCache** whose authentication mode is IAM, and its user name and
  user id "must be identical". The client sends the token as the password with that id as the
  user name (`AUTH user token`, or `HELLO 3 AUTH user token`): the guide says the user name
  must match the `User` in the token. The IAM identity that signs needs `elasticache:Connect`
  on the cache and on the user.
- **TLS**: "IAM authentication requires in-transit encryption (TLS) to be enabled on your
  cache."
- **15 minutes**: a token "is valid for 15 minutes", and 900 seconds is the longest lifetime
  the guide allows. The functions offer no other.
- **12 hours**: a connection that signed in with IAM "will automatically be disconnected after
  12 hours", and "can be prolonged for 12 hours by sending an `AUTH` or `HELLO` command with a
  new IAM authentication token". So make a token for each new connection and for each
  renewal, and keep none, as [above](#database-tokens). The guide adds that `AUTH` and `HELLO`
  are not supported inside `MULTI`/`EXEC` or a Lua script.

**What is checked on AWS, and what is not.** In the part `elasticache` of the [proof on AWS](/project/aws-proof#ran), which
passed, a serverless cache of Valkey took a token of `elasticache_serverless` (`AUTH`, then
`PING`, sent by a few lines of Python: this library has no client for Valkey or Redis), and
refused one that was changed. No replication group has been given a token of
`aws.tokens.elasticache`. A user name with characters
that have to be percent-encoded is written as botocore writes it (`%20` for a space), which
the tests hold; the guide does not say which characters a user id may have.

### Amazon MemoryDB {#memorydb-tokens}

*New in 1.5.0.* A cluster of Amazon MemoryDB, with Valkey or Redis OSS, takes a token as the
password of a user whose authentication mode is IAM:

<<< @/../examples/guide_tests.blood#tokens-memorydb{blood}

What follows is from the page [Authenticating with IAM](https://docs.aws.amazon.com/memorydb/latest/devguide/auth-iam.html) of the MemoryDB Developer
Guide, as it read on 2026-12-28.

**What the token is.** The page says it in words and gives it as code twice, a Java class
named `IAMAuthTokenRequest` and a Python class named `MemoryDBIAMProvider`: the presigned `GET http://cluster-name/` with `Action=connect` and `User=user-name` in the
query string, signed with Signature Version 4 in the query string for the service `memorydb`
and the region of the cluster, for 900 seconds, with the scheme removed. It is the token of
ElastiCache with another service name, and without a serverless form: MemoryDB has none.
`aws.tokens.memorydb` makes it, for 900 seconds, and presigns `https://` where the samples
write `http://`, which changes nothing of the token.

**What is checked.** The Python sample of the page ("To connect with Python") builds exactly
the request this function builds, and signs it with botocore's
`SigV4QueryAuth(credentials, "memorydb", region, expires=900)`. The tests hold the token,
byte for byte, to what the `get_token` of that sample returned with botocore 1.45.8. The
Java sample was run once too, on 2026-12-28, with the AWS SDK for Java 1.12.780: its signature is the
one this library makes for the same second (<SourceLink path="aws/tokens_tests.blood" />).
Its token differs in two things that are not signed over differently: it writes the
parameters in another order, and `X-Amz-Expires=899`, one second fewer than it asks for.

**What the guide asks of the cluster, the user and the connection:**

- **The engine** is Valkey or Redis OSS 7.0 or later.
- **`cluster` is a name, not an address**: the program still connects to the endpoint of the
  cluster. The function does not change the name it is given.
- **The user is one of MemoryDB** whose authentication mode is IAM, in the ACL of the
  cluster. The client sends the token as the password with the name of the user as the user
  name. The IAM identity that signs needs `memorydb:Connect` on the cluster and on the user.
- **15 minutes**: "The IAM authentication token is valid for 15 minutes."
- **12 hours**: a connection that signed in with IAM "will automatically be disconnected
  after 12 hours", and "can be prolonged for 12 hours by sending an `AUTH` or `HELLO` command
  with a new IAM authentication token". So make a token for each new connection and for each
  renewal, and keep none, as [above](#database-tokens). IAM authentication "is not supported
  in `MULTI EXEC` commands".

**What is checked on AWS.** This library has no client for Valkey or Redis. In the part
`memorydb` of the [proof on AWS](/project/aws-proof#ran), which passed, a cluster of one node
took a token made here, tried by a function inside its VPC, and refused one that was changed.

## Against an emulator

AWS Emulator makes an access key for each run and writes it to a shared credentials file. The examples
read it through the default chain, with `AWS_SHARED_CREDENTIALS_FILE` and `AWS_CONFIG_FILE` pointing at
the emulator's files: see <SourceLink path="scripts/integration.sh" />.

## What is not there

- **A role assumed over an SSO profile**: `role_arn` with a `source_profile` that signs in through
  IAM Identity Center. See [above](#sso-not-supported).
- **Signing in.** `aws sso login` and `aws login` open the browser, and the program reads what they
  cached.
- **`duration_seconds` and `mfa_serial` of a profile**, and a setting for when credentials are
  renewed. See [A role a profile assumes](#assume-role).
- **`credential_source = Environment` through `AWS_PROFILE`.** The keys of the environment come
  first, as in the AWS SDKs: [name the profile](#profile).
- **A bearer token for a profile without `sso_session`**, and a renewal of the token of an API key.
- **SigV4A with `aws.Signer.SigV4`.** The signature for more than one region is made by the layers
  of `aws.crt` alone: see [Where a call goes](/guide/endpoints#sigv4a).

See [Limits](/project/limits).
