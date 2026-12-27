#!/bin/sh
# Checks that a program outside this repository can depend on the two packages of the
# telemetry workspace, `aws.otel` and `aws.metrics`, the way the guide's page on telemetry
# says: `blood pkg add` of Blood's `otel` and `metrics` and of the two packages from Git,
# the grants, then check, build and run. It is scripts/check-consumer.sh for telemetry/.
#
#   scripts/build-crt.sh && sudo scripts/install-crt.sh   # once (or install-crt.sh --prebuilt)
#   scripts/check-consumer-telemetry.sh                             # this checkout
#   scripts/check-consumer-telemetry.sh github:OWNER/NAME COMMIT    # a commit, as a server has it
#   scripts/check-consumer-telemetry.sh github:OWNER/NAME TAG       # a release, the same way
#
# Without arguments, the repository is made in a scratch directory from the files git
# tracks in this checkout, each as it stands in the working tree, committed there and tagged
# and named by a file:// URL, with SHA-1 object ids, as in scripts/check-consumer.sh. So a
# change to a tracked file is in it whether it is committed or not, and a file git does not
# track is not: `git add` a new file to have it checked. A tracked file that is deleted and
# not yet removed from the index cannot be copied, and the script fails there. With a
# repository and a commit or a tag, the packages are fetched from there. Either way Blood's own packages
# are fetched from Blood's repository on GitHub, unless the package cache holds them.
#
# What it shows, beyond what scripts/check-consumer.sh shows for the runtime:
#
#   - the two packages are found in a directory that is no member of the workspace at the
#     root of the repository (`--path telemetry/otel`), and the runtime they depend on is
#     the one of the same commit;
#   - Blood's `otel` is not added before the project grants what its `http` needs, and is
#     added once the grants of the guide are in package.blood;
#   - a program that provides `aws.otel.Tracing` and `aws.metrics.Recorded` type-checks,
#     builds against an installed CRT, and runs: against a local port nothing listens on, it
#     makes one span of its call, counts the call as failed, and ends with a ConnectionError.
#
# It pins the Blood that this checkout's workspace.blood pins.
set -eu

case $# in
  0) source='' ;;
  2) source=$1 revision=$2 ;;
  *)
    echo "usage: check-consumer-telemetry.sh [REPOSITORY COMMIT|TAG]" >&2
    exit 2
    ;;
esac

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH
CAPS=Clock,Env,Random
# What Blood's `otel` asks for, and so what `aws.otel`, which hands it on, asks for.
OTEL_CAPS=Clock,Env,Fs,Net,Process,Random,Scheduler

version=$(sed -n 's/.*toolchain: *"\([0-9][0-9.]*\)".*/\1/p' "$ROOT/workspace.blood")
if [ -z "$version" ]; then
  echo "check-consumer-telemetry.sh: workspace.blood pins no toolchain" >&2
  exit 1
fi

if [ ! -f /usr/local/lib/blood-aws-crt/libaws-c-auth.a ]; then
  echo "check-consumer-telemetry.sh: no CRT under /usr/local/lib/blood-aws-crt:" \
    "run scripts/build-crt.sh and scripts/install-crt.sh, or scripts/install-crt.sh --prebuilt" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/aws-consumer-telemetry.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

say() { printf '== %s\n' "$*"; }

# From here on "$@" is how the revision is named to `blood pkg add`.
if [ -z "$source" ]; then
  say "a repository with one tag, from the tracked files of $ROOT as they stand"
  mkdir "$work/repo"
  # One step after the other, each of which ends the script when it fails: in a pipe, a
  # `git` or a `tar` that failed on the left would go unnoticed.
  git -C "$ROOT" ls-files -z >"$work/tracked"
  tar -C "$ROOT" --null -T "$work/tracked" -cf "$work/tracked.tar"
  tar -xf "$work/tracked.tar" -C "$work/repo"
  rm -f "$work/tracked.tar"
  # The scratch repository takes nothing from the caller's git: no signing, no hooks.
  git -C "$work/repo" init -q --object-format=sha1 -b main
  git -C "$work/repo" add -A
  git -C "$work/repo" -c user.name=check -c user.email=check@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "The checkout"
  git -C "$work/repo" -c tag.gpgsign=false tag v0.0.0
  source="file://$work/repo"
  set -- --tag v0.0.0

  # The packages of one repository depend on each other, and only a direct dependency may
  # be a local URL unless Blood is told otherwise. An https:// URL needs no such thing.
  BLOOD_PKG_ALLOW_LOCAL=1
  export BLOOD_PKG_ALLOW_LOCAL
else
  # Blood takes a commit by its full id only, so forty hexadecimal digits are a commit and
  # anything else is a tag.
  case $revision in
    *[!0-9a-f]*) full=no ;;
    *) if [ "${#revision}" -eq 40 ]; then full=yes; else full=no; fi ;;
  esac
  if [ "$full" = yes ]; then
    say "the repository $source at commit $revision"
    set -- --rev "$revision"
  else
    say "the repository $source at tag $revision"
    set -- --tag "$revision"
  fi
fi

say "a program of its own, on Blood $version"
(cd "$work" && blood new app >/dev/null)
cd "$work/app"
blood toolchain use "$version" >/dev/null

# Asked for before the project grants anything, Blood's `otel` is not added: Blood names the
# grants that `http`, which `otel` sends spans with, and what `http` depends on need.
if blood pkg add otel --caps "$OTEL_CAPS" >"$work/asked.out" 2>&1; then
  echo "check-consumer-telemetry.sh: otel was added without a grant for what it depends on" >&2
  exit 1
fi
if ! grep -q 'Grant { via: \["otel", "http"\], caps: \[.Clock, .Fs, .Net, .Process, .Random, .Scheduler\] }' "$work/asked.out"; then
  echo "check-consumer-telemetry.sh: blood pkg add otel did not ask for the grants the guide gives:" >&2
  cat "$work/asked.out" >&2
  exit 1
fi

say "the grants of the guide, in package.blood"
# The four lines of docs/guide/telemetry.md, before the closing brace of the manifest.
awk '
  /^}$/ && !done {
    print "    grants: ["
    print "        Grant { via: [\"otel\", \"http\"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }"
    print "        Grant { via: [\"otel\", \"http\", \"schedule\"], caps: [.Clock] }"
    print "        Grant { via: [\"otel\", \"http\", \"tls\"], caps: [.Fs] }"
    print "        Grant { via: [\"otel\", \"http\", \"tls.io\"], caps: [.Fs, .Net] }"
    print "    ]"
    done = 1
  }
  { print }
' package.blood >package.blood.new
mv package.blood.new package.blood

say "blood pkg add: Blood's otel and metrics"
blood pkg add otel --caps "$OTEL_CAPS"
blood pkg add metrics
say "blood pkg add: the runtime, the binding to the CRT, one generated client"
blood pkg add "$source" "$@" --path aws --caps "$CAPS"
blood pkg add "$source" "$@" --path aws/crt --name aws.crt --caps "$CAPS" --allow-ffi
blood pkg add "$source" "$@" --path aws/sqs --name aws.sqs --caps "$CAPS"
say "blood pkg add: aws.otel and aws.metrics, from telemetry/"
blood pkg add "$source" "$@" --path telemetry/otel --name aws.otel --caps "$OTEL_CAPS"
blood pkg add "$source" "$@" --path telemetry/metrics --name aws.metrics --caps "$CAPS"

cat >main.blood <<'BLOOD'
namespace app

priv fn say(line: str) needs { std.sys.Stdio } {
    std.sys.Stdio.write_out("${line}\n") ?? ()
}

priv fn failed(what: str) -> aws.Error {
    aws.Error { kind: .Config, code: "Consumer", message: what.clone() }
}

pub fn main() -> u8 needs { std.sys.Host } {
    try {
        let config = aws.Config.from_env()?
        let spans = otel.SharedBatchProcessor.new(otel.Resource.with_service_name("consumer"))
        defer otel.SharedBatchProcessor.release(move spans)
        let registry = metrics.Registry.new()
        defer registry.close()
        let made = try aws.metrics.Instruments.register(registry)
        let .Ok(instruments) = made else { fail failed("the registry has a metric of one of the names already") }
        defer instruments.close()
        let scope = otel.TracerConfig { scope: otel.Scope.new("consumer", "1.0.0", aws.otel.SCHEMA_URL) }
        let .Some(tracer) = (try otel.Tracer.new(scope)).ok() else { fail failed("no random bytes for the ids of the spans") }

        let listed = provide {
            aws.crt.Native,
            aws.crt.Live(aws.crt.Options.from_env()),
            aws.Call.Live(config),
            aws.Call.Observed.Attempts,
            aws.otel.Tracing(tracer, spans, aws.otel.Options {}),
            aws.metrics.Recorded(instruments),
            aws.Call.Observed(config),
            aws.sqs.Sqs.Live,
        } {
            try aws.sqs.Sqs.list_queues(aws.sqs.ListQueuesRequest {})
        }
        for span in spans.drain_all() {
            say("span ${span.name} by the conventions ${aws.otel.SEMCONV_VERSION}")
        }
        say(registry.export_prometheus())
        match listed {
            .Ok(page) => {
                say("${(page.queue_urls ?? []).len()} queues")
                0
            },
            .Err(e) => {
                std.sys.Stdio.eprintln(e.describe())
                1
            },
        }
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
blood build app.main -o "$work/program"

say "run: one observed call to a port nothing listens on"
# The request has to go to that port: the caller's proxy and the switches that pick another
# endpoint stay out of it.
unset AWS_SESSION_TOKEN AWS_USE_FIPS_ENDPOINT AWS_USE_DUALSTACK_ENDPOINT
set +e
out=$(AWS_REGION=us-east-1 AWS_ENDPOINT_URL=http://127.0.0.1:1 \
  AWS_ACCESS_KEY_ID=AKIDCONSUMERCHECK AWS_SECRET_ACCESS_KEY=not-a-secret \
  NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 \
  "$work/program" 2>&1)
code=$?
set -e
printf '%s\n' "$out"
if [ "$code" -ne 1 ] || ! printf '%s' "$out" | grep -q "ConnectionError"; then
  echo "check-consumer-telemetry.sh: expected exit 1 with a ConnectionError, got exit $code" >&2
  exit 1
fi
if ! printf '%s\n' "$out" | grep -q '^span SQS\.ListQueues by the conventions [0-9][0-9.]*$'; then
  echo "check-consumer-telemetry.sh: the call did not become a span of aws.otel.Tracing" >&2
  exit 1
fi
if ! printf '%s\n' "$out" | grep -q '^aws_call_errors_total{service="SQS",operation="ListQueues",error_type="ConnectionError"} 1$'; then
  echo "check-consumer-telemetry.sh: aws.metrics.Recorded did not count the call that failed" >&2
  exit 1
fi
say "ok: a program outside the repository adds aws.otel and aws.metrics, checks, builds and runs"
