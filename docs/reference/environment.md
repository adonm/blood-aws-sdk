---
title: Environment variables
description: Every environment variable the library, the AWS Common Runtime, the examples, the scripts and this website read.
---

# Environment variables

## Read by the library

| Variable | Read by | Meaning |
|---|---|---|
| `AWS_REGION` | `aws.Config.from_env()` | The region to call |
| `AWS_DEFAULT_REGION` | `aws.Config.from_env()` | The region, when `AWS_REGION` is not set. With neither set, `aws.crt.Options.config()` takes the `region` of the profile in the shared config file: [From the environment](/guide/configuration#from-the-environment) |
| `AWS_ENDPOINT_URL` | `aws.Config.from_env()` | An address that replaces AWS's for every service: see [Where a call goes](/guide/endpoints#settings) |
| `AWS_USE_FIPS_ENDPOINT` | `aws.Config.from_env()` | `true` or `false`, in upper or lower case. `true` calls the FIPS 140 endpoints. Anything else, set and empty included, fails `from_env()` as `InvalidFlag`. |
| `AWS_USE_DUALSTACK_ENDPOINT` | `aws.Config.from_env()` | `true` or `false`, in upper or lower case. `true` calls the endpoints that answer over IPv6 as well as IPv4. Anything else, set and empty included, fails `from_env()` as `InvalidFlag`. |
| `AWS_ACCOUNT_ID_ENDPOINT_MODE` | `aws.Config.from_env()` | `preferred`, `disabled` or `required`, in upper or lower case; `preferred` when it is not set. Whether a service with [an endpoint for each account](/guide/endpoints#account) is called there. Any other word fails `from_env()` as `InvalidAccountIdEndpointMode`. |
| `AWS_REQUEST_CHECKSUM_CALCULATION` | `aws.Config.from_env()` | `when_supported` or `when_required`, in upper or lower case; `when_supported` when it is not set. `when_required` sends no [checksum that nobody asked for](/guide/s3#checksum-settings). Any other word fails `from_env()` as `InvalidChecksumSetting`. |
| `AWS_RESPONSE_CHECKSUM_VALIDATION` | `aws.Config.from_env()` | `when_supported` or `when_required`, in upper or lower case; `when_supported` when it is not set. `when_required` asks for no checksum of an answer. Any other word fails `from_env()` as `InvalidChecksumSetting`. |
| `AWS_ENDPOINT_DISCOVERY_ENABLED` | `aws.Config.from_env()` | `true`, `false` or `auto`, in upper or lower case, with or without blanks around the word; `auto` when it is not set. `true` has `aws.Call.Discovery` look up an address for the operations of Amazon DynamoDB that can go to one, and `false` refuses an operation that has nowhere else to go: [Endpoint discovery](/guide/endpoints#discovery-settings). Any other word fails `from_env()` as `InvalidEndpointDiscovery`. |
| `AWS_SIGV4A_SIGNING_REGION_SET` | `aws.Config.from_env()` | The regions a [Signature Version 4A](/guide/endpoints#sigv4a) holds in: `*`, or region names with commas between them. *From 2.1.0* blanks around a name and an empty name are passed over. Anything else, a set without a name in it too, fails `from_env()` as `InvalidRegion`. Not set, the regions the endpoint names; a call for which it names none fails as `InvalidRegion` too. |
| `AWS_S3_DISABLE_EXPRESS_SESSION_AUTH` | `aws.Config.from_env()` | `true` or `false`, in upper or lower case. `true` signs the calls to a [directory bucket](/guide/s3#directory-buckets) with the caller's own credentials. Anything else, set and empty included, fails `from_env()` as `InvalidFlag`. |
| `AWS_S3_USE_ARN_REGION` | `aws.Config.from_env()` | `true` or `false`, in upper or lower case. `true` follows an S3 ARN of another region there, for S3 and S3 Control both, and `false` refuses such a call. Anything else, set and empty included, fails `from_env()` as `InvalidFlag`. Not set, S3 follows and S3 Control refuses: [The settings of S3](/guide/endpoints#s3-settings). |
| `AWS_S3_DISABLE_MULTIREGION_ACCESS_POINTS` | `aws.Config.from_env()` | `true` or `false`, in upper or lower case. `true` refuses a call that names a Multi-Region Access Point. Anything else, set and empty included, fails `from_env()` as `InvalidFlag`. |
| `AWS_S3_US_EAST_1_REGIONAL_ENDPOINT` | `aws.Config.from_env()` | `regional` or `legacy`, in lower case; `regional` when it is not set. `legacy` calls `s3.amazonaws.com` under `us-east-1`. Any other word fails `from_env()` as `InvalidRegionalEndpoints`. |
| `AWS_STS_REGIONAL_ENDPOINTS` | `aws.Config.from_env()` | `regional` or `legacy`, in lower case; `regional` when it is not set. `legacy` calls `sts.amazonaws.com` from the regions that were served there: [STS](/guide/endpoints#sts-settings). Any other word fails `from_env()` as `InvalidRegionalEndpoints`. |
| `AWS_MAX_ATTEMPTS` | `aws.RetryPolicy.from_env_or(policy)` | *New in 2.1.0.* The `max_attempts` of the policy, in place of the one it has: a whole number from 1 to 2147483647. Anything else, set and empty included, fails as `InvalidRetryPolicy`. No retry layer reads it: [From the environment](/guide/retries-logging#retry-environment) |
| `AWS_RETRY_MODE` | `aws.RetryMode.from_env()` | *New in 2.1.0.* `standard` or `adaptive`, in upper or lower case; nothing when it is not set or empty. Any other word, `legacy` too, fails as `InvalidRetryPolicy`. No retry layer reads it |
| `AWS_CA_BUNDLE` | `aws.crt.Options.from_env()` | A PEM bundle that replaces the system's trust store |
| `AWS_ACCESS_KEY_ID` | `aws.Credentials.from_env()` | The access key |
| `AWS_SECRET_ACCESS_KEY` | `aws.Credentials.from_env()` | The secret key |
| `AWS_SESSION_TOKEN` | `aws.Credentials.from_env()` | The session token of temporary credentials |
| `AWS_ACCOUNT_ID` | `aws.Credentials.from_env()` | [The account of the credentials](/guide/credentials#account), twelve digits. |
| `AWS_BEARER_TOKEN_BEDROCK` | `aws.bearer_token_from_env("bedrock")` | The [bearer token](/guide/credentials#bearer) of Amazon Bedrock, without the blanks around it. Set to nothing, it fails as `NoToken`. It is the one variable of its kind: another name than `bedrock` fails as `NoToken` |

Nothing is read behind your back: each variable is read by the function named next to it, and a
program that builds its `aws.Config` and its `aws.crt.Options` itself reads none of them. In a test,
`std.sys.Env.Test` stands in for the environment: see
[Testing your code](/guide/testing#the-environment).

## Read by the AWS Common Runtime

The layers of `aws.crt` use three parts of the CRT that read the environment themselves.

**Proxies.** Unless `proxy_from_env` of [`aws.crt.Options`](/guide/configuration#proxies) is `false`:

| Variable | Meaning |
|---|---|
| `https_proxy`, `HTTPS_PROXY` | The proxy for an `https` endpoint, as `http://host:port`. The name in small letters wins |
| `http_proxy`, `HTTP_PROXY` | The proxy for an `http` endpoint |
| `no_proxy`, `NO_PROXY` | Hosts that are reached without a proxy, separated by commas. A domain covers its subdomains, an address can be a network such as `169.254.0.0/16`, an address of IP version 6 is written without brackets, and `*` is every host |
| `AWS_PROXY_NO_VERIFY_PEER` | Set to anything, it makes the CRT stop verifying an `https://` proxy. The layer refuses to start while it is set; the CRT reads it again at each connection through such a proxy |

**Trust.** When `ca_file` of `aws.crt.Options` is empty:

| Variable | Meaning |
|---|---|
| `SSL_CERT_FILE` | A PEM bundle whose certificates are trusted as well as the system's |
| `SSL_CERT_DIR` | A directory of certificates, likewise |

**The default credential chain.** It reads the same variables and files as the chain of the official
SDKs that are built on the CRT. The ones this project's own runs rely on:

| Variable | Meaning |
|---|---|
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | Credentials in the environment |
| `AWS_SHARED_CREDENTIALS_FILE` | The credentials file, instead of `~/.aws/credentials` |
| `AWS_CONFIG_FILE` | The configuration file, instead of `~/.aws/config`. `aws.crt.Options.config()` reads the region of the profile from it |
| `AWS_PROFILE` | The profile to read, instead of `default`. The shim reads it too, to learn whether the profile signs in through [IAM Identity Center or `aws login`](/guide/credentials#sso). The keys of the environment come before it; a profile named in [`aws.crt.Options.profile`](/guide/credentials#profile) comes before both |
| `AWS_WEB_IDENTITY_TOKEN_FILE`, `AWS_ROLE_ARN` | A web identity token and the role to assume with it. With both set, an SSO or login profile is not asked: the default chain is |
| `AWS_ENDPOINT_URL_SSO_OIDC` | Read by the shim: another address for SSO OIDC, where the token of an IAM Identity Center session is renewed. It has to be an `https` URL or an address of this machine. |

`scripts/integration.sh` points `AWS_SHARED_CREDENTIALS_FILE` and `AWS_CONFIG_FILE` at the files AWS Emulator writes for a run. For the other
sources of the chain (a named profile, a web identity token, a container or instance role), see
[Credentials](/guide/credentials) and the documentation of
[aws-c-auth](https://github.com/awslabs/aws-c-auth).

## Read by the Lambda runtime {#lambda}

*New in 1.3.0.* [`aws.lambda_runtime`](/guide/lambda) reads these, which AWS Lambda sets for the
program it runs as a function. It sets none.

| Variable | Read by | Meaning |
|---|---|---|
| `AWS_LAMBDA_RUNTIME_API` | `aws.lambda_runtime.endpoint()` | The address and the port of the Runtime API, `127.0.0.1:9001`. A program that Lambda, or its emulator, did not start has none, and `endpoint()` fails as `NoRuntimeApi` |
| `AWS_LAMBDA_FUNCTION_NAME`, `AWS_LAMBDA_FUNCTION_VERSION`, `AWS_LAMBDA_FUNCTION_MEMORY_SIZE` | `aws.lambda_runtime.Function.from_env()` | The name of the function, its version, and its memory in MB, which fails as `InvalidInput` when it is no number. Each of the variables `from_env()` reads is `.None` when it is not set |
| `AWS_LAMBDA_LOG_GROUP_NAME`, `AWS_LAMBDA_LOG_STREAM_NAME` | `Function.from_env()` | Where Lambda sends the log of the function |
| `AWS_LAMBDA_INITIALIZATION_TYPE` | `Function.from_env()` | How the function was started: `on-demand`, `provisioned-concurrency` or `snap-start` |
| `AWS_REGION` | `Function.from_env()`, and [the library](#read-by-the-library) | The region the function runs in |

## Read by Blood

Two of Blood's own variables matter to a program that uses this library. Blood reads them, not the
library.

| Variable | Meaning |
|---|---|
| `BLOOD_THREADS` | How many tasks run Blood code at once, instead of one for each processor. It does not bound how many [calls wait for AWS at once](/guide/pagination-concurrency#what-blocks-and-for-how-long) |
| `BLOOD_TOOLCHAIN` | The Blood to build with, instead of the one the project pins |
| `BLOOD_MUSL_SYSROOT` | A directory with the musl a program for `*-unknown-linux-musl` is linked with, under `usr/lib/x86_64-linux-musl` or `usr/lib/aarch64-linux-musl`, instead of the machine's. [`baws lambda package`](/reference/baws#lambda) builds such a program |

## Read by the examples

| Variable | Read by | Meaning |
|---|---|---|
| `BLOOD_AWS_EXAMPLE_BUCKET` | `examples.s3.main`, and `s3checks`, `signatures`, `waits` and `load` | The bucket to create and delete. Bucket names are shared by all of AWS, so against the real service, name one of your own |
| `BLOOD_AWS_LOAD_SECONDS`, `BLOOD_AWS_LOAD_TASKS` | `examples.load.main`, `scripts/integration.sh` | How long the steady part of the load run lasts, 120 seconds when it is not set, and how many tasks make calls, 64, between 2 and 200 |
| `BLOOD_AWS_LOAD_REFUSAL_SECONDS`, `BLOOD_AWS_LOAD_CANCEL_ROUNDS` | `examples.load.main` | How long the part with refused calls lasts, 20 seconds, and how many rounds of cancelled calls follow, 6 |
| `BLOOD_AWS_LOAD_SETTLE_SECONDS`, `BLOOD_AWS_LOAD_MEMORY_MARGIN_MIB` | `examples.load.main`; the first by `scripts/integration.sh` too | How far into the steady part the memory at rest is first read, 20 seconds, and how many MiB the later readings at rest may be above it, 32 |
| `BLOOD_AWS_LOAD_OUTSIDE_MARGIN_MIB` | `scripts/integration.sh` | How many MiB the memory of the load run, read from outside the process, may grow, 128 |
| `BLOOD_AWS_LOAD_PID_FILE` | `examples.load.main` | A file the load run writes its process id to. `scripts/integration.sh` sets it, to read the memory and the descriptors of the process |
| `BLOOD_AWS_EXAMPLE_MODEL` | `examples.bedrock.main` | The model to ask, `amazon.nova-lite-v1:0` when it is not set. Against the real service, name one the account has access to in the region |

## Read by the scripts

| Variable | Script | Meaning | Default |
|---|---|---|---|
| `CRT_JOBS` | `build-crt.sh` | How many jobs build at once | the number of CPUs |
| `CRT_WORK_DIR` | `build-crt.sh` | Where sources and build trees go | `~/.cache/blood-aws/crt` |
| `CRT_PREFIX` | `build-crt.sh`, `install-crt.sh` | Where the libraries are installed, and where `install-crt.sh` copies them from | `aws/crt/vendor` |
| `CRT_CFLAGS` | `build-crt.sh` | Extra flags for the C compiler, such as `-fsanitize=thread` | none |
| `CRT_BUILD_TYPE` | `build-crt.sh` | The CMake build type | `Release` |
| `CRT_ARCHIVE_DIR` | `package-crt.sh` | Where `--build` builds the CRT it packs. | `~/.cache/blood-aws/crt-archive` |
| `CRT_REPOSITORY` | `install-crt.sh`, [`baws crt`](/reference/baws#crt) | The repository whose release `--prebuilt` reads, and whose workflow has to have built the archive. | `guizmaii-opensource/blood-aws` |
| `CRT_INSTALL_ROOT` | `install-crt.sh`, [`baws crt`](/reference/baws#crt) | A directory to install under, as `DESTDIR` is. Blood finds nothing there. | none |
| `CC` | `build-crt.sh`, `check-shim.sh` | The C compiler | the system's; `clang` in `check-shim.sh` |
| `SHIM_CHECK_CACHE` | `check-shim.sh` | Where the sanitized copies of the CRT are kept | `~/.cache/blood-aws/sanitized` |
| `XDG_CACHE_HOME` | `build-crt.sh`, `check-shim.sh` | The directory that stands in for `~/.cache` in the two defaults above | `~/.cache` |
| `TMPDIR` | Every script that makes a scratch directory, `install-crt.sh`, `install-baws.sh` and the `check-*.sh` among them, and [`baws`](/reference/baws) | Where each makes its scratch directory | `/tmp` |
| `MACOSX_DEPLOYMENT_TARGET` | `package-crt.sh` | The oldest macOS the archive for macOS arm64 is built for | `15.0` |
| `BAWS_INSTALL_DIR` | `install-baws.sh`, `install-baws.ps1` | Where `baws` goes. The directory is made if it is not there | `$HOME/.local/bin`; on Windows `%LOCALAPPDATA%\blood-aws\bin` |
| `BAWS_REPOSITORY` | `install-baws.sh`, `install-baws.ps1`, `brew-formula.sh` | `OWNER/NAME` of the repository whose release is taken | `guizmaii-opensource/blood-aws` |
| `BAWS_RELEASE_BASE` | `install-baws.sh`, `install-baws.ps1` | For the tests of the two scripts only: a directory of this machine that stands in for the releases on GitHub. It takes no other address, and the run says in its first line that it is set | none |
| `MODELS_DIR` | `check-generator-compat.sh` | A directory of models to generate from, in place of fetching them | the models are fetched |
| `MODELS_COMMIT` | `fetch-models.sh`, `index-models.sh` | Another commit of AWS's models than the pinned one | the pinned commit |
| `AWS_EMULATOR_BIN` | `integration.sh` | The `aws-emulator` command to run | the one on `PATH` |
| `AWS_EMULATOR_PORT` | `integration.sh` | The port the emulator listens on | `9297` |
| `AWS_EMULATOR_CREDENTIALS_PORT` | `integration.sh` | The local port on which it serves credentials the way a container agent does, for the step that follows `session`. New in 1.0.0 | `9298` |
| `AWS_LAMBDA_RIE` | `check-lambda.sh` | A copy of `aws-lambda-rie` on this machine, in place of fetching it. It is held against the same SHA-256. New in 1.3.0 | the emulator is fetched |
| `LAMBDA_CHECK_PORT` | `check-lambda.sh` | The port the emulator takes events on; the Runtime API is on the next one | `9871` |
| `LAMBDA_CHECK_EXTENSION` | `check-lambda.sh` | `require`: the extension has to run under the emulator, the script fails where no mount namespace can be made, and `sudo -n unshare -m` may be tried to make one. New in 1.5.0 | the extension is left out where none can be made, and `sudo` is not tried |
| `LAMBDA_CHECK_SUDO` | `check-lambda.sh` | `1`: `sudo -n unshare -m` may be tried, after `unshare -m` and `unshare -U -r -m`, where neither makes a mount namespace. New in 1.5.0 | `sudo` is not tried |
| `LAMBDA_CHECK_UNSHARE` | `check-lambda.sh` | A command of your own that starts a program in a mount namespace of its own, tried before `unshare -m` and `unshare -U -r -m`. Its words are split at spaces. New in 1.5.0 | those two, in that order |
| `LAMBDA_CHECK_ARM64_SYSROOT` | `check-lambda.sh` | A directory with a musl for aarch64, given to the build of the function for arm64 as its `BLOOD_MUSL_SYSROOT` | none: that function is not checked |
| `AWS_FUZZ_SEED`, `AWS_FUZZ_FROM`, `AWS_FUZZ_CASES` | `fuzz.sh`, and the fuzz tests it runs | The seed, the first case and the number of cases, to run a failure again. New in 1.0.0 | what the arguments say |
| `AWS_FUZZ_INPUT` | `fuzz.sh` | One input, in hexadecimal, given to the target in place of generated cases | none |
| `AWS_FUZZ_SLOW_MS` | `fuzz.sh` | How long one case may take, in milliseconds | 2 seconds |
| `AWS_FUZZ_DUMP`, `AWS_FUZZ_TRACE` | `fuzz.sh` | Print every input and what the reader made of it, for `fuzz-diff.py`; print every input before it is read, to find the case of a trap | off |
| `FUZZ_TIMEOUT` | `fuzz.sh` | How long a run of a number of cases may take, in seconds, before it is stopped | 3600 |
| `FUZZ_DB` | `fuzz.sh` | A database directory of Blood for this run alone, so that two runs do not wait for each other | the workspace's |
| `FUZZ_MEMORY_KB` | `fuzz.sh` | The address space of the test, in KiB, 0 for no bound | 4 GiB |

`scripts/integration.sh` sets `AWS_REGION`, `AWS_ENDPOINT_URL`, `AWS_CA_BUNDLE`,
`AWS_SHARED_CREDENTIALS_FILE` and `AWS_CONFIG_FILE` for the examples it runs. See
[Scripts](/reference/scripts).

## Read when this website is built

| Variable | Meaning | Default |
|---|---|---|
| `DOCS_BASE` | The path the site is served under | `/blood-aws/` |
| `DOCS_ORIGIN` | The address the site is published at, for the preview picture and each page's canonical address | `https://guizmaii-opensource.github.io` |
| `DOCS_REPOSITORY_URL` | The repository that source links point to | the project's repository |

See [This website](/project/website).
