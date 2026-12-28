#!/bin/sh
# Says what an update of AWS's Smithy models does to programs written against the generated
# clients, and so which kind of release may carry it.
#
#   scripts/generate.sh --all --no-check OLD_MODELS OLD_OUT     # with the models as they were
#   scripts/generate.sh --all --no-check NEW_MODELS NEW_OUT     # with the models as they are
#   scripts/check-models-update.sh OLD_OUT NEW_OUT
#   scripts/check-models-update.sh --adds OLD_OUT NEW_OUT       # names what was added, too
#   scripts/check-models-update.sh --self-test
#
# OLD_OUT and NEW_OUT are directories with generated packages under aws/: what
# `scripts/generate.sh --all` writes, or two checkouts of this repository (the packages with a
# service.blood are compared, and the packages of their test layers, which have a test.blood,
# so `aws.crt` and `aws.s3transfer` are left out). Both have to be
# written by the same generator: a generator that names things differently is a change of the
# generator, not of the models, and every renamed declaration would be reported here.
#
# It compares the public declarations as scripts/check-surface.sh writes them (the reader is
# the same, tools/decls.blood): types with their modifiers (`linear`, `shareable`) and
# their `@derive` lists, the implementations of traits, members with their type and their
# default, variants with what they hold, constants with their type and their value (the value
# of an enum's constant is what goes on the wire), the operations of the service and the
# functions with their whole signature, `needs` and `fails` included. The exit status is the
# answer:
#
#   0  nothing changed, or the update only adds: a patch release may carry it.
#        Adding is: a package; a type; a constant; a function; an operation of a service that
#        has a default body (a layer that does not write it still builds); a member with a
#        default, which an optional member always has (a literal that leaves it out still
#        builds); a variant of a union or of `error.Modeled` (the rule is to match with a `_`
#        arm); a derived trait or an implementation of a trait; a default or a default body
#        where there was none.
#   1  the update changes or removes something a program may name: it needs a minor release,
#      and its notes list every line this prints under "Changes or removes".
#        That is everything else: a package, type, member, variant, constant, operation,
#        function, derived trait or implementation that went; a member whose type changed
#        (required to optional included), that lost its default or whose default changed; a
#        member that came without a default, which is what a new required member of an input
#        is; a variant that holds another type; a constant whose type or value changed; a type
#        that became `linear` or a service that is no longer `shareable`; an operation that
#        came without a default body; an operation or function whose signature changed, its
#        `needs` and its `fails` in either direction included.
#   2  it could not compare: a directory is missing or holds no generated package, or a
#      source is not what the reader knows.
#
# The comparison is written in Blood: `models-update` of the repository's tools
# (tools/models.blood), which this script runs in the root of the repository. It was Python
# up to 1.4.0; what is printed and the statuses are what they were. --self-test, below, is
# still this script's: it runs the tool on trees it writes.
#
# It reads the sources and builds nothing. It needs Blood. CI runs --self-test, and, for
# each release listed in api/generator-compat.txt, compares the checked-in clients of that
# release with those of the commit under test (the job "Clients written by an earlier
# generator still build"). When the pinned models move (codegen/index.blood) it is run on
# every client by `scripts/watch-models.sh --verdict`, which CI runs on the branch that
# moves the pin, and which fails on a line this prints under "Changes or removes" until
# api/models-accepted.txt has it.
set -eu

usage() {
    echo "usage: scripts/check-models-update.sh [--adds] OLD_OUT NEW_OUT | --self-test" >&2
    exit 2
}

PATH="$HOME/.blood/bin:$PATH"
export PATH
command -v blood >/dev/null 2>&1 || { echo "scripts/check-models-update.sh needs Blood: no \`blood\` on the PATH or in $HOME/.blood/bin" >&2; exit 2; }

self=$0
if [ "${1:-}" = --self-test ]; then
    [ "$#" -eq 1 ] || usage
    dir=$(mktemp -d)
    trap 'rm -rf "$dir"' EXIT
    # Three trees of one tiny package: as it was, with additions only, and with changes.
    for tree in old adds changes; do mkdir -p "$dir/$tree/aws/demo"; done
    mkdir -p "$dir/adds/aws/extra" "$dir/changes/aws/demo"
    cat >"$dir/old/aws/demo/types.blood" <<'BLOOD'
namespace aws.demo

@derive(Eq, Default)
pub struct PutInput {
    pub name: str
    pub tag: Option<str> = .None
    pub limit: i32 = 10
}

pub struct PutOutput {
    pub id: Option<str> = .None
}

pub enum Shape {
    Circle(u32)
    Square(u32)
    Unknown(aws.UnknownMember)
}

pub struct Mode {
    pub value: str
}

pub const Mode.FAST: Mode = Mode { value: "FAST" }

pub fn Shape.area(s: Shape) -> u32 {
    0
}

pub fn wait(input: PutInput) needs { Demo } fails { aws.Error } {
}
BLOOD
    cat >"$dir/old/aws/demo/service.blood" <<'BLOOD'
namespace aws.demo

pub shareable service Demo {
    fn put(input: PutInput) -> PutOutput fails { aws.Error } { fail aws.internal.not_provided("aws.demo.Demo.put") }
    fn drop(input: PutInput) fails { aws.Error } { fail aws.internal.not_provided("aws.demo.Demo.drop") }
}
BLOOD
    cat >"$dir/adds/aws/demo/types.blood" <<'BLOOD'
namespace aws.demo

@derive(Eq, Default)
pub struct PutInput {
    pub name: str
    pub tag: Option<str> = .None
    pub limit: i32 = 10
    pub colour: Option<str> = .None
}

pub struct PutOutput {
    pub id: Option<str> = .None
}

pub struct Extra {
    pub n: u32
}

pub enum Shape {
    Circle(u32)
    Square(u32)
    Triangle(u32)
    Unknown(aws.UnknownMember)
}

pub struct Mode {
    pub value: str
}

pub const Mode.FAST: Mode = Mode { value: "FAST" }
pub const Mode.SLOW: Mode = Mode { value: "SLOW" }

pub fn Shape.area(s: Shape) -> u32 {
    0
}

pub fn Shape.sides(s: Shape) -> u32 {
    0
}

pub fn wait(input: PutInput) needs { Demo } fails { aws.Error } {
}

impl std.Json for Mode {
}
BLOOD
    cat >"$dir/adds/aws/demo/service.blood" <<'BLOOD'
namespace aws.demo

pub shareable service Demo {
    fn put(input: PutInput) -> PutOutput fails { aws.Error } { fail aws.internal.not_provided("aws.demo.Demo.put") }
    fn drop(input: PutInput) fails { aws.Error } { fail aws.internal.not_provided("aws.demo.Demo.drop") }
    fn list(input: PutInput) -> PutOutput fails { aws.Error } { fail aws.internal.not_provided("aws.demo.Demo.list") }
}
BLOOD
    cat >"$dir/adds/aws/extra/service.blood" <<'BLOOD'
namespace aws.extra

pub service Extra {
    fn ping() fails { aws.Error } { fail aws.internal.not_provided("aws.extra.Extra.ping") }
}
BLOOD
    cat >"$dir/changes/aws/demo/types.blood" <<'BLOOD'
namespace aws.demo

@derive(Eq, Default)
pub struct PutInput {
    pub name: Option<str> = .None
    pub limit: i32 = 10
    pub size: u64
}

pub struct PutResult {
    pub id: Option<str> = .None
}

pub enum Shape {
    Circle(u32)
    Unknown(aws.UnknownMember)
}

pub struct Mode {
    pub value: str
}

pub fn Shape.area(s: Shape, scale: u32) -> u32 {
    0
}

pub fn wait(input: PutInput) needs { Demo } fails { aws.Error } {
}
BLOOD
    cat >"$dir/changes/aws/demo/service.blood" <<'BLOOD'
namespace aws.demo

pub shareable service Demo {
    fn put(input: PutInput) -> PutResult fails { aws.Error } { fail aws.internal.not_provided("aws.demo.Demo.put") }
}
BLOOD
    failed=0
    compared=0
    expect() {
        # expect STATUS OLD NEW TEXT...: the status, and every TEXT is a line of the output.
        want=$1 old=$2 new=$3
        shift 3
        status=0
        compared=$((compared + 1))
        "$self" --adds "$dir/$old" "$dir/$new" >"$dir/out" 2>&1 || status=$?
        if [ "$status" -ne "$want" ]; then
            echo "self-test: $old -> $new ended with $status, not $want" >&2
            sed 's/^/    /' "$dir/out" >&2
            failed=1
        fi
        for text in "$@"; do
            if ! grep -qxF -- "$text" "$dir/out"; then
                echo "self-test: $old -> $new does not say: $text" >&2
                sed 's/^/    /' "$dir/out" >&2
                failed=1
            fi
        done
    }
    change() {
        # change STATUS FILE SED TEXT: the old tree with one thing changed in FILE, which has
        # to be said by the line TEXT, alone.
        want=$1 file=$2 script=$3 text=$4
        rm -rf "$dir/one"
        cp -R "$dir/old" "$dir/one"
        sed "$script" "$dir/old/aws/demo/$file" >"$dir/one/aws/demo/$file"
        if cmp -s "$dir/old/aws/demo/$file" "$dir/one/aws/demo/$file"; then
            echo "self-test: '$script' changes nothing in $file" >&2
            failed=1
        fi
        if [ "$want" -eq 1 ]; then
            expect 1 old one "$text" 'The update changes or removes 1 declaration: it needs a minor release, and its notes list them.'
        else
            expect 0 old one "$text" 'ok: the update only adds (1 addition): a patch release may carry it'
        fi
    }
    expect 0 old old 'ok: nothing changed in 1 package'
    expect 0 old adds \
        '  new package: aws.extra' \
        '  new type: aws.demo.Extra' \
        '  new member with a default: aws.demo.PutInput.colour' \
        '  new variant: aws.demo.Shape.Triangle' \
        '  new constant: aws.demo.Mode.SLOW' \
        '  new operation: aws.demo.Demo.list' \
        '  new function: aws.demo.Shape.sides' \
        '  new implementation: std.Json for aws.demo.Mode' \
        'ok: the update only adds (8 additions): a patch release may carry it'
    expect 1 old changes \
        '  type removed: aws.demo.PutOutput' \
        '  member removed: aws.demo.PutInput.tag' \
        '  required member became optional: aws.demo.PutInput.name: str' \
        '  new member without a default: aws.demo.PutInput.size: u64' \
        '  variant removed: aws.demo.Shape.Square' \
        '  constant removed: aws.demo.Mode.FAST' \
        '  operation removed: aws.demo.Demo.drop' \
        '  operation changed: aws.demo.Demo.put: (input: PutInput) -> PutOutput fails { aws.Error } { .. }  =>  (input: PutInput) -> PutResult fails { aws.Error } { .. }' \
        '  function changed: aws.demo.Shape.area: (s: Shape) -> u32  =>  (s: Shape, scale: u32) -> u32' \
        'The update changes or removes 9 declarations: it needs a minor release, and its notes list them.'
    expect 1 adds old '  package removed: aws.extra'
    # The package of a client's test layer, beside the client: it has a test.blood. The
    # script of an operation the models gain is a member with a default.
    cp -R "$dir/old" "$dir/layer"
    mkdir "$dir/layer/aws/demotest"
    cat >"$dir/layer/aws/demotest/test.blood" <<'BLOOD'
namespace aws.demo

pub struct DemoScript {
    pub put: aws.Script<PutInput, PutOutput> = aws.Script { queued: [], always: [], requests: [] }
}

pub shareable service DemoTest {
    fn script() -> DemoScript { DemoScript {} }
}

pub layer Demo.Test(script: DemoScript): Demo, DemoTest {
    fn script() -> DemoScript {
        script.clone()
    }
}
BLOOD
    cp -R "$dir/layer" "$dir/layer2"
    sed 's/^    pub put: \(.*\)$/    pub put: \1\
    pub list: aws.Script<PutInput, PutOutput> = aws.Script { queued: [], always: [], requests: [] }/' \
        "$dir/layer/aws/demotest/test.blood" >"$dir/layer2/aws/demotest/test.blood"
    expect 0 old layer '  new package: aws.demotest' 'ok: the update only adds (1 addition): a patch release may carry it'
    expect 0 layer layer 'ok: nothing changed in 2 packages'
    expect 0 layer layer2 '  new member with a default: aws.demo.DemoScript.list' 'ok: the update only adds (1 addition): a patch release may carry it'
    expect 1 layer2 layer '  member removed: aws.demo.DemoScript.list'
    expect 1 layer old '  package removed: aws.demotest'
    expect 2 old missing
    # One change at a time. What a variant holds.
    change 1 types.blood 's/Circle(u32)/Circle(str)/' \
        '  variant changed: aws.demo.Shape.Circle: (u32)  =>  (str)'
    # Modifiers and derived traits.
    change 1 types.blood 's/^pub struct PutOutput/pub linear struct PutOutput/' \
        '  type changed: struct aws.demo.PutOutput  =>  linear struct aws.demo.PutOutput'
    change 1 types.blood 's/@derive(Eq, Default)/@derive(Default)/' \
        '  derived trait removed: aws.demo.PutInput: Eq'
    change 1 types.blood 's/@derive(Eq, Default)/@derive(Eq)/' \
        '  derived trait removed: aws.demo.PutInput: Default'
    change 0 types.blood 's/@derive(Eq, Default)/@derive(Eq, Default, Copy)/' \
        '  new derived trait: aws.demo.PutInput: Copy'
    change 1 service.blood 's/pub shareable service/pub service/' \
        '  type changed: shareable service aws.demo.Demo  =>  service aws.demo.Demo'
    # Values and types of constants, defaults of members.
    change 1 types.blood 's/value: "FAST"/value: "Fast"/' \
        '  constant changed: aws.demo.Mode.FAST: Mode = Mode { value: "FAST" }  =>  Mode = Mode { value: "Fast" }'
    change 1 types.blood 's/FAST: Mode = Mode {/FAST: Kind = Mode {/' \
        '  constant changed: aws.demo.Mode.FAST: Mode = Mode { value: "FAST" }  =>  Kind = Mode { value: "FAST" }'
    change 1 types.blood 's/pub limit: i32 = 10/pub limit: i32 = 20/' \
        '  default of a member changed: aws.demo.PutInput.limit: 10  =>  20'
    change 1 types.blood 's/pub limit: i32 = 10/pub limit: i32/' \
        '  member lost its default: aws.demo.PutInput.limit'
    change 0 types.blood 's/    pub name: str$/    pub name: str = ""/' \
        '  member gained a default: aws.demo.PutInput.name'
    change 1 types.blood 's/pub limit: i32 = 10/pub limit: i64 = 10/' \
        '  member changed type: aws.demo.PutInput.limit: i32  =>  i64'
    change 1 types.blood 's/pub id: Option<str> = .None/pub id: str/' \
        '  optional member became required: aws.demo.PutOutput.id: str'
    # What functions and operations need, and how they fail.
    change 1 types.blood 's/needs { Demo } fails/needs { Demo, std.sys.Clock } fails/' \
        '  function changed: aws.demo.wait: (input: PutInput) needs { Demo } fails { aws.Error }  =>  (input: PutInput) needs { Demo, std.sys.Clock } fails { aws.Error }'
    change 1 types.blood 's/^pub fn Shape.area(s: Shape) -> u32 {/pub fn Shape.area(s: Shape) -> u32 needs { Demo } {/' \
        '  function changed: aws.demo.Shape.area: (s: Shape) -> u32  =>  (s: Shape) -> u32 needs { Demo }'
    change 1 service.blood 's/fn drop(input: PutInput) fails/fn drop(input: PutInput) needs { std.sys.Clock } fails/' \
        '  operation changed: aws.demo.Demo.drop: (input: PutInput) fails { aws.Error } { .. }  =>  (input: PutInput) needs { std.sys.Clock } fails { aws.Error } { .. }'
    change 1 service.blood 's/fn drop(input: PutInput) fails { aws.Error }/fn drop(input: PutInput) fails { aws.Error, std.os.Errno }/' \
        '  operation changed: aws.demo.Demo.drop: (input: PutInput) fails { aws.Error } { .. }  =>  (input: PutInput) fails { aws.Error, std.os.Errno } { .. }'
    # An operation without a default body breaks every layer of the service.
    change 1 service.blood 's/^    fn drop\(.*\)$/    fn drop\1\
    fn stop(input: PutInput) fails { aws.Error }/' \
        '  new operation without a default body: aws.demo.Demo.stop(input: PutInput) fails { aws.Error }'
    change 1 service.blood 's/^    fn drop(input: PutInput) fails { aws.Error } {.*$/    fn drop(input: PutInput) fails { aws.Error }/' \
        '  operation changed: aws.demo.Demo.drop: (input: PutInput) fails { aws.Error } { .. }  =>  (input: PutInput) fails { aws.Error }'
    # A member that is private and has no default: no literal of the structure builds.
    change 1 types.blood 's/^    pub id: Option<str> = .None$/&\
    priv spare: u64/' \
        '  structure gained a private member without a default: aws.demo.PutOutput'
    [ "$failed" -eq 0 ] || exit 1
    echo "ok: check-models-update.sh tells additions from changes ($compared comparisons)"
    exit 0
fi
# The tool is started in the root of the repository, and told where this was started: the
# two directories are named from here.
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
AWS_TOOLS_START=$(pwd -P)
export AWS_TOOLS_START
cd "$here/.."
exec blood run aws.tools.main -- models-update "$@"
