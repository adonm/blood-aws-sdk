# Part `sweep`: what the shared files need

The part is `aws-proof/parts/sweep.sh`. Its programs are built by `aws-proof/generated.sh`
in workspaces of their own under `$PROOF_OUT/generated/`:

- `proof.sweep.main` (`aws-proof/sweep/sweep.blood` and the calls `aws-proof/sweep/calls.py`
  writes from `aws-proof/sweep/table.tsv`), as four programs, each with a quarter of the
  calls and the clients of those calls alone;
- `proof.regions.main` (`aws-proof/generated/regions.blood`).

Nothing below is applied: these are the lines for the files a part may not change. Nothing
of this part has run on AWS; see "What is not verified".

A name to mind: `aws-proof/run.sh --build-sweep` and the job that runs
`aws-proof/teardown.sh --all` already use the word "sweep" for the deletion of leftovers.
This part has nothing to do with it. If the two are confusing side by side, the part can be
renamed `services` by renaming the two files in `aws-proof/parts/` (the directory
`aws-proof/sweep/` and the namespace `proof.sweep` can stay).

## How many services, and why not all

AWS's models at the pinned commit are 457 services; the generator writes a client for each.

- **377 are called**, each with its generated, typed client: 346 with a `List...`
  operation, 22 with `Describe...`, 9 with `Get...`. By protocol: restJson1 217,
  awsJson1_1 88, awsJson1_0 47, awsQuery 15, rpcv2Cbor 6, restXml 3, ec2Query 1.
- **80 are not**: 78 have no operation that begins with List, Describe or Get and whose
  input has no required member, and 2 (account-access-runtime, codecatalyst) are not
  signed with Signature Version 4. `table.tsv` has a `without` line for each, with the
  reason. Calling those 78 would take an input written by hand for each (an id that does
  not exist), and the answer would then be a matter of each service's validation; that is
  not done.

The rule is in `aws-proof/sweep/pick.py`, which writes the table from the models and the
generated clients and is deterministic; `pick.py --check` fails when the checked-in table
is not what the rule gives, and the part runs it before any call. Five operations that ask
for nothing are left out by name, with the reason in the script, because they answer with
credentials, a token or a password: `sts:GetSessionToken`, `ecr:GetAuthorizationToken`,
`ecr-public:GetAuthorizationToken`, `codeartifact:GetAuthorizationToken` and
`secretsmanager:GetRandomPassword`; the next operation by the rule is taken instead.

Two of the 377, Timestream Query and Timestream Write, are called at an address the service
is asked for first (`DescribeEndpoints`), so the stack of the sweep has `aws.Call.Discovery`.
For the role of the proof that first question is expected to be refused, and the refusal is
the line of the call.

Compile cost, measured on 4 cores and 16 GB: generating all 457 clients takes 1 min 10 s;
one program with a quarter of the calls (about 95 clients) builds in about 2 min (15 s for
16 clients). All four, one after another: about 8 minutes. One program with all 377 clients
was not tried: a quarter of the clients already took 7 to 8 GB in `scripts/check-clients.sh`
on an older Blood. A GitHub runner (4 cores, 16 GB) should take about the same 10 minutes;
that is not measured.

## 1. `aws-proof/role.yaml`

The role must **not** get read access for the sweep. A call the role may not make is
answered `AccessDenied` by the service after it took the signature, and the client reads
that error in the protocol of the service: that is the proof, for some 360 services.

Twelve calls are expected to be served, so that a success is read in every protocol
(`SERVED` in the part). The role already may make eleven of them:

| protocol | service: operation | permission, already in role.yaml |
|---|---|---|
| awsQuery | sts: GetCallerIdentity | none needed |
| awsQuery | sns: ListTopics | `sns:ListTopics` |
| restXml | s3: ListBuckets | `s3:ListAllMyBuckets` |
| awsJson1_0 | sqs: ListQueues | `sqs:ListQueues` |
| awsJson1_0 | dynamodb: ListTables | `dynamodb:ListTables` |
| awsJson1_0 | cloudwatch: ListMetrics | `cloudwatch:ListMetrics` |
| awsJson1_1 | eventbridge: ListRules | `events:ListRules` |
| awsJson1_1 | kms: ListKeys | `kms:ListKeys` |
| restJson1 | scheduler: ListSchedules | `scheduler:ListSchedules` |
| restJson1 | lambda: ListLayers | `lambda:ListLayers` |
| rpcv2Cbor | eventbridgev2: ListEventBuses | `events:ListEventBuses` |

The twelfth is the only one of ec2Query, and needs one line. Add to the statement `List`
of `ProofSigningPolicy` (calls that list and take no resource):

```yaml
              # The one call of the sweep to EC2, which is the only service of ec2Query.
              - ec2:ListImagesInRecycleBin
```

Without it, the check "the calls the role may make were served" fails for `ec2` and says
so; or take `ec2` out with `PROOF_SWEEP_SERVED`. The regions program needs nothing new:
`sts:GetCallerIdentity` takes no permission, and for S3, DynamoDB, IAM, Route 53,
CloudFront and Organizations a refusal is as good as a list, as above.

## 2. `aws-proof/run.sh`

- the comment of the parts and the `case $PART in`: add `sweep`.
- `--build`: nothing needed; the part builds its programs itself. They take about ten
  minutes, during which the credentials of the job are not yet used if the build is moved
  before them. To do that, in the `--build` branch after `. lib.sh`:

  ```sh
  if [ "${PART_TO_BUILD:-}" = sweep ]; then
    # shellcheck source-path=SCRIPTDIR source=generated.sh
    . "$ROOT/aws-proof/generated.sh"
    build_regions
    build_sweep
  fi
  ```

  with `PART_TO_BUILD: ${{ matrix.part }}` on the workflow's build step. This is worth
  doing: the credentials of the job last an hour.
- tools: none new. `python3` writes the calls and checks the table.

## 3. `aws-proof/teardown.sh`, `aws-proof/lib.sh`, `aws-proof/programs/package.blood`

Nothing. The part makes nothing on AWS. `aws-proof/generated/answer.blood` (the classes)
and its tests `answer_tests.blood` are outside the workspace, like the programs that use
them, so `blood test` of the checkout does not run them: `build_regions` does, in the
generated workspace, on every run of the part, and so does `aws-proof/sweep/try.sh`.

## 4. `.github/workflows/aws-proof.yml`

- the input `parts`: name `sweep`. Not for `quick`: it is 25 minutes.
- the plan: `sweep) code=sw minutes=45 ;;`
- the models: all of them. The part fetches them with `scripts/fetch-models.sh` into
  `$PROOF_OUT/models` (a full checkout of github.com/aws/api-models-aws at the pinned
  commit), unless `PROOF_MODELS` names a `models` directory.
- the artifact: nothing to add. The table of the run is `$PROOF_OUT/logs/sweep-table.tsv`,
  under the directory the workflow already scrubs and uploads. A refusal of IAM quotes the
  ARN of the caller, so the account id is in most lines before the scrub: `scrub_kept`
  replaces it, as in every log.
- optional: `PROOF_OPT_IN_REGION` (default `af-south-1`), the region of the opt-in
  question.

## 5. `docs/project/aws-proof.md`

> ### `sweep`: one call to every service
>
> What it shows. For 377 of AWS's 457 services, a call of the generated client reaches the
> service at the address its endpoint rules give, with a signature the service accepts,
> and the answer is read in the protocol of the service. The table of what is called is
> `aws-proof/sweep/table.tsv`, written by rule from AWS's models (`aws-proof/sweep/pick.py`):
> for each service the first operation, by a fixed order, that begins with List, Describe
> or Get and asks for nothing. The other 80 have no such operation, and the table says so.
>
> Each answer is put in a class (`aws-proof/generated/answer.blood`):
>
> | class | what came | fails the part |
> |---|---|---|
> | `ok` | a success, read into the type of the model | no |
> | `denied` | an error of the service that says the caller may not: the signature was taken | no |
> | `refused` | another error of the service with a code (a validation, a throttle) | no |
> | `fault` | a 5xx | no |
> | `bare` | an error with no code and no body that names one: an answer of a gateway | no |
> | `unreachable` | no answer: no such address in the region, or no connection | no |
> | `signature` | AWS did not accept the signature or the credential scope | yes |
> | `no-operation` | the service does not know the operation | yes |
> | `unreadable` | an answer the client could not read, or an error whose code it missed | yes |
> | `client` | the library could not make the call | yes |
>
> The role of the proof is not given read access for this: of the 377 calls it may make
> twelve, one or more of each of the seven protocols, and those twelve have to be `ok`.
> The rest are expected to be `denied`, and that is the point: the refusal comes from the
> service, after the signature.
>
> A call that ends in a failing class for a reason that is the service's doing is listed
> in `aws-proof/sweep/known.tsv` with the reason; a line there that no longer holds fails
> the part. The file is empty.
>
> The same part asks where a call goes:
>
> - STS `GetCallerIdentity` in each of the 17 regions an account has from its first day:
>   each has to answer at `sts.REGION.amazonaws.com`, with the account.
> - the FIPS, dual-stack and FIPS dual-stack endpoints of STS, S3 and DynamoDB in
>   us-east-1: nine calls, each to the address expected, each served or refused by the
>   service.
> - IAM, Route 53, CloudFront and Organizations from a client set up for eu-west-1: each
>   has to go to the one endpoint of the service, and be served or refused by it, which
>   shows the signature was made for us-east-1.
>
> Questions, recorded and never failing: how the calls fall by class; how many refusals
> name their request, by protocol; what STS of a region the account has to ask for
> (af-south-1) answers.
>
> `aws-proof/sweep/try.sh` runs all of it on a machine without an account: once sending
> nothing (every call is made ready and signed, and has to have an address of AWS), and
> seven times against a server of the machine that answers every request one way, in the
> protocol of the request. One client is not held by `AWS_ENDPOINT_URL`: the endpoint rules
> of AWS Sign-In send its `ListSessions` to `signin.REGION.api.aws` whatever endpoint is
> set. The programs therefore take `PROOF_SEND_TO`, and send nowhere else.
>
> What it does not show. One call says nothing of the other operations of a service. A
> `denied` shows the error was read, not that a success would be. Services of other
> partitions are not called.
>
> Cost and time: nothing is made; some 400 requests, none of which is billed. About 25
> minutes: ten to generate and build, the rest for the calls, most of it waiting for the
> services that are not in the region.

## 6. Cost, time, and what the owner does by hand

- Cost: 0 USD expected (list calls and refusals).
- Time: about 10 minutes of build, then the calls. A served or refused call takes well
  under a second; a service with no address in us-east-1 fails at once on DNS, and one
  that does not answer costs the 5 s connect timeout, tried twice. Expected 5 to 15
  minutes for the calls; limit 45. Not measured on AWS.
- By hand: the one IAM line above.
- After the first run: read `sweep-table.tsv`. Any call in a failing class is either a bug
  of the library (fix it) or the service's doing (a line in `known.tsv`, with what it
  answered).

## What is not verified

Verified here, without AWS (`aws-proof/sweep/try.sh`, and its last lines are in the report
of this change): all four programs build; with nothing sent, each of the 377 calls is made
ready, signed, and has an address under amazonaws.com or api.aws; against the stand-in,
each of seven kinds of answer puts all 377 calls in its class, in all seven protocols; the
addresses of the 17 regions, the nine variants and the four global services are the ones
expected. The classes have unit tests (`answer_tests.blood`, 7 tests, run in the generated
workspace).

Not verified:

- any answer of AWS. Which class each service falls in is what the first run shows. The
  codes that count as `signature`, `no-operation` and `denied` are AWS's documented common
  error codes; a service that words a refusal otherwise lands in `refused`, which fails
  nothing, so a wrong guess there costs a label and not a false alarm. The other way is
  the risk worth naming: a gateway that answers an unknown operation with an uncoded 403
  or 404 is `bare`, which does not fail.
- that every one of the twelve `SERVED` calls is allowed by the role as it is deployed.
- that the addresses the stand-in never sees (the real endpoints) resolve: an endpoint
  that does not exist in us-east-1 is `unreachable` and is recorded, as the task asked.
- the time on a GitHub runner.
