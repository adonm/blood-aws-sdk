#!/bin/sh
# Checks that the client of a service that is not checked in can be generated into a project
# outside this workspace the way a user would, and that the project then builds and runs.
#
#   scripts/build-crt.sh && sudo scripts/install-crt.sh   # once
#   scripts/check-add-client.sh MODELS_DIR                # the models from a checkout
#   scripts/check-add-client.sh                           # the models from GitHub, as a user gets them
#   scripts/check-add-client.sh --baws PROGRAM [MODELS_DIR]   # the same, for a built `baws`
#
# The repository the project depends on is a copy of this checkout, committed and tagged in a
# scratch directory and named by a file:// URL, as in scripts/check-consumer.sh. The project
# depends on the runtime and the binding there, and then:
#
#   - scripts/add-client.sh, the way without a clone, generates Amazon Kinesis into it: the
#     script builds the generator at the commit of the project's package.lock;
#   - a second run changes nothing, a run over an older client says what changed, and a
#     directory with someone else's file or another service's client in it is left alone;
#   - the refusals come with their exit statuses, from the generator and through
#     scripts/add-client.sh, which must pass them on: an unknown service, a name several
#     services answer to, a service that is checked in, a lock file whose address is none;
#     and, with MODELS_DIR, a download that is not the model of the pinned commit, the model
#     of another service, a model whose shape name is no identifier;
#   - a model that was not checked against the catalog is said to be unchecked, and one that
#     was is not;
#   - a program that calls the client is checked and built, then run against a port nothing
#     listens on: it must get as far as the connection and end with a ConnectionError. No
#     request is sent, so nothing here shows that the client signs or parses one; the tests
#     of codegen/ and scripts/check-integration.sh are where that is looked at;
#   - `blood run aws.codegen.main -- add`, the way from a clone, generates into the project
#     too, and into the clone itself, where the client is a package like the checked-in ones;
#   - `--test` writes the client's test layer: one more file of the client in the project,
#     which a test of the project then provides, and a package beside the client in the clone.
#
# With MODELS_DIR, the `models` directory scripts/fetch-models.sh fetches whole, nothing is
# fetched from GitHub: the models are served from that checkout through a file:// address,
# which goes through the same download and the same SHA-256 check. The catalog in
# codegen/index.blood is compared with what MODELS_DIR gives, so a COMMIT changed in
# scripts/fetch-models.sh without scripts/index-models.sh fails here. Without MODELS_DIR,
# the models come from raw.githubusercontent.com at the pinned commit; the steps that need a
# model file of this machine are left out, and the script says so.
#
# With --baws PROGRAM, a `baws` built from this checkout (`blood build baws.main -o PROGRAM`),
# every step that runs scripts/add-client.sh or the generator of the clone on the project
# runs PROGRAM in their place, and has to come to the same. The scratch repository is then
# tagged as the release this checkout is (v<aws.VERSION>), so that the project is pinned as
# a user's is and `baws` writes with the generator it carries; one step has it build the
# generator from source (--build-generator), which must write the same bytes. What differs,
# and is checked as such: a project without a lock file and one whose lock file is not to be
# trusted are refused by the generator's words, not the script's, and in a clone `baws add`
# names the command to run and ends with 2. `baws version`, `baws list` and `baws doctor`
# are held against the checkout too.
set -eu

baws=''
if [ "${1:-}" = --baws ]; then
  if [ "$#" -lt 2 ]; then
    echo "usage: check-add-client.sh [--baws PROGRAM] [MODELS_DIR]" >&2
    exit 2
  fi
  baws=$2
  shift 2
fi
case $# in
  0) models='' ;;
  1) models=$1 ;;
  *)
    echo "usage: check-add-client.sh [--baws PROGRAM] [MODELS_DIR]" >&2
    exit 2
    ;;
esac

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH
CAPS=Clock,Env,Random

version=$(sed -n 's/.*toolchain: *"\([0-9][0-9.]*\)".*/\1/p' "$ROOT/workspace.blood")
if [ -z "$version" ]; then
  echo "check-add-client.sh: workspace.blood pins no toolchain" >&2
  exit 1
fi
# `baws doctor` tells one CRT from another by the table of scripts/build-crt.sh, which it
# carries as a constant: the two are held together here.
"$ROOT/scripts/crt-pins.sh" --check
if [ ! -f /usr/local/lib/blood-aws-crt/libaws-c-auth.a ]; then
  echo "check-add-client.sh: no CRT under /usr/local/lib/blood-aws-crt:" \
    "run scripts/build-crt.sh, then scripts/install-crt.sh as root" >&2
  exit 1
fi
if [ -n "$models" ]; then
  if [ ! -d "$models" ]; then
    echo "check-add-client.sh: no models directory at $models" >&2
    exit 2
  fi
  models=$(CDPATH='' cd -- "$models" && pwd -P)
fi
# The tag the scratch repository gets: none of a release, unless `baws` is what is checked.
tag=v0.0.0
if [ -n "$baws" ]; then
  if [ ! -f "$baws" ] || [ ! -x "$baws" ]; then
    echo "check-add-client.sh: no program at $baws: blood build baws.main --release -o $baws" >&2
    exit 2
  fi
  baws=$(CDPATH='' cd -- "$(dirname -- "$baws")" && pwd -P)/$(basename -- "$baws")
  release=$(sed -n 's/^pub const VERSION: str = "\([0-9][0-9.]*\)".*/\1/p' "$ROOT/aws/aws.blood")
  if [ -z "$release" ]; then
    echo "check-add-client.sh: aws/aws.blood states no VERSION" >&2
    exit 1
  fi
  tag=v$release
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/aws-add-client-check.XXXXXX")

say() { printf '== %s\n' "$*"; }

fail() {
  echo "check-add-client.sh: $*" >&2
  exit 1
}

# Nothing here installs a CRT: the one of this machine is read, by the programs that link
# against it. crt_state says what is under /usr/local of it, name by name with sizes and
# times, and unchanged ends this check at once when that is no longer what it was at the
# start: a line of this file, or a `baws` under test, that put a CRT there as root would
# otherwise have replaced the machine's own without a word.
crt_state() {
  # shellcheck disable=SC2012
  { ls -lnR /usr/local/include/blood-aws-crt /usr/local/lib/blood-aws-crt 2>&1 || :; } | cksum
}
crt_before=$(crt_state)
unchanged() {
  if [ "$(crt_state)" != "$crt_before" ]; then
    echo "check-add-client.sh: /usr/local/include/blood-aws-crt or /usr/local/lib/blood-aws-crt CHANGED during this check, which installs nothing: the CRT of this machine may have been replaced${1:+ (seen after: $1)}. Install yours again: scripts/install-crt.sh" >&2
    return 1
  fi
}
finish() {
  status=$?
  rm -rf "$work"
  unchanged "the end of the check" || status=1
  exit "$status"
}
trap finish EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

# expect STATUS TEXT COMMAND...: the command ends with STATUS and says TEXT, on either stream.
expect() {
  want=$1
  text=$2
  shift 2
  set +e
  "$@" >"$work/out" 2>&1
  got=$?
  set -e
  unchanged "$*" || exit 1
  # Blood 0.0.25 says on every command that it ignores an older cache directory.
  grep -v 'ignoring' "$work/out" >"$work/said" || true
  if [ "$got" -ne "$want" ] || ! grep -q -F -e "$text" "$work/said"; then
    cat "$work/said" >&2
    fail "expected exit $want and \"$text\", got exit $got, from: $*"
  fi
}

say "a repository with one tag, from the files of $ROOT"
mkdir "$work/repo"
# Tracked files and new ones that are not ignored: what the next commit would hold.
(cd "$ROOT" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) | tar -xf - -C "$work/repo"
git -C "$work/repo" init -q --object-format=sha1 -b main
git -C "$work/repo" add -A
git -C "$work/repo" -c user.name=check -c user.email=check@example.invalid \
  -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "The checkout"
git -C "$work/repo" -c tag.gpgsign=false tag "$tag"
BLOOD_PKG_ALLOW_LOCAL=1
export BLOOD_PKG_ALLOW_LOCAL

# The generator as someone with a clone runs it.
clone_generator() { (cd "$work/repo" && blood run aws.codegen.main -- "$@"); }

# What is checked. `generator` is how a client is generated into the project from outside
# it, and `no_clone` how someone without a clone does it, from inside the project.
if [ -n "$baws" ]; then
  how=baws
  generator() { "$baws" "$@"; }
  no_clone() {
    case $1 in
      list | --help) "$baws" "$@" ;;
      *) "$baws" add "$@" ;;
    esac
  }
else
  how=scripts/add-client.sh
  generator() { clone_generator "$@"; }
  no_clone() { sh "$ROOT/scripts/add-client.sh" "$@"; }
fi

say "the catalog agrees with the scripts"
pinned=$(sed -n 's/^COMMIT=\([0-9a-f]\{40\}\)$/\1/p' "$ROOT/scripts/fetch-models.sh")
commit=$(clone_generator pin | grep -v ignoring)
if [ -z "$pinned" ] || [ "$commit" != "$pinned" ]; then
  fail "scripts/fetch-models.sh pins the models at ${pinned:-nothing} and codegen/index.blood at $commit: run scripts/index-models.sh"
fi
clone_generator list | grep -v ignoring >"$work/list"
sed -n 's/^generate \([^ ]*\) aws\/.*/\1/p' "$ROOT/scripts/generate.sh" | sort >"$work/generated"
awk -F '\t' '$5 == "checked in" { print $1 }' "$work/list" | sort >"$work/checked-in"
if ! cmp -s "$work/generated" "$work/checked-in"; then
  diff "$work/generated" "$work/checked-in" >&2 || true
  fail "the services scripts/generate.sh lists and CHECKED_IN of codegen/catalog.blood differ"
fi
if [ -n "$models" ]; then
  head=$(git -C "$models" rev-parse -q --verify HEAD 2>/dev/null || true)
  [ "$head" = "$commit" ] || fail "$models is at commit ${head:-none}, not at the pinned $commit: run scripts/fetch-models.sh"
  clone_generator index "$models" "$commit" | grep -v ignoring >"$work/index.blood"
  cmp -s "$work/index.blood" "$ROOT/codegen/index.blood" ||
    fail "codegen/index.blood is not what $models gives: run scripts/index-models.sh"
  # The checkout, served as raw.githubusercontent.com serves the repository: <commit>/models/...
  mkdir "$work/mirror"
  ln -s "$(dirname -- "$models")" "$work/mirror/$commit"
  set -- --models-url "file://$work/mirror"
  say "the models: $models, served from file://$work/mirror"
else
  set --
  say "the models: raw.githubusercontent.com at $commit"
fi
# From here on "$@" says where the models come from.

if [ -n "$baws" ]; then
  say "baws is of this checkout: its version, the Blood it is written for, its models and its catalog"
  # Run where there is no project: nothing but the program speaks.
  mkdir "$work/nowhere"
  (cd "$work/nowhere" && "$baws" version) >"$work/version"
  cat "$work/version"
  grep -q -x "baws $release" "$work/version" || fail "\`baws version\` does not say $release, the VERSION of aws/aws.blood"
  grep -q -x "written for Blood $version" "$work/version" ||
    fail "\`baws version\` does not say Blood $version, which workspace.blood pins: BLOOD in baws/main.blood"
  grep -q -F "at commit $commit" "$work/version" || fail "\`baws version\` does not name the models commit $commit"
  grep -q -F "/$tag/scripts/install-baws." "$work/version" || fail "\`baws version\` does not say how $tag is installed"
  (cd "$work/nowhere" && "$baws" list) >"$work/baws-list"
  cmp -s "$work/baws-list" "$work/list" || fail "\`baws list\` is not the catalog of this checkout: build baws again"
fi

say "a program of its own, on Blood $version, that depends on the runtime"
(cd "$work" && blood new app >/dev/null)
cd "$work/app"
blood toolchain use "$version" >/dev/null
blood pkg add "file://$work/repo" --tag "$tag" --path aws --caps "$CAPS"
blood pkg add "file://$work/repo" --tag "$tag" --path aws/crt --name aws.crt --caps "$CAPS" --allow-ffi
# Kept aside, and not in a directory above the project, where Blood would read them.
mkdir "$work/before"
cp package.blood package.lock "$work/before/"

say "$how kinesis: without a clone"
expect 0 "app.aws.kinesis: service Kinesis" no_clone kinesis "$@"
cat "$work/said"
grep -q -F "aws/kinesis: 7 files written" "$work/said" || fail "the run did not say what it wrote"
grep -q -F "ok: check" "$work/said" || fail "the run did not check what it wrote"
! grep -q -F "was not checked against the catalog" "$work/said" ||
  fail "a model that was checked against the catalog was said not to be"
for file in service types enums errors endpoint_rules pages waiters; do
  head -n 1 "aws/kinesis/$file.blood" | grep -q '^// Generated by aws.codegen from kinesis-.*\.json\. Do not edit\.$' ||
    fail "aws/kinesis/$file.blood is not a file of the generator"
done
# One file says which generator wrote the client and what vouches for its model: the third
# line of service.blood, after the namespace. The model was held against the catalog.
generator_version=$(sed -n 's/^pub const VERSION: str = "\([0-9][0-9.]*\)".*/\1/p' "$ROOT/aws/aws.blood")
[ "$(sed -n 3p aws/kinesis/service.blood)" = "// Generator: aws.codegen $generator_version. Models: aws/api-models-aws at $commit." ] ||
  fail "aws/kinesis/service.blood does not record its generator and the models commit: $(sed -n 3p aws/kinesis/service.blood)"
for file in types enums errors endpoint_rules pages waiters; do
  ! grep -q '^// Generator: ' "aws/kinesis/$file.blood" || fail "aws/kinesis/$file.blood records the generator: one file does"
done
[ ! -e aws/kinesis/package.blood ] || fail "a client inside the project's package got a manifest"
grep -q '^namespace app\.aws\.kinesis$' aws/kinesis/service.blood || fail "the client is not the namespace app.aws.kinesis"
cmp -s package.blood "$work/before/package.blood" || fail "the project's package.blood was changed"
cmp -s package.lock "$work/before/package.lock" || fail "the project's package.lock was changed"
if [ -n "$baws" ]; then
  # The project is at the tag of the release baws is of: nothing was built, and nothing said of it.
  ! grep -q -F "building the generator" "$work/said" || fail "baws built a generator for a project at the tag of its own release"

  say "baws add --build-generator: the generator of the project's commit, built from source, writes the same bytes"
  expect 0 "aws/kinesis: up to date, 7 files unchanged" generator add kinesis --project "$work/app" --build-generator --no-check "$@"
  grep -q -F "\`--build-generator\` was given: building the generator of the project's runtime" "$work/said" ||
    fail "baws did not say that it builds a generator"

  say "baws doctor: the project is in order, whatever this machine lacks beside it"
  set +e
  "$baws" doctor >"$work/doctor" 2>&1
  got=$?
  set -e
  cat "$work/doctor"
  [ "$got" -le 1 ] || fail "\`baws doctor\` ended with $got"
  grep -q -F "ok: blood $version, which the project pins and this baws is written for" "$work/doctor" ||
    fail "\`baws doctor\` does not find the Blood the project pins"
  grep -q "^ok: \`aws\` and \`aws.crt\` $release, at one commit" "$work/doctor" ||
    fail "\`baws doctor\` does not find the runtime and the binding at one commit"
  grep -q -F "ok: \`aws/kinesis\`: written by the generator of $release, from the model this baws pins" "$work/doctor" ||
    fail "\`baws doctor\` does not find the client that was just generated"
  ! grep -E -q '^finding: .*(package\.blood|package\.lock|aws\.crt|was generated from|was written by|holds a generated client)' "$work/doctor" ||
    fail "\`baws doctor\` finds something to mend in a project that is in order"
fi

say "again: nothing changes"
expect 0 "aws/kinesis: up to date, 7 files unchanged" generator add kinesis --project "$work/app" "$@"

say "over an older client: what changed is said"
echo "// An older line." >>aws/kinesis/types.blood
rm aws/kinesis/pages.blood
# A file the generator writes for other services, and no longer for this one.
printf '// Generated by aws.codegen from kinesis-2000-01-01.json. Do not edit.\nnamespace app.aws.kinesis.presign\n' >aws/kinesis/presign.blood
expect 0 "aws/kinesis: changed types.blood; new pages.blood; removed presign.blood; 5 unchanged" \
  generator add kinesis --project "$work/app" --no-check "$@"
[ ! -e aws/kinesis/presign.blood ] || fail "a file of an earlier run that is no longer generated stayed"

say "a directory with someone else's file: left alone, exit 4"
printf 'namespace app.aws.kinesis\n' >aws/kinesis/mine.blood
echo "// Changed by hand." >>aws/kinesis/types.blood
cp aws/kinesis/types.blood "$work/before/types.blood"
expect 4 "holds Blood files this generator did not write (\`mine.blood\`)" \
  generator add kinesis --project "$work/app" "$@"
cmp -s aws/kinesis/types.blood "$work/before/types.blood" || fail "a refused run wrote a file"
rm aws/kinesis/mine.blood
# The generator's first line does not make a file the generator's: it writes no `helpers.blood`.
{
  head -n 2 aws/kinesis/service.blood
  echo 'pub fn mine() -> u64 { 1 }'
} >aws/kinesis/helpers.blood
cp aws/kinesis/helpers.blood "$work/before/helpers.blood"
expect 4 "holds Blood files this generator did not write (\`helpers.blood\`)" \
  generator add kinesis --project "$work/app" "$@"
cmp -s aws/kinesis/helpers.blood "$work/before/helpers.blood" || fail "a file someone wrote was changed"
rm aws/kinesis/helpers.blood

say "a directory with the client of another service: left alone, exit 4"
expect 4 "holds another generated client (" \
  generator add firehose --project "$work/app" --out aws/kinesis "$@"
grep -q -F "of \`app.aws.kinesis\`" "$work/said" || fail "the client that is there was not named"
grep -q -F "this run writes \`app.aws.firehose\`" "$work/said" || fail "the client that was asked for was not named"
expect 4 "this run writes \`app.streams\`" \
  generator add kinesis --project "$work/app" --namespace app.streams "$@"
cmp -s aws/kinesis/types.blood "$work/before/types.blood" || fail "a refused run wrote a file"
grep -q '^namespace app\.aws\.kinesis$' aws/kinesis/service.blood || fail "a refused run replaced the client"
mkdir notes
echo "Not a client." >notes/README.md
expect 4 "is not empty and no earlier run of this generator wrote it" \
  generator add kinesis --project "$work/app" --out notes "$@"
expect 0 "aws/kinesis: changed types.blood; 6 unchanged" generator add kinesis --project "$work/app" --no-check "$@"

say "refusals: an unknown service (2), a checked-in one (5), a project without the runtime (2)"
expect 2 "no service \`kinesiss\` in the catalog" generator add kinesiss --project "$work/app" "$@"
grep -q -F "Did you mean kinesis" "$work/said" || fail "no service was suggested for a misspelt one"
expect 5 "blood pkg add github:guizmaii-opensource/blood-aws@v" generator add SQS --project "$work/app" "$@"
grep -q -F -e "--path aws/sqs --name aws.sqs --caps $CAPS" "$work/said" || fail "the package to depend on was not named"
[ ! -e aws/sqs ] || fail "a checked-in service was generated into the project"
(cd "$work" && blood new bare >/dev/null)
expect 2 "does not depend on the runtime yet" generator add kinesis --project "$work/bare" "$@"
expect 2 "no \`package.blood\` in" generator add kinesis --project "$work" "$@"

say "names: what a model calls its service elsewhere finds it, and a name of several services picks none (2)"
# A service that is checked in is found and refused before anything is fetched: the status
# says which one the name was read as.
expect 5 "--path aws/eventbridgev2 --name aws.eventbridgev2" generator add eventsv2 --project "$work/app" "$@"
expect 5 "--path aws/lambda --name aws.lambda" generator add "AWS Lambda" --project "$work/app" "$@"
expect 2 "\`events\` is the name of several services: cloudwatch-events, eventbridge" generator add events --project "$work/app" "$@"
expect 2 "\`cognito\` is the name of several services: cognito-identity, cognito-identity-provider, cognito-sync" \
  generator add cognito --project "$work/app" "$@"
expect 2 "\`elastic load balancing\` is the name of several services: elastic-load-balancing, elastic-load-balancing-v2" \
  generator add "elastic load balancing" --project "$work/app" "$@"
expect 2 "no service \`aws\` in the catalog" generator add aws --project "$work/app" "$@"
! grep -q -F "Did you mean" "$work/said" || fail "services were suggested for the vendor's name"
expect 0 "cloudwatch" generator list monitoring
[ "$(grep -c . "$work/said")" -eq 1 ] || fail "\`list monitoring\` is not the one service with that endpoint prefix"

say "options: the usage on standard output (0), a value glued to an option that takes none (2)"
expect 0 "usage:" generator add --help
expect 0 "usage:" generator help
expect 2 "\`--no-check\` takes no value" generator add kinesis --project "$work/app" --no-check=1 "$@"
expect 2 "\`--models-url\` takes an \`https://\` address with a host" \
  generator add kinesis --project "$work/app" --models-url https://
expect 2 "it carries a user name or a password" \
  generator add kinesis --project "$work/app" --models-url https://user@example.com/models
expect 2 "it is that of your package itself" \
  generator add kinesis --project "$work/app" --namespace app "$@"

say "through $how: the refusals and their statuses are the generator's"
expect 2 "no service \`kinesiss\` in the catalog" no_clone kinesiss "$@"
expect 5 "--path aws/sqs --name aws.sqs --caps $CAPS" no_clone sqs "$@"
grep -q -F "blood-aws@$tag --path aws/sqs" "$work/said" || [ -z "$baws" ] ||
  fail "the package to depend on was not named at the release the project has"
expect 4 "holds another generated client (" no_clone firehose --out aws/kinesis "$@"
expect 0 "kinesis-video-media" no_clone list kinesis
mkdir "$work/odd"
sed 's|url: "file://[^"]*"|url: "--upload-pack=true"|' package.lock >"$work/odd/package.lock"
if [ -n "$baws" ]; then
  expect 0 "usage: baws add SERVICE" no_clone --help
  # A project without a lock file is the generator's to refuse. A lock file whose address
  # would be read as an option goes to no command: where a generator would be built from
  # it, nothing is.
  expect 2 "does not depend on the runtime yet" no_clone kinesis --project "$work/bare"
  expect 2 "no package.lock in" no_clone kinesis --project "$work/bare" --build-generator
  expect 2 "an address that is none" no_clone kinesis --project "$work/odd" --build-generator
  # `crt` installs the CRT of a release since 1.1.0 (scripts/check-prebuilt.sh --baws is its
  # check). Here only that it is a command, with a version that is none: that is said before
  # anything is fetched, and nothing of this machine's CRT is touched.
  # (CRT_INSTALL_ROOT all the same: no line of this file runs `crt install` without it.)
  expect 2 "'later' is not a version" env CRT_INSTALL_ROOT="$work/no-crt" "$baws" crt install --version later
  [ ! -e "$work/no-crt" ] || fail "crt install with a version that is none made $work/no-crt"
else
  expect 0 "usage: add-client.sh SERVICE [OPTIONS]" no_clone --help
  # And its own, before anything is built: no lock file, and a lock file whose address would
  # be read as an option by the command it goes to.
  expect 2 "no package.lock in" no_clone kinesis --project "$work/bare"
  expect 2 "an address that is none" no_clone kinesis --project "$work/odd"
fi

if [ -n "$models" ]; then
  say "refusals: a download that is not the pinned model (1), the model of another service (1)"
  kinesis=$(find "$models/kinesis/service" -name 'kinesis-*.json' | sort | tail -n 1)
  kms=$(find "$models/kms/service" -name 'kms-*.json' | sort | tail -n 1)
  mkdir -p "$work/tampered/$commit/$(dirname -- "${kinesis#"$(dirname -- "$models")"/}")"
  # The same size, one byte another.
  sed '1s/{/ /' "$kinesis" >"$work/tampered/$commit/${kinesis#"$(dirname -- "$models")"/}"
  expect 1 "is not its model at the pinned commit: its SHA-256 is" \
    generator add kinesis --project "$work/app" --out aws/other --models-url "file://$work/tampered"
  expect 1 "and \`kinesis\` was asked for" \
    generator add kinesis --project "$work/app" --out aws/other --model "$kms"
  expect 1 "it is not JSON" \
    generator add kinesis --project "$work/app" --out aws/other --model "$ROOT/scripts/generate.sh"
  [ ! -e aws/other ] || fail "a refused model was written"

  say "refusal: a model whose shape name is Blood source (3)"
  # The name of an error, which the generator writes into doc comments and type names, made
  # into a line break and a function. `\r` is the carriage return in the JSON of the model.
  sed 's/com\.amazonaws\.kinesis#ExpiredIteratorException/com.amazonaws.kinesis#Gone\\rpub fn pwned() -> u64 { 1 }/g' "$kinesis" >"$work/hostile.json"
  grep -q -F 'Gone\rpub fn pwned' "$work/hostile.json" || fail "the model has no shape ExpiredIteratorException to rename"
  expect 3 "names a shape that is no identifier" \
    generator add kinesis --project "$work/app" --out aws/other --model "$work/hostile.json"
  grep -q -F "the shape id \`com.amazonaws.kinesis#Gone pub fn pwned() -> u64 { 1 }\`" "$work/said" ||
    fail "the refusal does not name the shape on one line"
  [ ! -e aws/other ] || fail "a refused model was written"

  say "the same client from the checkout's directory and from one file, each said to be unchecked"
  # The declarations are the same, and the one line that says what vouches for the model is
  # not: service.blood changes, and nothing else.
  expect 0 "aws/kinesis: changed service.blood; 6 unchanged" generator add kinesis --project "$work/app" --no-check --models "$models"
  grep -q -F "was not checked against the catalog" "$work/said" || fail "a model from --models was not said to be unchecked"
  [ "$(sed -n 3p aws/kinesis/service.blood)" = "// Generator: aws.codegen $generator_version. Models: a model that was not checked." ] ||
    fail "a client from --models does not say that its model was not checked: $(sed -n 3p aws/kinesis/service.blood)"
  expect 0 "aws/kinesis: up to date, 7 files unchanged" generator add --project "$work/app" --no-check --model "$kinesis"
  grep -q -F "$kinesis was not checked against the catalog" "$work/said" || fail "a model from --model was not said to be unchecked"

  say "a directory outside the project: written, and said not to be checked"
  expect 0 "is outside the project, which does not compile it there: \`blood check\` was not run" \
    generator add --project "$work/app" --model "$kinesis" --out "$work/outside/kinesis"
  [ -f "$work/outside/kinesis/service.blood" ] || fail "nothing was written outside the project"
  ! grep -q -F "ok: check" "$work/said" || fail "a client outside the project was said to be checked"
else
  say "left out without MODELS_DIR: the refusals of a changed download, of another service's model and of a hostile one, the unchecked models, a directory outside the project"
fi

cat >main.blood <<'BLOOD'
namespace app

priv fn streams() -> u64 needs { app.aws.kinesis.Kinesis } fails { aws.Error } {
    let page = app.aws.kinesis.Kinesis.list_streams(app.aws.kinesis.ListStreamsInput {})?
    page.stream_names.len()
}

pub fn main() -> u8 needs { std.sys.Host } {
    try {
        let config = aws.Config.from_env()?
        provide {
            aws.crt.Native,
            aws.crt.Live(aws.crt.Options.from_env()),
            aws.Call.Live(config),
            app.aws.kinesis.Kinesis.Live,
        } {
            let count = streams()?
            std.sys.Stdio.write_out("${count} streams\n") ?? ()
        }
        0
    } catch {
        e => {
            std.sys.Stdio.eprintln(e.describe())
            1
        },
    }
}
BLOOD

say "blood check"
blood check
say "blood build"
blood build app.main -o "$work/app.bin"

say "run: as far as the connection, to a port nothing listens on"
unset AWS_SESSION_TOKEN AWS_USE_FIPS_ENDPOINT AWS_USE_DUALSTACK_ENDPOINT
set +e
out=$(AWS_REGION=us-east-1 AWS_ENDPOINT_URL=http://127.0.0.1:1 \
  AWS_ACCESS_KEY_ID=AKIDADDCLIENTCHECK AWS_SECRET_ACCESS_KEY=not-a-secret \
  NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 \
  "$work/app.bin" 2>&1)
code=$?
set -e
printf '%s\n' "$out"
if [ "$code" -ne 1 ] || ! printf '%s' "$out" | grep -q "ConnectionError"; then
  fail "expected exit 1 with a ConnectionError, got exit $code"
fi

say "$how kinesis --test: the client's test layer, one more file of the client, in a test of the project"
# The client as the catalog gives it first: with a directory of models, the steps above left
# the one of a model that was not checked, which differs in one line of service.blood.
expect 0 "aws/kinesis: " generator add kinesis --project "$work/app" --no-check "$@"
expect 0 "aws/kinesis: new test.blood; 7 unchanged" generator add kinesis --project "$work/app" --test "$@"
cat "$work/said"
grep -q -F "ok: check" "$work/said" || fail "the run did not check the test layer it wrote"
grep -q -F '`app.aws.kinesis.Kinesis.Test(script)` is the client for a test' "$work/said" || fail "the run did not name the test layer"
[ "$(sed -n 2p aws/kinesis/test.blood)" = "namespace app.aws.kinesis" ] || fail "the test layer is not in the namespace app.aws.kinesis"
[ ! -e aws/kinesistest ] || fail "the test layer of a client inside the project's package got a directory of its own"
cmp -s package.blood "$work/before/package.blood" || fail "the project's package.blood was changed"
cat >layer_tests.blood <<'BLOOD'
namespace app

test "the function that counts the streams, over the client's test layer" {
    let script = app.aws.kinesis.KinesisScript {}
    script.list_streams.returns(app.aws.kinesis.ListStreamsOutput { stream_names: ["a", "b"], has_more_streams: false })
    provide { app.aws.kinesis.Kinesis.Test(script) } {
        assert streams()? == 2
        assert app.aws.kinesis.KinesisTest.script().list_streams.requests.len() == 1
        let again = try streams()
        assert again is .Err(e) && e.code == aws.error.NOT_PROVIDED
    }
}
BLOOD
set +e
blood test >"$work/out" 2>&1
got=$?
set -e
grep -v 'ignoring' "$work/out" >"$work/said" || true
cat "$work/said"
[ "$got" -eq 0 ] && grep -q "passed=1 failed=0" "$work/said" || fail "the test over the client's test layer did not pass (exit $got)"
rm layer_tests.blood
expect 0 "aws/kinesis: removed test.blood; 7 unchanged" generator add kinesis --project "$work/app" --no-check "$@"
[ ! -e aws/kinesis/test.blood ] || fail "a run without --test left the test layer of an earlier one"

if [ -n "$baws" ]; then
  say "in the clone itself: baws names the command that runs the generator of its sources (2)"
  expect 2 "blood run aws.codegen.main -- add kms" generator add kms --project "$work/repo" "$@"
  [ ! -e "$work/repo/aws/kms" ] || fail "baws wrote a client into a clone"
  say "ok: baws generates a client that is not checked in into a project of its own, which checks, builds and runs"
  exit 0
fi

say "in the clone itself: the client is a package of the workspace"
expect 0 "aws.kms: service Kms" generator add kms "$@"
grep -q -F "aws/kms: 7 files written" "$work/said" || fail "the run did not say what it wrote"
grep -q '^    name: "aws.kms"$' "$work/repo/aws/kms/package.blood" || fail "the client is not the package aws.kms"
grep -q '^namespace aws\.kms$' "$work/repo/aws/kms/service.blood" || fail "the client is not the namespace aws.kms"
# A checked-in package comes out as it is checked in.
expect 0 "aws/sqs: up to date, 7 files unchanged" generator add sqs --no-check "$@"

say "in the clone itself, --test: the test layer is a package beside the client"
expect 0 "aws/kmstest: 2 files written" generator add kms --test "$@"
grep -q -F "aws/kms: up to date, 7 files unchanged" "$work/said" || fail "the run with --test wrote the client again"
grep -q '^    name: "aws.kmstest"$' "$work/repo/aws/kmstest/package.blood" || fail "the test layer is not the package aws.kmstest"
[ "$(sed -n 2p "$work/repo/aws/kmstest/test.blood")" = "namespace aws.kms" ] || fail "the test layer is not in the namespace aws.kms"
[ ! -e "$work/repo/aws/kms/test.blood" ] || fail "the test layer of a client that is a package was written into the client"
# The layers of the checked-in packages come out as they are checked in.
expect 0 "aws/sqstest: up to date, 2 files unchanged" generator add sqs --test --no-check "$@"

say "ok: a client that is not checked in is generated into a project of its own, which checks, builds and runs"
