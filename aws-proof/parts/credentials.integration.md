# The parts `credentials` and `refresh`: what the shared files need

The branch `proof-creds` adds `aws-proof/parts/credentials.sh`, `aws-proof/parts/refresh.sh`
and `aws-proof/programs/creds.blood` (the program `proof.creds.main`). It changes no shared
file. Everything below was applied to a working copy and checked there: `cfn-lint` on
`role.yaml`, `shellcheck -x` on the scripts, `actionlint` on the workflow, and both parts
run against stand-ins of the services. None of it has run on AWS.

## 1. `aws-proof/role.yaml`

The parts make no IAM role: like the roles of Lambda and of EventBridge Scheduler, the five
roles they need are made by the stack, under the permissions boundary. A run could not make
them without `iam:CreateRole`, which the role of the workflow does not have and should not
get.

### The permissions boundary (`ServiceRoleBoundary`)

A boundary limits what a role may do with its own policies, so each of the three things the
new roles do has to be inside it. The statement `WriteItsOwnLogs` gets a second resource,
since the log group of a build is not under `/aws/lambda/`:

```yaml
            Resource:
              - !Sub "arn:${AWS::Partition}:logs:*:${AWS::AccountId}:log-group:/aws/lambda/blood-aws-proof-*"
              # The log group of the build of the part `credentials`.
              - !Sub "arn:${AWS::Partition}:logs:*:${AWS::AccountId}:log-group:blood-aws-proof-*"
```

and two statements are added after it:

```yaml
          # The part `credentials`: a build of AWS CodeBuild reads its source from a
          # bucket of the run, and each role of that part assumes the next one.
          - Sid: ReadTheSourceOfABuild
            Effect: Allow
            Action:
              - s3:GetObject
              - s3:GetObjectVersion
              - s3:GetBucketLocation
            Resource:
              - !Sub "arn:${AWS::Partition}:s3:::blood-aws-proof-*"
              - !Sub "arn:${AWS::Partition}:s3:::blood-aws-proof-*/*"
          - Sid: AssumeTheNextRoleOfTheCredentialsPart
            Effect: Allow
            Action: sts:AssumeRole
            Resource:
              - !Sub "arn:${AWS::Partition}:iam::${AWS::AccountId}:role/blood-aws-proof-chain"
              - !Sub "arn:${AWS::Partition}:iam::${AWS::AccountId}:role/blood-aws-proof-chain2"
              - !Sub "arn:${AWS::Partition}:iam::${AWS::AccountId}:role/blood-aws-proof-tagged"
```

Why: `ReadTheSourceOfABuild` lets the build role read the zip of the run's bucket, which
AWS CodeBuild fetches with the role of the project. `AssumeTheNextRoleOfTheCredentialsPart`
lets the build role and the instance role assume `blood-aws-proof-chain`, and that one
assume `blood-aws-proof-chain2` and `blood-aws-proof-tagged`. The trust policy of each
target names the role that assumes it, and within one account that alone would do for a
session without a boundary; with a boundary on the caller, the boundary has to allow the
call too (IAM User Guide, "Policy evaluation logic", identity-based policies with
boundaries). This reading was not tried on AWS.

### Five roles and an instance profile

Before the comment `# The role of the workflow.`:

```yaml
  # The roles of the part `credentials`. None may do anything but assume the next one, and
  # ask STS who it is, which needs no permission.
  #
  # What a build of AWS CodeBuild runs as: it reads its source, writes its log, and
  # assumes ChainRole. CodeBuild sends aws:SourceAccount when it assumes the role of a
  # project, and AWS recommends the condition:
  # https://docs.aws.amazon.com/codebuild/latest/userguide/cross-service-confused-deputy-prevention.html
  BuildRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: blood-aws-proof-build
      Description: What the build of the blood-aws proof runs as in AWS CodeBuild. It reads its source, writes its log and assumes blood-aws-proof-chain.
      PermissionsBoundary: !Ref ServiceRoleBoundary
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal:
              Service: codebuild.amazonaws.com
            Action: sts:AssumeRole
            Condition:
              StringEquals:
                "aws:SourceAccount": !Ref AWS::AccountId
      Policies:
        - PolicyName: build
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action:
                  - logs:CreateLogStream
                  - logs:PutLogEvents
                Resource: !Sub "arn:${AWS::Partition}:logs:*:${AWS::AccountId}:log-group:blood-aws-proof-*"
              - Effect: Allow
                Action:
                  - s3:GetObject
                  - s3:GetObjectVersion
                  - s3:GetBucketLocation
                Resource:
                  - !Sub "arn:${AWS::Partition}:s3:::blood-aws-proof-*"
                  - !Sub "arn:${AWS::Partition}:s3:::blood-aws-proof-*/*"
              - Effect: Allow
                Action: sts:AssumeRole
                Resource: !Sub "arn:${AWS::Partition}:iam::${AWS::AccountId}:role/blood-aws-proof-chain"

  # What the EC2 instance of the part `credentials` runs as: it assumes ChainRole, and
  # that is all. It reads and writes Amazon S3 through presigned URLs, with no permission
  # of its own. No condition on the trust, as AWS writes the trust policy of a role for
  # EC2: https://docs.aws.amazon.com/IAM/latest/UserGuide/id_roles_use_switch-role-ec2.html
  # What holds the role to this account is iam:PassRole, as for FunctionRole.
  InstanceRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: blood-aws-proof-instance
      Description: What the EC2 instance of the blood-aws proof runs as. It assumes blood-aws-proof-chain.
      PermissionsBoundary: !Ref ServiceRoleBoundary
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal:
              Service: ec2.amazonaws.com
            Action: sts:AssumeRole
      Policies:
        - PolicyName: instance
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action: sts:AssumeRole
                Resource: !Sub "arn:${AWS::Partition}:iam::${AWS::AccountId}:role/blood-aws-proof-chain"

  InstanceProfile:
    Type: AWS::IAM::InstanceProfile
    Properties:
      InstanceProfileName: blood-aws-proof-instance
      Roles:
        - !Ref InstanceRole

  # The role a profile of the shared config file names (`role_arn`), assumed with an
  # external id: by the role of the workflow, by the build and by the instance. The id is
  # no secret here: it stands for the one a third party would be told, and
  # aws-proof/parts/credentials.sh has the same text. A session may be given the one tag
  # TaggedRole asks for, by the role of the workflow alone.
  # https://docs.aws.amazon.com/IAM/latest/UserGuide/id_roles_common-scenarios_third-party.html
  # https://docs.aws.amazon.com/IAM/latest/UserGuide/id_session-tags.html#id_session-tags_permissions-required
  ChainRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: blood-aws-proof-chain
      Description: Assumed by the blood-aws proof through a profile, with an external id. It assumes blood-aws-proof-chain2 and blood-aws-proof-tagged.
      PermissionsBoundary: !Ref ServiceRoleBoundary
      MaxSessionDuration: 3600
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal:
              AWS:
                - !GetAtt ProofRole.Arn
                - !GetAtt BuildRole.Arn
                - !GetAtt InstanceRole.Arn
            Action: sts:AssumeRole
            Condition:
              StringEquals:
                "sts:ExternalId": blood-aws-proof-external
          - Effect: Allow
            Principal:
              AWS: !GetAtt ProofRole.Arn
            Action: sts:TagSession
            Condition:
              StringEquals:
                "aws:RequestTag/blood-aws-proof-stage": tagged
              "ForAllValues:StringEquals":
                "aws:TagKeys": blood-aws-proof-stage
      Policies:
        - PolicyName: next
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action: sts:AssumeRole
                Resource:
                  - !Sub "arn:${AWS::Partition}:iam::${AWS::AccountId}:role/blood-aws-proof-chain2"
                  - !Sub "arn:${AWS::Partition}:iam::${AWS::AccountId}:role/blood-aws-proof-tagged"

  # The second role of a chain: only a session of ChainRole assumes it. It may do nothing.
  Chain2Role:
    Type: AWS::IAM::Role
    Properties:
      RoleName: blood-aws-proof-chain2
      Description: Assumed by a session of blood-aws-proof-chain, to show a role assumed from an assumed role. It may do nothing.
      PermissionsBoundary: !Ref ServiceRoleBoundary
      MaxSessionDuration: 3600
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal:
              AWS: !GetAtt ChainRole.Arn
            Action: sts:AssumeRole

  # A role that takes a session of ChainRole only when the session has the tag: what a
  # session tag is shown by. A tag of a session is a tag of its principal:
  # https://docs.aws.amazon.com/IAM/latest/UserGuide/id_session-tags.html
  TaggedRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: blood-aws-proof-tagged
      Description: Assumed by a session of blood-aws-proof-chain that has the tag blood-aws-proof-stage=tagged, and by no other. It may do nothing.
      PermissionsBoundary: !Ref ServiceRoleBoundary
      MaxSessionDuration: 3600
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal:
              AWS: !GetAtt ChainRole.Arn
            Action: sts:AssumeRole
            Condition:
              StringEquals:
                "aws:PrincipalTag/blood-aws-proof-stage": tagged
```

Why each:

- `BuildRole`: what the build of AWS CodeBuild runs as. The check is that the library finds
  these credentials through the container endpoint, and that a profile with
  `credential_source = EcsContainer` assumes `ChainRole` from them.
- `InstanceRole` and `InstanceProfile`: what the EC2 instance runs as. The check is that the
  library finds these credentials through the metadata service with a token, and that a
  profile with `credential_source = Ec2InstanceMetadata` assumes `ChainRole` from them. The
  instance has no permission on Amazon S3: it reads the program and writes its output
  through URLs the library presigns on the runner.
- `ChainRole`: the role of `role_arn` in the profiles, with an external id. The id
  `blood-aws-proof-external` is also in `aws-proof/parts/credentials.sh` (`EXTERNAL_ID`):
  the two have to agree.
- `Chain2Role`: a role assumed from an assumed role (three profiles deep).
- `TaggedRole`: opens only to a session of `ChainRole` that has the session tag, which is
  how a session tag is shown to have arrived.

### The role of the workflow

One line under `ManagedPolicyArns` of `ProofRole`:

```yaml
        - !Ref ProofCredentialsPolicy
```

and the policy, before `Outputs:`:

```yaml
  # The part `credentials`. The roles it assumes and hands over are those above; what it
  # makes is a build project of AWS CodeBuild, named, and one EC2 instance, which has an
  # id of EC2's own and is held to the proof by the tag blood-aws-proof=true it gets in
  # the call that starts it. Every key and resource type here is from
  # https://docs.aws.amazon.com/service-authorization/latest/reference/list_ec2.html
  # https://docs.aws.amazon.com/service-authorization/latest/reference/list_awscodebuild.html
  # https://docs.aws.amazon.com/service-authorization/latest/reference/list_awssystemsmanager.html
  # Its bucket and its log group are covered by ProofSigningPolicy and ProofLambdaPolicy.
  ProofCredentialsPolicy:
    Type: AWS::IAM::ManagedPolicy
    Properties:
      ManagedPolicyName: blood-aws-proof-credentials
      PolicyDocument:
        Version: "2012-10-17"
        Statement:
          # The role a profile names, with and without the session tag. The trust policy
          # of the role says the same; both are written so that neither is relied on alone.
          # By its name: the role trusts this one, and so cannot be referred to here.
          - Sid: TheRoleAProfileNames
            Effect: Allow
            Action:
              - sts:AssumeRole
              - sts:TagSession
            Resource: !Sub "arn:${AWS::Partition}:iam::${AWS::AccountId}:role/blood-aws-proof-chain"
          # It has no resource type. What it decodes is a refusal this role was given.
          - Sid: DecodeARefusal
            Effect: Allow
            Action: sts:DecodeAuthorizationMessage
            Resource: "*"
          - Sid: HandTheRolesOfThisStackToTheirServices
            Effect: Allow
            Action: iam:PassRole
            Resource:
              - !GetAtt BuildRole.Arn
              - !GetAtt InstanceRole.Arn
            Condition:
              StringEquals:
                "iam:PassedToService":
                  - codebuild.amazonaws.com
                  - ec2.amazonaws.com
          - Sid: BuildProjectsOfTheProof
            Effect: Allow
            Action:
              - codebuild:CreateProject
              - codebuild:DeleteProject
              - codebuild:StartBuild
              - codebuild:StopBuild
              - codebuild:BatchGetBuilds
              - codebuild:BatchGetProjects
            Resource: !Sub "arn:${AWS::Partition}:codebuild:*:${AWS::AccountId}:project/blood-aws-proof-*"
          # The image of Ubuntu, by the public parameter Canonical keeps: its ARN has no
          # account. https://documentation.ubuntu.com/aws/aws-how-to/instances/find-ubuntu-images/
          - Sid: TheImageOfUbuntu
            Effect: Allow
            Action: ssm:GetParameter
            Resource: !Sub "arn:${AWS::Partition}:ssm:*::parameter/aws/service/canonical/ubuntu/server/*"
          # One kind of instance, the smallest; with the tag of the proof; with the
          # instance profile of this stack and no other; and with a metadata service that
          # takes requests with a token alone.
          - Sid: StartTheSmallestInstanceWithTheTagOfTheProof
            Effect: Allow
            Action: ec2:RunInstances
            Resource: !Sub "arn:${AWS::Partition}:ec2:*:${AWS::AccountId}:instance/*"
            Condition:
              StringEquals:
                "ec2:InstanceType": t3.nano
                "aws:RequestTag/blood-aws-proof": "true"
                "ec2:MetadataHttpTokens": required
              ArnEquals:
                "ec2:InstanceProfile": !GetAtt InstanceProfile.Arn
          # What RunInstances looks at besides the instance: an image of anyone's (its ARN
          # has no account), and in this account the subnet and the security group of the
          # default VPC, the network interface and the volume it makes.
          - Sid: WhatAnInstanceIsMadeOf
            Effect: Allow
            Action: ec2:RunInstances
            Resource:
              - !Sub "arn:${AWS::Partition}:ec2:*::image/*"
              - !Sub "arn:${AWS::Partition}:ec2:*:${AWS::AccountId}:subnet/*"
              - !Sub "arn:${AWS::Partition}:ec2:*:${AWS::AccountId}:security-group/*"
              - !Sub "arn:${AWS::Partition}:ec2:*:${AWS::AccountId}:network-interface/*"
              - !Sub "arn:${AWS::Partition}:ec2:*:${AWS::AccountId}:volume/*"
          - Sid: TagAnInstanceOnlyAsItIsMade
            Effect: Allow
            Action: ec2:CreateTags
            Resource: !Sub "arn:${AWS::Partition}:ec2:*:${AWS::AccountId}:instance/*"
            Condition:
              StringEquals:
                "ec2:CreateAction": RunInstances
          - Sid: EndAnInstanceOfTheProof
            Effect: Allow
            Action: ec2:TerminateInstances
            Resource: !Sub "arn:${AWS::Partition}:ec2:*:${AWS::AccountId}:instance/*"
            Condition:
              StringEquals:
                "aws:ResourceTag/blood-aws-proof": "true"
          - Sid: List
            Effect: Allow
            Action:
              - codebuild:ListProjects
              - ec2:DescribeInstances
              - ec2:DescribeVpcs
            Resource: "*"
```

Why each statement:

| Statement | Needed by |
|---|---|
| `TheRoleAProfileNames` | Every profile with `role_arn`, the program's own `AssumeRole` calls, and `sts:TagSession` for the session tag. By name and not by `!GetAtt`: `ChainRole` trusts `ProofRole`, which would make a circle (`cfn-lint` E3004). |
| `DecodeARefusal` | `sts:DecodeAuthorizationMessage`, which has no resource type. |
| `HandTheRolesOfThisStackToTheirServices` | `codebuild:CreateProject` with the build role, `ec2:RunInstances` with the instance profile. Two roles, two services, never `*`. |
| `BuildProjectsOfTheProof` | The project `blood-aws-proof-<run>-build`: made, started, read, stopped when it lasts too long, deleted. |
| `TheImageOfUbuntu` | The id of the image, by the public parameter of Canonical. |
| `StartTheSmallestInstanceWithTheTagOfTheProof` | `ec2:RunInstances` on `instance/*`, held to `t3.nano`, the tag, the instance profile of the stack and a metadata service that asks for a token. |
| `WhatAnInstanceIsMadeOf` | The other resources `RunInstances` is authorized on: image, subnet, security group, network interface, volume. |
| `TagAnInstanceOnlyAsItIsMade` | The tags in the call that starts the instance, and at no other time. |
| `EndAnInstanceOfTheProof` | `ec2:TerminateInstances`, only with the tag. |
| `List` | `codebuild:ListProjects`, `ec2:DescribeInstances` (teardown, and the state of the instance), `ec2:DescribeVpcs` (is there a default VPC). |

Left out on purpose: `ec2:CreateVolume`. The check of `DecodeAuthorizationMessage` asks
Amazon EC2 for a volume as a dry run and needs the refusal.

The existing policies already cover the rest: the bucket `blood-aws-proof-<run>-creds` and
its objects (`ProofSigningPolicy`), and the log group `blood-aws-proof-<run>-build`
(`LogsOfTheProof` of `ProofLambdaPolicy`, whose second resource is
`log-group:blood-aws-proof-*`).

The description of the template and its header comment say "four roles"; with these it is
nine.

## 2. `run.sh`, `teardown.sh`, the workflow

`lib.sh` and `aws-proof/programs/package.blood` need nothing: the program uses `aws`,
`aws.crt`, `aws.sts` and `aws.s3`, which the package already depends on, and declares the
one EC2 operation it calls by hand.

The whole change, as `git diff` has it:

```diff
diff --git a/.github/workflows/aws-proof.yml b/.github/workflows/aws-proof.yml
index c2d3382..2db3773 100644
--- a/.github/workflows/aws-proof.yml
+++ b/.github/workflows/aws-proof.yml
@@ -58,8 +58,9 @@ on:
       parts:
         description: >-
           Which parts, separated by spaces: lambda events signing examples telemetry
-          cloudfront elasticache rds memorydb mrap. Or `quick` (the first five: minutes,
-          cents), or `all` (those and cloudfront, elasticache, rds: up to an hour).
+          credentials cloudfront elasticache rds memorydb mrap refresh. Or `quick` (the
+          first six: minutes, cents), or `all` (those and cloudfront, elasticache, rds: up
+          to an hour).
         required: true
         default: quick
         type: string
@@ -119,8 +120,8 @@ jobs:
               ;;
           esac
           case "$PARTS" in
-            quick) PARTS="lambda events signing examples telemetry" ;;
-            all) PARTS="lambda events signing examples telemetry cloudfront elasticache rds" ;;
+            quick) PARTS="lambda events signing examples telemetry credentials" ;;
+            all) PARTS="lambda events signing examples telemetry credentials cloudfront elasticache rds" ;;
           esac
           # For each part: two letters that name what it makes, and how many minutes it
           # may run before it is stopped. Deleting comes after that, with its own limit,
@@ -138,6 +139,8 @@ jobs:
               rds) code=rd minutes=40 ;;
               memorydb) code=md minutes=55 ;;
               mrap) code=mr minutes=50 ;;
+              credentials) code=cr minutes=25 ;;
+              refresh) code=rf minutes=25 ;;
               *)
                 echo "::error::there is no part \`$part\`"
                 exit 1
@@ -233,10 +236,11 @@ jobs:
           role-duration-seconds: 3600
           mask-aws-account-id: true
 
-      # The part `signing` exchanges a token itself, with the provider of the library: a
-      # token of its own, in a file only this user reads. It is good for five minutes.
+      # The parts `signing` and `credentials` exchange a token themselves, with the provider
+      # of the library: a token of their own, in a file only this user reads. It is good
+      # for five minutes.
       - name: A token of GitHub for the web identity provider of the library
-        if: matrix.part == 'signing'
+        if: matrix.part == 'signing' || matrix.part == 'credentials'
         uses: actions/github-script@3a2844b7e9c422d3c10d287c895573f7108da1b3 # v9.0.0
         with:
           script: |
diff --git a/aws-proof/run.sh b/aws-proof/run.sh
index ee72929..cc93861 100755
--- a/aws-proof/run.sh
+++ b/aws-proof/run.sh
@@ -9,7 +9,7 @@
 #   aws-proof/run.sh --scrub         # replaces the id of the account in what a run keeps
 #
 # PART is one of: lambda, events, signing, examples, cloudfront, elasticache, rds,
-# memorydb, telemetry, mrap. Each makes what it needs under the name
+# memorydb, telemetry, mrap, credentials, refresh. Each makes what it needs under the name
 # blood-aws-proof-$PROOF_RUN-..., asks AWS through the programs of aws-proof/programs, and
 # writes one line for each check into $PROOF_OUT/results.tsv. It ends with the status 0
 # when every check passed, 1 when one failed, 2 when it could not start.
@@ -35,7 +35,7 @@
 # run, or else from PROOF_ROLE_ARN, and ends with the status 1 when it knows neither.
 #
 # and on the machine: blood, the CRT (scripts/build-crt.sh), the AWS CLI version 2, curl,
-# jq, openssl, python3, zip, and for the parts that package a function musl-dev (for arm64
+# jq, openssl, python3, zip, for the part `credentials` objdump, and for the parts that package a function musl-dev (for arm64
 # on x86-64 also what scripts/check-lambda.sh names, with PROOF_ARM64_SYSROOT).
 set -eu
 
@@ -44,7 +44,7 @@ PATH="$HOME/.blood/bin:$PATH"
 export PATH
 
 usage() {
-  echo "usage: run.sh lambda|events|signing|examples|cloudfront|elasticache|rds|memorydb|telemetry|mrap" >&2
+  echo "usage: run.sh lambda|events|signing|examples|cloudfront|elasticache|rds|memorydb|telemetry|mrap|credentials|refresh" >&2
   echo "       run.sh --build | --build-sweep | --summary | --scrub" >&2
   exit 2
 }
@@ -80,7 +80,7 @@ if [ "$1" = --build ]; then
   # shellcheck source-path=SCRIPTDIR source=lib.sh
   . "$ROOT/aws-proof/lib.sh"
   build_baws
-  build_programs signing invoke cloudfront tokens xray
+  build_programs signing invoke cloudfront tokens xray creds
   exit 0
 fi
 
@@ -94,7 +94,7 @@ fi
 
 PART=$1
 case $PART in
-  lambda | events | signing | examples | cloudfront | elasticache | rds | memorydb | telemetry | mrap) ;;
+  lambda | events | signing | examples | cloudfront | elasticache | rds | memorydb | telemetry | mrap | credentials | refresh) ;;
   *) usage ;;
 esac
 
diff --git a/aws-proof/teardown.sh b/aws-proof/teardown.sh
index 0ef791c..a858c53 100755
--- a/aws-proof/teardown.sh
+++ b/aws-proof/teardown.sh
@@ -250,6 +250,15 @@ databases() { listed aws rds describe-db-instances --query 'DBInstances[].DBInst
 security_groups() {
   listed aws ec2 describe-security-groups --filters "Name=tag:$PREFIX,Values=true" "Name=group-name,Values=$P*" --query 'SecurityGroups[].GroupId' --output text
 }
+build_projects() { listed aws codebuild list-projects --query 'projects[]' --output text | with_prefix; }
+# The instances of the part `credentials` that are not on their way out: one that is
+# shutting down is gone within the minute, and EC2 lists one that is terminated for an
+# hour more.
+instances() {
+  listed aws ec2 describe-instances \
+    --filters "Name=tag:$PREFIX,Values=true" "Name=tag:Name,Values=$P*" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
+    --query 'Reservations[].Instances[].InstanceId' --output text
+}
 access_points() {
   has_globals || return 0
   listed aws s3control list-multi-region-access-points --region us-west-2 --account-id "$ACCOUNT" --query 'AccessPoints[].Name' --output text | with_prefix
@@ -258,7 +267,8 @@ access_points() {
 # The kinds, in the order the last list names them.
 KINDS='functions layers log_groups queues topics buckets tables streams rules buses buses_v2 schedules http_apis
   sampling_rules distributions key_groups public_keys origin_access_controls caches cache_groups cache_users
-  clusters cluster_acls cluster_users cluster_subnets databases security_groups access_points'
+  clusters cluster_acls cluster_users cluster_subnets databases security_groups access_points
+  build_projects instances'
 
 # by_hand KIND: where to look for a kind that could not be asked: the console, and the
 # command that lists it. The names to look for begin with blood-aws-proof- (and, for a
@@ -293,6 +303,8 @@ by_hand() {
     databases) echo "RDS, Databases (BILLED while they exist): aws rds describe-db-instances" ;;
     security_groups) echo "EC2, Security groups, tag blood-aws-proof: aws ec2 describe-security-groups" ;;
     access_points) echo "Amazon S3, Multi-Region Access Points: aws s3control list-multi-region-access-points --region us-west-2 --account-id ACCOUNT" ;;
+    build_projects) echo "CodeBuild, Build projects: aws codebuild list-projects" ;;
+    instances) echo "EC2, Instances, tag blood-aws-proof (BILLED while they run): aws ec2 describe-instances" ;;
     *) echo "$1" ;;
   esac
 }
@@ -365,6 +377,14 @@ delete_everything() {
     say "delete the cluster $name"
     try aws memorydb delete-cluster --cluster-name "$name"
   done
+  for id in $(instances); do
+    say "terminate the instance $id"
+    try aws ec2 terminate-instances --instance-ids "$id"
+  done
+  for name in $(build_projects); do
+    say "delete the build project $name"
+    try aws codebuild delete-project --name "$name"
+  done
   for name in $(access_points); do
     say "delete the Multi-Region Access Point $name"
     try aws s3control delete-multi-region-access-point --region us-west-2 --account-id "$ACCOUNT" --details "Name=$name"
@@ -432,6 +452,8 @@ delete_everything() {
   gone 300 tables || :
   gone 300 streams || :
   gone 120 queues || :
+  # An instance that was told to end is listed as running for some seconds more.
+  gone 300 instances || :
   if [ -x "$BIN/proof-buses" ]; then
     gone 120 buses_v2 || :
   fi
```

In words:

- `run.sh`: the two names in the `case` of parts and in the usage line; `creds` in the list
  of `--build`.
- `teardown.sh`: two kinds, `build_projects` and `instances`. An instance is found by the
  tag `blood-aws-proof=true` and a `Name` that begins with the prefix, in the states
  pending, running, stopping and stopped; it is terminated first, and waited for. The bucket
  and the log group of the part are found by the kinds that exist.
- The workflow: `credentials` joins `quick` and `all`; `refresh` is in neither and runs only
  when named. Both get a line in the plan (25 minutes each). The step that fetches a token
  of GitHub for the library runs for `credentials` too: the part reads
  `PROOF_WEB_IDENTITY_TOKEN_FILE` and `PROOF_ROLE_ARN`, as `signing` does, and skips its
  two checks of web identity without them. No tool to install: `curl`, `jq`, `zip` and
  `python3` are on the runner, and `objdump` is used only to print the glibc the program
  asks for.

Should `credentials` not be wanted in the weekly run, leave it out of `quick`: nothing else
depends on that.

## 3. `docs/project/aws-proof.md` and `aws-proof/README.md`

A row for the table of parts:

```markdown
| `credentials` | A bucket, a build project of AWS CodeBuild, an EC2 `t3.nano` | Every source of the [default chain](/guide/credentials) with AWS at the other end: a token of GitHub by the variables of the environment and by a profile with `web_identity_token_file`; keys in the environment; profiles of the shared credentials file and of the config file, `AWS_PROFILE` and `default`; `role_arn` with `source_profile`, an external id and a session name, three profiles deep; `credential_process`; the container endpoint inside a build of AWS CodeBuild and `credential_source = EcsContainer`; the metadata service with a token (IMDSv2) on an instance and `credential_source = Ec2InstanceMetadata`. The order of the chain. STS: `AssumeRole` refused for a wrong external id, session tags, a duration and one that is refused, `GetSessionToken`, the endpoint of the region and `sts.amazonaws.com`, `DecodeAuthorizationMessage` on a refusal of Amazon EC2. A clock half an hour off, both ways: `RequestTimeTooSkewed` |
| `refresh` | Nothing | The chain hands out new credentials of a role before the old ones end, in a program that runs for sixteen minutes; credentials that ended are refused as `ExpiredToken` |
```

The sentence above the table becomes: "`quick` is the first six: minutes, and cents. `all`
adds cloudfront, elasticache and rds. memorydb, mrap and refresh run only when they are
named."

For "Left out, and why":

```markdown
A profile of IAM Identity Center or of `aws login`, which a person has to sign in to; a
function on AWS Lambda that calls a service with the credentials of its role, since a
function `baws lambda package` builds is a program without the CRT and has no chain; Amazon
ECS on Fargate, whose container endpoint is the one a build of AWS CodeBuild has, and which
would need a cluster, a task definition, an image and a network for the same answer.
```

For "What the first run may trip over":

```markdown
- **The part `credentials`.** Read and not seen: that a session of a role under a
  permissions boundary needs the boundary to allow `sts:AssumeRole` on a role that trusts
  it; the condition keys of `ec2:RunInstances` (`ec2:InstanceType`, `aws:RequestTag`,
  `ec2:MetadataHttpTokens`, `ec2:InstanceProfile`) and the list of resources that call is
  authorized on; that `sts:TagSession` is asked of the trust policy with `aws:RequestTag`;
  that a build of AWS CodeBuild has `AWS_CONTAINER_CREDENTIALS_RELATIVE_URI` and no keys in
  its environment; that the image `aws/codebuild/standard:7.0` has a glibc of 2.34 or
  later, which the program needs; that an instance of the default VPC gets a public
  address, without which it reaches neither Amazon S3 nor STS. Recorded and not asserted,
  since AWS documents no code for them: the code of `GetSessionToken` refused to the
  credentials of a role, the code STS gives a request signed half an hour off, and whether
  the dry run of Amazon EC2 carries an encoded message. In a region without a default VPC
  the check on an instance is skipped, and says so: the part makes no network.
```

What the part found about the library, for [Limits](/project/limits) or the guide of
credentials, each shown by a check that would fail if it changed:

- Keys in the environment come before `AWS_PROFILE`, so a profile with
  `credential_source = Environment` is never reached by the default chain.
- The region of a profile is not read: `aws.Config.from_env` wants `AWS_REGION` or
  `AWS_DEFAULT_REGION` and fails with `NoRegion` otherwise.
- A profile cannot ask for a duration or session tags; credentials of a role last 900
  seconds and are renewed. The window of renewal is not settable, so its proof takes a
  quarter of an hour (the part `refresh`).
- The clock is not corrected: a clock that is off is refused, and the error says so.

For the table of the README ("What the stack makes"):

```markdown
| A role for a build | `blood-aws-proof-build` | What the build of the part `credentials` runs as in AWS CodeBuild: its log, its source, and assuming `blood-aws-proof-chain`. |
| A role and an instance profile | `blood-aws-proof-instance` | What the EC2 instance of the part `credentials` runs as: assuming `blood-aws-proof-chain`, and nothing else. |
| Three roles to assume | `blood-aws-proof-chain`, `-chain2`, `-tagged` | The profiles of the part `credentials`: a role with an external id, a role assumed from it, and a role that asks for a session tag. The last two may do nothing. |
```

and "On the four roles above" of the boundary becomes "On the nine roles above". For the
table of costs:

```markdown
| credentials | 8 to 15 minutes | about 0.01 USD: one build of a minute on the smallest machine of AWS CodeBuild, a `t3.nano` with 8 GB and a public IPv4 address for about three minutes |
| refresh | 17 minutes | nothing: some dozens of requests to STS, which are free |
```

## 4. Cost, time, and what the owner does by hand

- `credentials`: about 0.01 USD a run (prices of `us-east-1` from memory, not read again:
  0.005 USD a minute for `BUILD_GENERAL1_SMALL`, 0.0052 USD an hour for a `t3.nano`, 0.005
  USD an hour for a public IPv4 address). 8 to 15 minutes: the local checks take under a
  minute, the build is waited for up to 7 minutes and the instance up to 7.
- `refresh`: free; 16 to 17 minutes, of which 15 are waiting.
- By hand, once: deploy the stack again with the new `role.yaml` (the command of the
  README, with `CAPABILITY_NAMED_IAM`). Nothing else. A default VPC in the region is used
  when there is one; without it the check on an instance is skipped.
- If a run is killed: the instance shuts itself down 20 minutes after it started, and its
  shutdown terminates it (`--instance-initiated-shutdown-behavior terminate`); teardown
  finds it and the project by tag and by name.
