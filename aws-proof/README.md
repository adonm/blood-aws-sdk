# The proof on AWS itself: the account

What the proof is, part by part, is on the site: `docs/project/aws-proof.md`. This page is
for whoever owns the AWS account: what to make in it once, what a run costs, and how to
delete everything.

**What has been run.** The stack was deployed and the workflow has run in one account, the
maintainer's, in `us-east-1`. Each of its seventeen parts has passed there, over three runs of
29 December 2026 and not in one, and five of them again in a fourth run, on the commit that
carries the version 1.7.0: `docs/project/aws-proof.md`, "What has run on AWS", has the
run each passed in. The other three regions
a run may work in (`us-west-2`, `eu-west-1`, `ap-southeast-2`) have not been tried. Teardown,
and what replaces the id of the account, were also run against a stand-in for the AWS CLI
that fails on demand; the template, the workflow and the scripts pass the tools that read
them (`cfn-lint`, `actionlint`, `shellcheck`, `blood check`).

## Once: an account, a budget, one stack

1. Make an AWS account for this and nothing else. Whatever goes wrong then goes wrong in an
   account with nothing in it.

2. A budget that writes to you, before anything can cost. In the console: Billing and Cost
   Management, Budgets, Create budget, "Zero spend budget" or a monthly cost budget of
   5 USD. Or in AWS CloudShell, with your address in place of `YOU@EXAMPLE.COM`:

   ```sh
   aws budgets create-budget --account-id "$(aws sts get-caller-identity --query Account --output text)" --budget '{"BudgetName":"blood-aws-proof","BudgetLimit":{"Amount":"5","Unit":"USD"},"TimeUnit":"MONTHLY","BudgetType":"COST"}' --notifications-with-subscribers '[{"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":20,"ThresholdType":"PERCENTAGE"},"Subscribers":[{"SubscriptionType":"EMAIL","Address":"YOU@EXAMPLE.COM"}]}]'
   ```

3. Deploy the one stack, `aws-proof/role.yaml`. In AWS CloudShell, which is signed in as
   you and needs nothing installed, one command fetches the template and deploys it, and
   prints the ARN of the role:

   ```sh
   pip3 install --quiet cfn-flip && curl -fsSL -O https://raw.githubusercontent.com/guizmaii-opensource/blood-aws/main/aws-proof/role.yaml -O https://raw.githubusercontent.com/guizmaii-opensource/blood-aws/main/aws-proof/compact.py && python3 compact.py < role.yaml > role.json && aws cloudformation deploy --region us-east-1 --stack-name blood-aws-proof --template-file role.json --capabilities CAPABILITY_NAMED_IAM && aws cloudformation describe-stacks --region us-east-1 --stack-name blood-aws-proof --query 'Stacks[0].Outputs' --output table
   ```

   From a clone of the repository, with credentials of an administrator of the account:

   ```sh
   pip3 install --quiet cfn-flip && python3 aws-proof/compact.py < aws-proof/role.yaml > /tmp/role.json && aws cloudformation deploy --region us-east-1 --stack-name blood-aws-proof --template-file /tmp/role.json --capabilities CAPABILITY_NAMED_IAM && aws cloudformation describe-stacks --region us-east-1 --stack-name blood-aws-proof --query 'Stacks[0].Outputs' --output table
   ```

   The commands deploy the template as compact JSON (`aws-proof/compact.py`, which needs
   `cfn-flip`): as it is written, it is larger than the 51,200 bytes CloudFormation takes
   from a command without a bucket, and the first update of 2026-12-29 was refused for
   that. CI holds the compact template under that size.

   The stack is updated by a person signed in to the account, and by nothing else. For a
   day of December 2026 the template also made a role, `blood-aws-proof-deployer`, with
   which a workflow updated the stack. A review found that the role could give itself any
   policy, and that every job of the proof could assume it, which made it administrator
   of the account in effect: it was removed, in 1.7.1. Nothing suggests that it was
   misused. If you deployed the template of 1.7.0 in an account of your own, run the
   command above again: CloudFormation then deletes that role.

   In the console instead: CloudFormation, Create stack, "With new resources", upload
   `aws-proof/role.yaml`, name the stack `blood-aws-proof`, leave the parameters as they
   are, tick "I acknowledge that AWS CloudFormation might create IAM resources with custom
   names", and read `RoleArn` on the tab Outputs.

   An account that already has GitHub as an identity provider
   (`token.actions.githubusercontent.com`, under IAM, Identity providers) cannot have a
   second: add `--parameter-overrides CreateOidcProvider=false` to the command.

   **Updating the stack**, when `aws-proof/role.yaml` changed (a new part, a statement
   more): the same command, with the repository given again. In AWS CloudShell:

   ```sh
   pip3 install --quiet cfn-flip && curl -fsSL -O https://raw.githubusercontent.com/guizmaii-opensource/blood-aws/main/aws-proof/role.yaml -O https://raw.githubusercontent.com/guizmaii-opensource/blood-aws/main/aws-proof/compact.py && python3 compact.py < role.yaml > role.json && aws cloudformation deploy --region us-east-1 --stack-name blood-aws-proof --template-file role.json --capabilities CAPABILITY_NAMED_IAM --parameter-overrides GitHubRepository=guizmaii-opensource@143508362/blood-aws@1509719105 && aws cloudformation describe-stacks --region us-east-1 --stack-name blood-aws-proof --query 'Stacks[0].Outputs' --output table
   ```

   Pass `--parameter-overrides GitHubRepository=...` on every update. A stack keeps the
   values its parameters were last given, and not the defaults of a newer template: an
   update without the override keeps the repository the stack was made with, and the
   role then goes on trusting that one (a stack made before the template knew of
   immutable subjects trusts `owner/name`, which GitHub no longer sends here). When the
   repository is all that would change, CloudFormation says "No changes to deploy" and
   changes nothing. The line `Subject` of the outputs shows what the role trusts: it has
   to read `repo:guizmaii-opensource@143508362/blood-aws@1509719105:environment:aws-proof`.
   An account whose stack was made with `CreateOidcProvider=false` needs no second
   override: that value is kept.

   The update changes IAM only, and needs nothing else done: it adds roles and policies
   and changes the policies of the roles that are there, whose names and ARNs stay.

   IAM is the same in every region, so the region of the stack does not decide where a run
   may work.

4. In the repository on GitHub, make the environment `aws-proof` (Settings, Environments),
   **before the first run**. The role trusts the tokens of that environment of that
   repository and no other, so its rules are what guards the account: under "Deployment
   branches and tags", choose "Selected branches and tags" and allow the branch `main`
   alone.

   Make it by hand, and first: a workflow that names an environment that does not exist
   makes GitHub create it, with no rule at all, and the first run would then have run from
   whatever branch it was started on.

   Add no required reviewers. Every job of a run names the environment, the last one too,
   which deletes what is left: each would wait for an approval of its own, and a run whose
   last job waits for one that never comes leaves in the account what its parts made. The
   branch rule and the fact that only someone who may write to the repository can start
   the workflow are the guard.

   The role trusts the repository by the subject GitHub writes into its tokens. This
   organization uses immutable subjects, so that is the names with their ids,
   `guizmaii-opensource@143508362/blood-aws@1509719105`, the default of the parameter
   `GitHubRepository`: a renamed organization or a transferred repository no longer
   matches, and neither does whoever later takes the old name. A fork of the project in an
   organization without immutable subjects passes `owner/name`, and deploys again or
   deletes the stack when the name changes hands.

## A run

Actions, "AWS proof", Run workflow, with the ARN of the role. Or:

```sh
gh workflow run aws-proof.yml --repo guizmaii-opensource/blood-aws -f role-arn=arn:aws:iam::123456789012:role/blood-aws-proof -f region=us-east-1 -f parts=quick
```

The role has to be the one the stack makes, named `blood-aws-proof`: the workflow refuses
the ARN of any other role, here and in the variable of the schedule below.

`parts` is `quick`, `all`, or names of parts separated by spaces. The first run should be
`quick`. `all` is every part but `refresh`, which runs only when it is named.

### Every week, by itself

Once a run by hand was green, the same workflow can run `quick` in `us-east-1` every Monday
at 03:17 UTC. Give the repository the ARN of the role as a **variable** (not a secret: it
names a role, and is no key): Settings, Secrets and variables, Actions, Variables, "New
repository variable", `AWS_PROOF_ROLE_ARN`. Or:

```sh
gh variable set AWS_PROOF_ROLE_ARN --repo guizmaii-opensource/blood-aws --body arn:aws:iam::123456789012:role/blood-aws-proof
```

Make it a variable of the repository, not of the environment: the job that reads it names
no environment. Without the variable, the scheduled run ends green and says that it did
nothing. Delete the variable to stop the weekly runs.

A scheduled run that fails opens the issue "AWS proof failed" (label `aws-proof`), with the
parts that failed and the run, and the next green one closes it. When the last job could
not show that the account is clean, the issue begins with that. GitHub runs a schedule from
the default branch only, which is the branch the environment allows, and switches the
schedules of a repository off after sixty days without a commit: it says so by e-mail.

## What the stack makes

Nothing that costs: IAM only.

| What | Name | For |
|---|---|---|
| An identity provider | `token.actions.githubusercontent.com` | GitHub's tokens. No thumbprint: IAM trusts GitHub by its own list of certificate authorities. |
| The role of the workflow | `blood-aws-proof` | Assumed with a token whose audience is `sts.amazonaws.com` and whose subject is exactly `repo:guizmaii-opensource@143508362/blood-aws@1509719105:environment:aws-proof`. A session lasts an hour at most. Eight managed policies, `blood-aws-proof-lambda`, `-events`, `-signing`, `-cloudfront`, `-tokens`, `-telemetry`, `-credentials`, `-streams`: a role takes ten, and the largest of them is under three quarters of what IAM lets a policy hold. |
| An execution role | `blood-aws-proof-function` | What a function of the proof runs as: its logs, and reading the queue and the streams that feed it. For the functions of the part `app`, which call AWS themselves: reading an object, writing an item, sending to a queue and a topic of the proof, and an event of the source `blood-aws.proof` on the default bus. |
| A role for EventBridge Scheduler | `blood-aws-proof-scheduler` | Invoking a function of the proof. |
| A role to assume | `blood-aws-proof-session` | The proof of session credentials. It may do nothing. |
| A role for the collector | `blood-aws-proof-collector` | What the OpenTelemetry collector of the part `telemetry` runs as, in a container: it may send trace segments to AWS X-Ray and nothing else. The role of the workflow assumes it for a quarter of an hour, so its own credentials never enter the container. |
| A role for a build | `blood-aws-proof-build` | What the build of the part `credentials` runs as in AWS CodeBuild: its log, its source, and assuming `blood-aws-proof-chain`. |
| A role and an instance profile | `blood-aws-proof-instance` | What the EC2 instance of the part `credentials` runs as: assuming `blood-aws-proof-chain`, and nothing else. |
| Three roles to assume | `blood-aws-proof-chain`, `-chain2`, `-tagged` | The profiles of the part `credentials`: a role with an external id, a role assumed from it, and a role that asks for a session tag. The last two may do nothing. |
| A permissions boundary | `blood-aws-proof-boundary` | On the nine roles above: whatever is attached to them later, they stay inside it. |

The role of the workflow may create, change and delete only what is named
`blood-aws-proof-...` (and, for three services, `blood-aws-example...`, which the examples
name), wherever the service lets a policy say so. Where a service chooses the id, the
role is held by another mark, and the template says which beside the statement, with the
page of AWS it was read on:

- a security group and an instance of Amazon EC2 and a distribution of Amazon CloudFront
  by the tag `blood-aws-proof=true`, which the role must give in the call that makes them.
  For a security group and an instance it can give it at no other time, and an instance
  is held to one type besides (`t3.nano`), to the instance profile of the stack and to a
  metadata service that asks for a token. For a distribution CloudFront has no such
  rule, so the role could tag a distribution it did not make: in an account that is for
  the proof alone there is none;
- an HTTP API of API Gateway by its name;
- a database of Amazon RDS, beside its name, by its class and engine (`db.t4g.micro`,
  PostgreSQL), and a serverless cache of Amazon ElastiCache by its limits (1 GB, 1000
  ECPUs a second), so that neither can be made bigger than the proof asks;
- an event on the default bus of Amazon EventBridge by its source, `blood-aws.proof`;
- a model of Amazon Bedrock by its id: Amazon Nova Micro, through its inference profiles,
  and no other.

What no policy can hold, and why: the public keys, key groups and origin access controls
of CloudFront (no tags and no condition keys; they cost nothing and give nothing until a
distribution names them), a Multi-Region Access Point of Amazon S3 (its ARN has an alias S3
chooses; the objects behind it are still held to the buckets of the proof), the node type
of a cluster of Amazon MemoryDB (the service has no key for it), a sentence spoken by
Amazon Polly and transcribed by Amazon Transcribe (neither action takes a resource, and
neither keeps anything), and the calls that list.

The part `services` gets no permission of its own but one call that lists
(`ec2:ListImagesInRecycleBin`): of the calls of its table, 378 with the models of 28 December 2026, the role may make twelve, and the others
are to be refused by their service.

**The role cannot write IAM**: it creates no
role, no user and no policy. It may hand a role of the stack to its service and to no
other (`iam:PassRole`): the execution role to AWS Lambda, the role of EventBridge Scheduler
to it, the role of a build to AWS CodeBuild, the role of an instance to Amazon EC2. It may
assume three roles of the stack (`blood-aws-proof-session`, `-collector`, `-chain`), each
of which trusts it by name. The one exception is `iam:CreateServiceLinkedRole` for API Gateway, Amazon
RDS, Amazon ElastiCache and Amazon MemoryDB, which make such a role for themselves the first
time they are used in an account.

## What a run costs

Estimates for `us-east-1`, from AWS's price lists as they stood at the end of 2026: read
them again before you rely on one. A new account's free tier covers some of it.

| Parts | Lasts | Costs about |
|---|---|---|
| `quick`: lambda, events, signing, examples, telemetry | 20 to 40 minutes, the parts side by side | under 0.10 USD: requests by the hundred, one Kinesis shard for some minutes, log lines kept a day |
| cloudfront | 15 to 40 minutes | under 0.01 USD |
| elasticache | 10 to 25 minutes | about 0.01 USD: a serverless cache is billed for 100 MB at least while it exists |
| rds | 20 to 35 minutes | about 0.02 USD: a `db.t4g.micro`, 20 GB and a public IPv4 address for half an hour |
| memorydb | 45 to 90 minutes | about 0.10 USD: a `db.t4g.small` node for an hour |
| mrap | 15 to 60 minutes | nothing to speak of |
| app | 6 to 9 minutes, and the build (some ten minutes more, for a CRT built on Ubuntu 22.04 in a container) | under 0.01 USD: under a hundred invocations, some hundred requests to a table billed by the request, ten small objects |
| credentials | 8 to 15 minutes | about 0.01 USD: one build of a minute on the smallest machine of AWS CodeBuild, a `t3.nano` with 8 GB and a public IPv4 address for about three minutes |
| streams | about 6 minutes | under 0.05 USD: a Kinesis shard and a consumer for some minutes, under a minute of Amazon Transcribe, some hundred tokens of Amazon Nova Micro, a live tail of under two minutes |
| transfer | 15 to 25 minutes | about 0.10 USD, 0.15 with retries: 1.3 GB sent to Amazon S3 and 0.9 GB read back to a runner outside AWS, which is billed as data transfer out |
| load | 9 to 12 minutes | about 0.10 USD: some 150,000 requests to a DynamoDB table billed by the request, two Kinesis shards billed by the hour |
| services | about 25 minutes, ten of them the build | nothing: some 400 calls that list or are refused |
| refresh | 17 minutes | nothing: some dozens of requests to STS, which are free |
| `all`: every part but refresh | up to an hour and a half, the parts side by side | about 0.60 USD |

None of the estimates of the last seven parts was read again on AWS's price lists, and
none of those parts has run: the first run of each says what it costs.

The parts `rds` and `memorydb`, and the check of `credentials` on an EC2 instance, work in
the default VPC of the region. A region without one (an account can delete it) makes the
first check of `rds` and of `memorydb` fail, and leaves the check on an instance out, each
with the command that makes one: `aws ec2 create-default-vpc --region us-east-1`. A default
VPC costs nothing. No part makes a network.

The weekly run is `quick`: 52 runs a year at under 0.10 USD each, so under 5.20 USD a
year, or under 0.45 USD a month.

What would cost is something left running. Every job deletes what it made, also after a
failure, and the last job of a run looks for the prefix in the four regions a run may
work in (`us-east-1`, `us-west-2`, `eu-west-1`, `ap-southeast-2`; the workflow offers no
other, and the scripts refuse any other) and once for what has no region. It fails when
anything is left, and it fails when it could not ask: a list that AWS refused or that
failed is named in its summary as not checked, with where to look by hand, and is never
read as empty. It does not look in other regions. If you made something by hand under the
prefix elsewhere, it is yours to delete.

A green last job means: every list was answered, in those regions, and every one was
empty. A red one means the account is not known to be clean. Read its summary.

## Deleting everything

What runs left, if a run was killed before its last job: start the workflow once more with
any part, since the last job deletes what any run made. Or, with credentials of an
administrator, from a clone:

```sh
AWS_REGION=us-east-1 aws-proof/teardown.sh --all
```

It goes through the four regions whatever `AWS_REGION` says, closes the function URLs
first (they are public), deletes, waits for what AWS deletes in its own time, and then
lists again. Its exit status is 0 only when every list was answered and empty. The event
bus the example of EventBridgeV2 makes is asked for through a program of this repository,
`proof.buses.main`, which teardown builds when `blood` and the CRT are there
(`scripts/build-crt.sh`); without them it says that those buses were not checked, and
fails.

The stack:

```sh
aws cloudformation delete-stack --region us-east-1 --stack-name blood-aws-proof && aws cloudformation wait stack-delete-complete --region us-east-1 --stack-name blood-aws-proof
```

What neither deletes, and what costs nothing: an EC2 instance of the part `credentials`
that was terminated, which EC2 lists for an hour more; the service-linked roles that API
Gateway, RDS, ElastiCache and MemoryDB made for themselves (IAM, Roles, names that begin with
`AWSServiceRoleFor`), the default subnet group RDS made, and the environment `aws-proof` on
GitHub.

Closing the account ends all of it.
