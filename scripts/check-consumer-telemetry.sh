#!/bin/sh
# Checks that a program outside this repository comes to depend on the packages of the
# telemetry workspace, `aws.otel`, `aws.metrics` and `aws.otlp`, and on `aws.xray_sampler`,
# the way the guide's page on telemetry says: with one command, `baws add otel metrics`, which writes the grants Blood asks for and
# runs the `blood pkg add` commands in order (baws/telemetry.blood). It is
# scripts/check-consumer.sh for telemetry/.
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
# The `baws` it runs is always the one of this checkout, built here from the working tree
# (`blood build baws.main`), whichever repository the packages come from: it is told that
# repository with `--repository` and `--tag` or `--rev`.
#
# What it shows, beyond what scripts/check-consumer.sh shows for the runtime:
#
#   - `baws add otel metrics --dry-run` says the three grants of the guide and changes
#     nothing: the two Blood asks for before it adds `http` to a project that has `tls`,
#     and the one of `otel.http`;
#   - `baws add otel metrics`, alone, takes a project that `blood new` just made, with no
#     dependency and no grant, to one that has the grants, those three and no other, Blood's
#     `tls`, `http`, `otel`, `otel.http` and `metrics`, the runtime, and the two packages, found in a directory that is no member of the workspace
#     at the root of the repository (`telemetry/otel`), with the runtime of the same commit;
#   - a program that provides `aws.otel.Tracing` and `aws.metrics.Recorded` then
#     type-checks, builds and runs, with nothing else added and no CRT linked;
#   - run a second time, the command changes no file;
#   - `baws add otlp xray_sampler` then adds `aws.otlp`, from a third directory of that
#     kind, and `aws.xray_sampler` with the client of X-Ray, to the project that has the
#     runtime, with no further grant; and a program that makes an exporter of metrics from
#     the environment, beside `http.ClientFetch` and a layer of `tls.Tls`, and provides
#     the sampler type-checks, builds and runs: with no
#     network, the sampler decides by the default and records the first request; the
#     program calls `export`, which sends nothing for a registry without a series;
#   - with the binding to the CRT and one generated client added the usual way, a program
#     that calls a service builds against an installed CRT and runs: against a local port
#     nothing listens on, it makes one span of its call, counts the call as failed, and ends
#     with a ConnectionError;
#   - `baws add otlp`, alone, takes a second new project to one that has the grants, Blood's
#     `tls`, `http`, `otel`, `otel.http` and `metrics`, and `aws.otlp`, and no runtime, on which `aws.otlp` does not
#     depend; a program that counts and calls `export` checks, builds and runs there: its
#     one request goes to a local port nothing listens on, and it says that it failed.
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

say "baws, built from this checkout"
(cd "$ROOT" && blood build baws.main -o "$work/baws")

# The three lines of docs/guide/telemetry.md, which is what Blood asks for and baws writes.
cat >"$work/grants" <<'GRANTS'
        Grant { via: ["http", "schedule"], source: .Blood, caps: [.Clock] }
        Grant { via: ["http", "tls.io"], source: .Blood, caps: [.Fs, .Net] }
        Grant { via: ["otel.http", "log"], source: .Blood, caps: [.Clock, .Env, .Fs, .Stdio] }
GRANTS

say "baws add otel metrics --dry-run: what it would write and run, and nothing changes"
cp package.blood "$work/package.blood.new"
"$work/baws" add otel metrics --repository "$source" "$@" --dry-run | tee "$work/dry.out"
if ! cmp -s package.blood "$work/package.blood.new" || [ -e package.lock ]; then
  echo "check-consumer-telemetry.sh: baws add --dry-run changed the project" >&2
  exit 1
fi
# Each grant of the guide is asked for: the two of `http` follow the first line, the one
# of `otel.http` a line that names it, and nothing more: `would run` comes straight after.
# Blood, asked before any step ran, also names the grant on the way from `http` to `tls`,
# which the step that adds `tls` makes needless: baws leaves that one out.
if [ "$(sed -n '2,3p;5p' "$work/dry.out" | sed 's/^ *//')" != "$(sed 's/^ *//' "$work/grants")" ] ||
  ! sed -n 1p "$work/dry.out" | grep -q "before it adds .http.:\$" ||
  ! sed -n 4p "$work/dry.out" | grep -q "before it adds .otel\\.http.:\$" ||
  ! sed -n 6p "$work/dry.out" | grep -q '^would run, in'; then
  echo "check-consumer-telemetry.sh: Blood did not ask for the three grants of the guide, as baws add --dry-run tells it" >&2
  exit 1
fi

say "baws add otel metrics: from a new project to one that depends on aws.otel and aws.metrics"
"$work/baws" add otel metrics --repository "$source" "$@"
if [ "$(grep -cF -f "$work/grants" package.blood)" -ne 3 ] || [ "$(grep -c 'Grant {' package.blood)" -ne 3 ]; then
  echo "check-consumer-telemetry.sh: package.blood does not hold the three grants of the guide and no other:" >&2
  cat package.blood >&2
  exit 1
fi
for name in tls http otel otel.http metrics aws aws.otel aws.metrics; do
  if ! grep -q "Dep { name: \"$name\"," package.blood; then
    echo "check-consumer-telemetry.sh: baws add did not make the project depend on $name" >&2
    exit 1
  fi
done

# The project has what the one command gave it, and nothing else: no CRT, no client.
cat >main.blood <<'BLOOD'
namespace app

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
        provide {
            aws.Call.Offline,
            aws.Call.Observed.Attempts,
            aws.otel.Tracing(tracer, spans, aws.otel.Options {}),
            aws.metrics.Recorded(instruments),
            aws.Call.Observed(config),
        } {
            std.sys.Stdio.write_out("the layers of aws.otel ${aws.otel.SEMCONV_VERSION} and of aws.metrics are provided\n") ?? ()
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
say "after that one command: a program that provides aws.otel.Tracing checks, builds and runs"
blood check
blood build app.main -o "$work/first"
first=$(AWS_REGION=us-east-1 "$work/first")
printf '%s\n' "$first"
if ! printf '%s\n' "$first" | grep -q '^the layers of aws\.otel [0-9][0-9.]* and of aws\.metrics are provided$'; then
  echo "check-consumer-telemetry.sh: the program that provides the layers did not run" >&2
  exit 1
fi

say "baws add otel metrics, a second time: no file changes"
cp package.blood "$work/package.blood.new"
cp package.lock "$work/package.lock.new"
"$work/baws" add otel metrics --no-check
if ! cmp -s package.blood "$work/package.blood.new" || ! cmp -s package.lock "$work/package.lock.new"; then
  echo "check-consumer-telemetry.sh: a second baws add changed package.blood or package.lock" >&2
  exit 1
fi

say "baws add otlp xray_sampler: the metrics over OTLP and the sampler of AWS X-Ray, with no further grant"
"$work/baws" add otlp xray_sampler
if [ "$(grep -c 'Grant {' package.blood)" -ne 3 ]; then
  echo "check-consumer-telemetry.sh: baws add otlp xray_sampler changed the grants of the project:" >&2
  cat package.blood >&2
  exit 1
fi
for name in aws.otlp aws.xray aws.xray_sampler; do
  if ! grep -q "Dep { name: \"$name\"," package.blood; then
    echo "check-consumer-telemetry.sh: baws add did not make the project depend on $name" >&2
    exit 1
  fi
done
cat >main.blood <<'BLOOD'
namespace app

pub fn main() -> u8 needs { std.sys.Host } {
    let registry = metrics.Registry.new()
    defer registry.close()
    let .Ok(config) = (try aws.otlp.config_from_env()) else { return 1 }
    // It fails by a wall clock before 1970, which OTLP has no time for.
    let .Ok(exporter) = (try aws.otlp.Exporter.new(config, otel.Resource.with_service_name("consumer"), otel.Scope.new("consumer", "1.0.0"))) else { return 1 }
    // A registry without a series: `export` sends nothing, and says so.
    // `export` has two failures, those of `otel` and those of `otel.http`: a `catch` takes both.
    let sent: Option<aws.otlp.Exported> = provide { tls.Disabled, http.DnsLookup, http.ClientFetch(http.ClientFetchConfig { allow_http: true }) } {
        try { .Some(exporter.export(registry)?) } catch {
            _ => .None,
        }
    }
    let .Some(exported) = sent else { return 1 }
    // No client of X-Ray answers offline: the sampler has no rules, and decides by the default.
    provide { aws.Call.Offline, aws.xray.XRay.Live, aws.xray_sampler.Sampler.Live(aws.xray_sampler.Options {}) } {
        let refreshed = aws.xray_sampler.Sampler.refresh()
        // A decision fails without random bytes of the system, or by a clock before 1970.
        let .Ok(said) = (try aws.xray_sampler.Sampler.decide(aws.xray_sampler.Request { service_name: "consumer" })) else { return 1 }
        std.sys.Stdio.write_out("metrics go to ${exporter.config.url(.Metrics)}, ${exported.metrics} now; ${refreshed.rules} rules, the first request recorded: ${said.sampled}\n") ?? ()
    }
    0
}
BLOOD
blood check
blood build app.main -o "$work/second"
second=$(OTEL_EXPORTER_OTLP_ENDPOINT=http://collector.invalid:4318 AWS_REGION=us-east-1 "$work/second")
printf '%s\n' "$second"
if [ "$second" != "metrics go to http://collector.invalid:4318/v1/metrics, 0 now; 0 rules, the first request recorded: true" ]; then
  echo "check-consumer-telemetry.sh: the program with aws.otlp and aws.xray_sampler did not say what it should" >&2
  exit 1
fi

say "blood pkg add: the binding to the CRT and one generated client, for a program that calls"
blood pkg add "$source" "$@" --path aws/crt --name aws.crt --caps "$CAPS" --allow-ffi
blood pkg add "$source" "$@" --path aws/sqs --name aws.sqs --caps "$CAPS"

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
say "baws add otlp, alone, in a second new project: Blood's tls, http, otel, otel.http and metrics, aws.otlp, and no runtime"
(cd "$work" && blood new gauges >/dev/null)
cd "$work/gauges"
blood toolchain use "$version" >/dev/null
"$work/baws" add otlp --repository "$source" "$@"
if [ "$(grep -cF -f "$work/grants" package.blood)" -ne 3 ] || [ "$(grep -c 'Grant {' package.blood)" -ne 3 ]; then
  echo "check-consumer-telemetry.sh: baws add otlp did not write the three grants of the guide and no other:" >&2
  cat package.blood >&2
  exit 1
fi
for name in tls http otel otel.http metrics aws.otlp; do
  if ! grep -q "Dep { name: \"$name\"," package.blood; then
    echo "check-consumer-telemetry.sh: baws add otlp did not make the project depend on $name" >&2
    exit 1
  fi
done
# `aws.otlp` does not depend on the runtime, and a project that asked for it alone gets none.
if grep -q 'Dep { name: "aws",' package.blood || grep -q '"aws"' package.lock; then
  echo "check-consumer-telemetry.sh: baws add otlp added the runtime, which aws.otlp does not depend on:" >&2
  cat package.blood >&2
  exit 1
fi
cat >main.blood <<'BLOOD'
namespace gauges

priv fn counts(registry: metrics.Registry) fails { metrics.Error } {
    let served = registry.counter_vec("gauges_served_total", "What was served.", ["kind"])?
    defer served.close()
    served.add(["page"], 3)?
}

pub fn main() -> u8 needs { std.sys.Host } {
    let registry = metrics.Registry.new()
    defer registry.close()
    if (try counts(registry)) is .Err(_) { return 1 }
    let .Ok(config) = (try aws.otlp.config_from_env()) else { return 1 }
    // One try: nothing listens where the metrics are sent.
    config.max_retries = 0
    // It fails by a wall clock before 1970, which OTLP has no time for.
    let .Ok(exporter) = (try aws.otlp.Exporter.new(config, otel.Resource.with_service_name("gauges"), otel.Scope.new("gauges", "1.0.0"))) else { return 1 }
    let to = exporter.config.url(.Metrics)
    // What the collector did not take is a failure of `otel.http`, and `export` has those of
    // `otel` too: a `catch` takes both, and names the one that says whether to try again.
    let said: Option<str> = provide { tls.Unaudited, http.DnsLookup, http.ClientFetch(http.ClientFetchConfig { allow_http: true, allow_private_ips: true }) } {
        try { .Some("${exporter.export(registry)?.metrics} metrics were taken at ${to}") } catch {
            otel.http.Error.Transport { retryable, .. } => .Some("1 metric did not reach ${to}; to be tried again: ${retryable}"),
            _ => .None,
        }
    }
    let .Some(line) = said else { return 1 }
    std.sys.Stdio.write_out("${line}\n") ?? ()
    0
}
BLOOD
blood check
blood build gauges.main -o "$work/third"
third=$(OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:1 NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 "$work/third")
printf '%s\n' "$third"
if [ "$third" != "1 metric did not reach http://127.0.0.1:1/v1/metrics; to be tried again: true" ]; then
  echo "check-consumer-telemetry.sh: the program with aws.otlp alone did not export as it should" >&2
  exit 1
fi

say "ok: a program outside the repository gets aws.otel, aws.metrics, aws.otlp and aws.xray_sampler with baws add, checks, builds and runs"
