#!/bin/sh
# Checks that the public surface the compatibility promise covers is the one written down
# in api/surface.txt, and that it names no type a program is not promised.
#
#   scripts/check-surface.sh              # compares; fails with the difference, each line of it
#                                         # classified by what it breaks
#   scripts/check-surface.sh --update     # writes api/surface.txt from the sources
#   scripts/check-surface.sh --print      # prints the surface, and changes nothing
#   scripts/check-surface.sh --self-test  # reads a small tree with every form of declaration,
#                                         # then changes it one way after another
#
# The surface is every `pub` declaration of the hand-written packages the promise covers
# (`aws`, `aws.crt`, `aws.s3transfer`, `aws.lambda_runtime`, and the three of the telemetry
# workspace, `aws.otel`, `aws.metrics` and `aws.otlp`: the files aws/*.blood,
# aws/crt/*.blood, aws/s3transfer/*.blood, aws/lambda_runtime/*.blood,
# telemetry/otel/*.blood, telemetry/metrics/*.blood and telemetry/otlp/*.blood that are not
# tests), one fact a line, sorted by code point. `aws.xray_sampler` (aws/xray_sampler) is
# experimental and outside the promise, and is not read. Left out of the surface is also
# what is "support":
#
#   - a declaration whose doc comment starts with `Support.`;
#   - a field of a structure, a variant of an enum, or a function of a trait or service,
#     whose own doc comment starts with `Support.`: that member alone is out of the promise
#     (a trait whose functions are all Support is promised as a bound only);
#   - a function `Type.name` of a type whose doc comment starts with `Support.`;
#   - everything in a namespace whose `namespace` line has a doc comment that starts with
#     `Support.` in front of it (aws.cbor, aws.checksum, aws.eventstream, aws.jmespath,
#     aws.query, aws.rules, aws.sigv4, aws.xml);
#   - everything in `aws.internal`.
#
# Support is documented and usable. A minor version may change or remove it, with one
# exception: what generated code calls (`aws.internal` and the derive attributes) only grows
# within a major version, because clients written by an earlier generator stay in users'
# projects. That rule is at the top of api/generator-compat.txt, and
# scripts/check-generator-compat.sh checks it. The generated packages are not in the file:
# scripts/check-models-update.sh compares them.
#
# A line is the declaration as a caller meets it:
#
#   const NAME: type = value              the value too: a program compares with it. In
#                                         aws.error also `stable` or `diagnostic`. Not the
#                                         value of aws.VERSION, which moves with every release,
#                                         nor of aws.otel.SEMCONV_VERSION and SCHEMA_URL,
#                                         which move with the OpenTelemetry conventions
#   fn / layer                            the whole signature: type parameters and their
#                                         bounds, parameters and their defaults, the result,
#                                         and the `needs` and `fails` clauses whole, on however
#                                         many lines the source writes them
#   [linear] struct, [shareable] [extern] the modifiers, the type parameters and the bounds
#   service, enum, trait
#   derive TYPE: Trait                    one line for each trait of an `@derive(...)`
#   impl Trait for TYPE                   which promised traits a type implements, and which
#                                         traits (std's included) a promised type implements
#   field TYPE.name: type = default       for each public field; the default as written
#   private TYPE: ...                     the structure has private fields without a default:
#                                         no program can write a literal of it. One line
#                                         whatever their number, and no name
#   variant TYPE.Name(...)                with what the variant holds
#   op TYPE.name(...) ... { .. }          for each function of a service or trait: the
#                                         signature, and `{ .. }` when it has a default body
#                                         (so a layer may leave it out)
#   support TYPE: N ...                   how many Support fields without a default (a literal
#                                         has to give them) or Support operations without a
#                                         body (a layer has to write them) the type has
#   bundle NAME = { ... }                 the layers it groups
#
# One-line declarations (`pub struct P { pub a: u64, pub b: str }`) give the same lines as
# the long form.
#
# It fails in two cases.
#
# 1. The sources differ from api/surface.txt. Each difference is put in one of three classes
#    (the rules are those of docs/project/compatibility.md, tried in Blood with a library and
#    a program of another package):
#      breaking, a major version: a line that went or changed (a signature, a `needs` or a
#        `fails` in either direction, a modifier, a derived trait or an implementation that
#        went, the value of a constant); a field added without a default; an operation added
#        without a body; a first private field without a default;
#      breaks only a program outside the rules, a minor version: an added variant (the rule
#        is a `match` that ends with `_`); a default that changed (allowed when it follows
#        the AWS SDKs); a diagnostic error code that was renamed or went;
#      additive, a minor version: everything else that is only added.
#    If the difference is meant, run it with --update and commit api/surface.txt with the
#    change, so that the review sees both.
#
# 2. A promised signature (the type of a field, a parameter, a result, a bound, a `needs`, a
#    `fails`, what a variant holds) names a type that is neither promised nor from std: a
#    Support or private type, or one declared nowhere. A program that uses the declaration
#    would depend on something a minor version may change. Promise the type, or mark the
#    member `Support.`. There is no list of exceptions: every finding fails. A type of a
#    checked-in generated package (`aws.s3.ChecksumAlgorithm` in aws.s3transfer) is no
#    finding: the promise for generated code covers it. Nor is a type of Blood's `otel`,
#    `metrics` or `http` package (`otel.Tracer` in aws.otel, `http.Client` in aws.otlp): like
#    std's, it is Blood's to keep.
#
# The exit status: 0, 1 when it fails, 2 when a source cannot be read by this script.
#
# The check is written in Blood: `surface` of the repository's tools (tools/surface.blood,
# with the reader of declarations, tools/decls.blood, which scripts/check-models-update.sh
# uses too), and this script runs it in the root of the repository. It was Python up to
# 1.4.0; what is printed, what is written and the statuses are what they were. --self-test
# is the tool's own tests (tools/surface_tests.blood, tools/decls_tests.blood), which
# `blood test` runs with every other test. It needs Blood and nothing else: it reads the
# sources and does not build them, and its output does not depend on the locale.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
PATH="$HOME/.blood/bin:$PATH"
export PATH
command -v blood >/dev/null 2>&1 || { echo "scripts/check-surface.sh needs Blood: no \`blood\` on the PATH or in $HOME/.blood/bin" >&2; exit 2; }

cd "$ROOT"
if [ "${1:-}" = --self-test ]; then
  [ "$#" -eq 1 ] || { echo "usage: scripts/check-surface.sh [--update | --print | --self-test]" >&2; exit 2; }
  exec blood test tools/surface_tests.blood tools/decls_tests.blood
fi
exec blood run aws.tools.main -- surface "$@"
