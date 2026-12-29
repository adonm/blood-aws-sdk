# Part `transfer`: what has to go into the shared files

New files of this part, already committed: `aws-proof/parts/transfer.sh`,
`aws-proof/programs/transfer.blood`, `aws-proof/cut_proxy.py`. Nothing below is in a shared
file yet.

Nothing of this part has run on AWS. What was checked on this machine is at the end.

## 1. IAM: statements for `aws-proof/role.yaml`

All for `ProofSigningPolicy` (the policy that already holds `BucketsOfTheProof`).

**a. More actions for the statement `BucketsOfTheProof`** (same resources,
`arn:...:s3:::blood-aws-proof-*` and `.../*`):

```yaml
              # Part transfer: a bucket that keeps versions (PutBucketVersioning), its
              # versions listed (ListObjectVersions) and each read and deleted by its id.
              - s3:PutBucketVersioning
              - s3:GetBucketVersioning
              - s3:ListBucketVersions
              - s3:GetObjectVersion
              - s3:DeleteObjectVersion
```

Why: `versioned` calls PutBucketVersioning; `versions` calls ListObjectVersions
(`s3:ListBucketVersions`), GetObject with a version id (`s3:GetObjectVersion`) and
DeleteObjects with version ids (`s3:DeleteObjectVersion`). `s3:GetBucketVersioning` is for
teardown, which asks whether a bucket keeps versions before it empties it. Everything else
the part calls on a general purpose bucket is allowed already: multipart uploads
(`s3:PutObject`, `s3:AbortMultipartUpload`, `s3:ListMultipartUploadParts`,
`s3:ListBucketMultipartUploads`), CopyObject and UploadPartCopy (`s3:GetObject` on the
source, `s3:PutObject` on the target), tags, DeleteObjects (`s3:DeleteObject`), HeadBucket
(`s3:ListBucket`), ListBuckets (`s3:ListAllMyBuckets`). An S3 ARN holds no region, so the
bucket in the second region needs nothing more.

**b. A directory bucket of S3 Express One Zone:**

```yaml
          # Part transfer: a directory bucket of S3 Express One Zone. Its objects are not
          # authorized call by call: CreateSession is, and the session's credentials sign
          # the rest. https://docs.aws.amazon.com/service-authorization/latest/reference/list_amazons3express.html
          - Sid: DirectoryBucketsOfTheProof
            Effect: Allow
            Action:
              - s3express:CreateBucket
              - s3express:DeleteBucket
              - s3express:CreateSession
            Resource: !Sub "arn:${AWS::Partition}:s3express:*:${AWS::AccountId}:bucket/blood-aws-proof-*"
```

**c. A plain access point:**

```yaml
          # Part transfer: an access point of a bucket of the proof, named by the proof.
          # Unlike a Multi-Region Access Point, its ARN holds its name.
          # https://docs.aws.amazon.com/service-authorization/latest/reference/list_amazons3.html
          # (resource type `accesspoint`)
          - Sid: AccessPointsOfTheProof
            Effect: Allow
            Action:
              - s3:CreateAccessPoint
              - s3:DeleteAccessPoint
              - s3:GetAccessPoint
            Resource: !Sub "arn:${AWS::Partition}:s3:*:${AWS::AccountId}:accesspoint/blood-aws-proof-*"
          - Sid: ObjectsThroughAnAccessPointOfTheProof
            Effect: Allow
            Action:
              - s3:GetObject
              - s3:PutObject
              - s3:DeleteObject
            Resource: !Sub "arn:${AWS::Partition}:s3:*:${AWS::AccountId}:accesspoint/blood-aws-proof-*/object/*"
```

The Service Authorization Reference lists `accesspoint` as the one resource
`s3:CreateAccessPoint` and `s3:DeleteAccessPoint` need, and
`accesspoint/NAME/object/KEY` as a resource of the three object actions (read there on
2026-12-29, as were the three `s3express` actions and their `bucket/NAME` ARN). S3 asks
that the bucket behind an access point allows the request too, which `BucketsOfTheProof`
does for the buckets of the proof. Not tried.

**d. More actions for the statement `List`** (`Resource: "*"`, read-only):

```yaml
              - s3express:ListAllMyDirectoryBuckets
              - s3:ListAccessPoints
```

Why: teardown and the sweep look for directory buckets and access points that a failed
check left. Neither action takes a resource.

**e. KMS: probably nothing.** `sse` puts objects with `aws:kms` and names no key, which is
the AWS managed key `aws/s3`. Its key policy, which AWS writes, allows every principal of
the account that calls through S3. AWS's page on SSE-KMS says a caller needs
`kms:GenerateDataKey` (and `kms:Decrypt` for a multipart upload) "on the key", and does not
say whether the key policy of `aws/s3` alone is enough for a role without a KMS statement.
I believe it is, and did not see it. If the check `SSE-S3, and SSE-KMS with the key aws/s3`
fails with `AccessDenied` that names `kms:GenerateDataKey`, this is the narrowest statement
I know of; it cannot name the key, whose id differs by account and region, so it is held to
calls S3 makes and to the alias:

```yaml
          - Sid: TheKeyAwsManagesForS3
            Effect: Allow
            Action:
              - kms:GenerateDataKey
              - kms:Decrypt
            Resource: !Sub "arn:${AWS::Partition}:kms:*:${AWS::AccountId}:key/*"
            Condition:
              StringLike:
                "kms:ViaService": "s3.*.amazonaws.com"
              "ForAnyValue:StringEquals":
                "kms:ResourceAliases": alias/aws/s3
```

## 2. Lines for the shared scripts

**`aws-proof/programs/package.blood`**, two dependencies more:

```
        Dep { name: "aws.s3transfer", caps: [.Clock, .Env, .Random] }
        Dep { name: "aws.s3control", caps: [.Clock, .Env, .Random] }
```

**`aws-proof/run.sh`**: add `transfer` to the comment at the top, to the usage line and to
the `case` that accepts a part; add `transfer` to `build_programs ...` under `--build`.

**`aws-proof/teardown.sh`**: three things.

1. `empty_bucket` does not delete versions. After its `aws s3 rm` line:

```sh
  # A bucket that keeps versions (part transfer): every version and delete marker, a
  # thousand to a request.
  while :; do
    versions=$(aws s3api list-object-versions --bucket "$1" --max-items 1000 --output json 2>/dev/null |
      jq -c '{Objects: ([.Versions[]?, .DeleteMarkers[]?] | map({Key, VersionId})), Quiet: true}') || break
    [ "$(printf '%s' "$versions" | jq '.Objects | length')" -gt 0 ] || break
    try aws s3api delete-objects --bucket "$1" --delete "$versions" || break
  done
```

   The bucket `blood-aws-proof-RUN-xreg` is in a second region. `buckets` lists every
   region already; `aws s3 rm` and `aws s3api delete-bucket` are sent to the region of the
   sweep and follow S3's redirect to the bucket's own (AWS CLI v2). Not tried.

2. Two kinds more, both by region. In the list of functions:

```sh
directory_buckets() { listed aws s3api list-directory-buckets --query 'Buckets[].Name' --output text | with_prefix; }
plain_access_points() { listed aws s3control list-access-points --account-id "$ACCOUNT" --query 'AccessPointList[].Name' --output text | with_prefix; }
```

   in `KINDS`: `directory_buckets plain_access_points`; in `by_hand`:

```sh
    directory_buckets) echo "Amazon S3, Directory buckets: aws s3api list-directory-buckets" ;;
    plain_access_points) echo "Amazon S3, Access Points: aws s3control list-access-points --account-id ACCOUNT" ;;
```

   in `delete_everything`, before the loop over `buckets` (an access point goes before its
   bucket):

```sh
  for name in $(plain_access_points); do
    say "delete the access point $name"
    try aws s3control delete-access-point --account-id "$ACCOUNT" --name "$name"
  done
  for name in $(directory_buckets); do
    say "delete the directory bucket $name"
    empty_bucket "$name"
    try aws s3api delete-bucket --bucket "$name"
  done
```

   `aws s3api list-directory-buckets` is in AWS CLI 2.15 and later. In a region without
   S3 Express One Zone the call fails, and `listed` then names the kind as not asked: if
   the sweep is to stay green there, ask only in the regions `transfer.sh` has a zone for
   (us-east-1, us-west-2, eu-west-1, ap-southeast-2: all four of `PROOF_REGIONS`).

3. Nothing for the proxy: it is a process of the check, stopped by the check.

**`.github/workflows/aws-proof.yml`**:

- the description of the input `parts` and the list of what `quick`/`all` are: `transfer`
  is neither in `quick` nor in `all` unless the owner wants 1.3 GB a week; I would run it
  when named.
- in the `case` of the job `plan`: `transfer) code=tr minutes=40 ;;`
- tools: `python3`, `curl`, `sha256sum`, `cmp`, `head`: all on `ubuntu-latest`. No client
  to generate. Disk: 300 MiB twice in `$RUNNER_TEMP` for a moment.
- no input of its own. `PROOF_TRANSFER_MIB` (default 300) sets the size of the file, should
  a smaller run be wanted; the bound on memory follows it (a third).

## 3. Text for `docs/project/aws-proof.md`

Row for the table of parts:

```
| `transfer` | Three buckets, one of them in a second region and one that keeps versions; a directory bucket; an access point | [`aws.s3transfer`](/guide/s3) with a file of 300 MiB: up in 38 parts, four at once, with a CRC64NVME of the whole object, back in ranges, and the same file by `cmp` and `sha256sum`; every checksum a multipart upload can state, of the whole object and of its parts, as S3 keeps it; the same 300 MiB written as they come with a checksum behind them and read as they arrive, in a process that never holds a third of them; a body of unknown length; an upload whose source breaks and one that is cut off, which leave no part; a stated checksum, a part and a streamed body that are wrong, each refused; `CopyObject` and `UploadPartCopy`; a key of spaces, `+`, `%`, `?`, `#` and three scripts; tags that are not ASCII; SSE-S3 and SSE-KMS; versions listed in pages and deleted with `DeleteObjects`; presigned PUT and GET of 8 MiB sent by `curl`; a directory bucket with one session for five calls; an access point; a bucket in another region through `aws.Call.S3Redirect`; the dual-stack and FIPS endpoints; a download through a proxy that cuts connections, sent again range by range, and a stream that fails where it is cut |
```

For "What the first run may trip over":

```
- **The part `transfer`.** Nothing of it ran on AWS before its first run. Read in AWS's
  documentation and not seen: that a part or a streamed body one bit of which changes on
  the way is refused as `BadDigest` or `XAmzContentSHA256Mismatch` with status 400; that a
  bucket told to keep versions does so within the minutes the part gives it (S3 says up to
  fifteen; the part asks first and looks last, and waits for five puts in a row that are
  answered with a version); the zone of S3 Express One Zone it names for each region; that
  `aws s3api` of the runner knows directory buckets; that the role needs no KMS statement
  for the key `aws/s3`. Four things are questions and fail nothing: SHA-512 in a multipart
  upload, `ObjectChecksum.None` under the default settings, a streamed `PutObject` without
  a length, metadata that is not ASCII. The proxy that cuts connections was tried with
  `curl` on a local server, never between the library and S3.
```

Cost and time, for the section that states them: about 1.3 GB sent to S3 and 0.9 GB read
back, all from a runner outside AWS, so the 0.9 GB are billed as data transfer out
(0.09 USD/GB as I remember the price, not read again: about 0.08 USD); some 400 requests of the PUT class and 300 of the GET class
(under 0.01 USD); storage of under 1 GB for minutes, and 2 MB in S3 Express One Zone
(nothing that rounds to a cent); two KMS requests. **About 0.10 USD a run**, 0.15 with
retries. Time: about 15 to 25 minutes on a GitHub runner, most of it the three passes of
300 MiB (the runner's uplink decides) and the minutes S3 is given for versioning;
`minutes=40` is the limit proposed.

## 4. By hand

Nothing, once the stack of `role.yaml` is updated with the statements above.

## What was verified on this machine, and what was not

- `blood check` and `blood lint` of `aws-proof/programs/transfer.blood`: `ok: check`,
  `ok: 0 lint findings`. `blood build proof.transfer.main --release`: built; without a
  mode it prints its usage and exits 1.
- `shellcheck -x -s sh aws-proof/parts/transfer.sh`: clean. `sh -n`: parses.
- `aws-proof/cut_proxy.py` with `curl` through it to a local server: the first transfer was
  cut after 2 MB (`curl: (18) transfer closed with 4001179 bytes remaining`), the second
  came whole and equal; a host that is not of amazonaws.com was refused.
- Not verified: every check of the part, since each needs S3. The program was not run
  against anything: this sandbox has no emulator and no credentials, and a run of the `cut`
  mode towards S3 with made-up credentials, to see the proxy and the CRT together, was
  refused by the sandbox's permission check, rightly.

## Features asked for that are not in the library, or not as asked

- **Corrupting a part on purpose**: the library has no switch for it, and should not. The
  program does it with a transport layer of its own (`Garbling`) beneath `aws.Call.Live`,
  which is what a layer is for; nothing was added to the library.
- **Pages for `ListObjectVersions` and `ListMultipartUploads`**: the generated client has
  `aws.s3.pages` for `list_objects_v2`, `list_parts`, `list_buckets` and
  `list_directory_buckets` only. The program pages the two by hand with their markers.
- **Composite CRC64NVME, full-object SHA-1/SHA-256**: refused by the transfer manager
  before anything is sent, as S3 has no such checksum; the part checks the refusal.
- **Virtual-hosted against path style**: the part `signing` proves it already; here only
  the endpoints check asks for path style, to read the host.
- **A retry of a stream that breaks**: documented as the caller's to do
  (`docs/guide/streams.md`), and the part checks exactly that: the read fails.
