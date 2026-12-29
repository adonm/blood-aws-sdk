#!/bin/sh
# Sets the version of the next release in a checkout, and says whether a checkout is ready
# to be released as a version. Until 1.7.0 the first was done by hand, with `git grep` on the
# old version (docs/project/contributing.md, "Releasing", step 1), and the second by reading.
# It commits nothing, pushes nothing and asks nobody: the change it makes is for a person
# to read, finish and commit.
#
#   scripts/prepare-release.sh X.Y.Z
#       Makes, in this checkout, the part of the change to version X.Y.Z that follows from
#       the number alone (below), then says what is left for a person, and ends as --check
#       does. The tracked files have to be unchanged when it starts. X.Y.Z has to be later
#       than `aws.VERSION` of the checkout.
#   scripts/prepare-release.sh --check X.Y.Z
#       Changes nothing. Says whether this checkout is what a release X.Y.Z is tagged on:
#       every line it prints that starts "not ready:" is something missing. The workflow
#       "Release" (.github/workflows/release.yml) runs this before it publishes anything.
#   scripts/prepare-release.sh --self-test
#       Runs the above on a small repository written for it. Asks nobody.
#
# What follows from the number, with OLD the version the checkout has and NEW the one it is
# given. Every tracked file of text is read, line by line, but for the files that are
# history (api/generator-compat.txt, docs/guide/upgrading.md, docs/data/crt-history.json,
# the notes under releases/) and docs/package-lock.json:
#
#   - a tag, `vOLD`, becomes `vNEW`: the commands that install a release, the examples of
#     the scripts and of the workflows. Not on a line of a page that also names the tag of
#     another release (a list of releases: "v1.4.0 and v1.5.0" stays, and is for a person);
#   - a bare OLD becomes NEW where it is the version of the checkout and no history:
#       in a file of Blood  between quotes (`version: "OLD"` of every package.blood, the
#                           generated ones too, and what the tests expect), and after
#                           `blood-aws/`, `scope blood-aws ` (what the tests of aws.otlp
#                           read back), `aws.codegen ` and `baws `;
#       in a page (*.md)    after `baws `, `aws.codegen ` and `blood-aws `, between quotes,
#                           and in the sentences of PHRASES below, which say what the
#                           current version is;
#       anywhere else       (scripts, workflows) everywhere but after "new in", "from",
#                           "since", "up to", "until", "before" and "after";
#     so "New in OLD" and "the events of OLD" stay as they are;
#   - on a line where one of these was done, `vMAJOR.MINOR` of OLD becomes that of NEW: the
#     versions the tests of the installers refuse (`v1.5`);
#   - a line that says "another release" and names `vNEW` names the minor version after NEW
#     instead: scripts/check-brew-formula.sh needs the sums of a release that is not this one.
#
# Then api/generator-compat.txt, the releases whose generated code the runtime keeps
# compiling, gains `vOLD` as its last line when OLD is a minor (X.Y.0) of the major of NEW
# and is not there: the change that sets NEW is the change that follows the release of OLD.
# (Should OLD never have been tagged, the line goes again: CI's job "Clients written by an
# earlier generator still build" fails on a tag that is not there.) --check holds the same
# from the other side: every minor that docs/data/crt-history.json lists before X.Y.Z, of
# its major, has to be in that list. At a new major the list starts again, by hand.
#
# `node docs/scripts/crt-history.mjs --write` lists NEW in docs/data/crt-history.json
# and writes the table of the README, when `node` is there; and releases/NEW.md is started
# as a draft when there is none: the notes of OLD with the tag changed, under a first line
# that says it is a draft, which --check refuses until that line is gone.
#
# The generated packages are changed as text, in the two lines that carry the version.
# That is what scripts/generate.sh writes for NEW: CI's job "Generate every client" writes
# them anew and fails when they differ. Run `scripts/generate.sh MODELS_DIR` to see it here.
#
# What does not follow from the number, and is said at the end of a run: the section of
# docs/guide/upgrading.md, the roadmap, the line of docs/guide/your-project.md that says
# which Blood each release is written for, the sentences that count (tests, declarations),
# and the notes. Tried on the change that made 1.6.0 (commit 4d219c8, from its parent): of
# the 91 files of that change, the script writes 81 as they were committed. The ten others
# are pages a person wrote for the release: there it wrote 61 lines, 60 of them as they
# were committed, and one wrongly, a tag that was history ("the tag `v1.5.0` has it"). So
# what it writes is read, with `git diff`, before it is committed.
#
# What --check holds: `aws.VERSION` is X.Y.Z; every tracked package.blood carries it; every
# generated client names its generator; the README installs `vX.Y.Z`; docs/guide/upgrading.md
# has a section for it; docs/data/crt-history.json lists it; releases/X.Y.Z.md is there, is
# no draft, and is short enough for GitHub (125,000 characters). It does not build and does
# not test: CI does.
#
# Status: 0 the checkout is ready to be released as X.Y.Z; 1 it is not (after a run that set
# the version: something is left for a person); 2 usage, or it could not do its work.
set -eu

me=prepare-release.sh
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

# The sentences of the pages that say which version the checkout is: `<` stands for what
# comes before the version, `>` for what comes after it.
PHRASES='<holds for
<For
<tags of
<names:
<both name
> is written for
> is the version'
DRAFT='<!-- DRAFT'

usage() {
    echo "usage: scripts/prepare-release.sh [--check] X.Y.Z | --self-test" >&2
    exit 2
}

is_version() {
    printf '%s\n' "$1" | grep -Eq '^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$'
}

# current > aws.VERSION of the checkout.
current() {
    sed -n 's/^pub const VERSION: str = "\([0-9][0-9.]*\)".*/\1/p' "$root/aws/aws.blood" | head -n 1
}

# released > the versions docs/data/crt-history.json lists, one a line.
# listed VERSION: whether api/generator-compat.txt has the tag of VERSION on a line of its own.
COMPAT=api/generator-compat.txt
listed() {
    sed -e 's/#.*//' -e 's/[[:space:]]//g' "$root/$COMPAT" | grep -q -x -F -e "v$1"
}

released() {
    [ -f "$root/docs/data/crt-history.json" ] || return 0
    grep -o '"version": *"[0-9][0-9.]*"' "$root/docs/data/crt-history.json" | sed 's/.*"\([0-9.]*\)"$/\1/'
}

# rewrite OLD NEW CLASS OTHERS < a file > the file with the version set. CLASS is blood, page
# or other, or tags for the tags alone; OTHERS is a regular expression that finds the tag of another release.
rewrite() {
    awk -v old="$1" -v new="$2" -v class="$3" -v others="$4" -v next_of="${5:-}" -v phrases="$PHRASES" '
        function ends(text, tail) {
            return length(text) >= length(tail) && substr(text, length(text) - length(tail) + 1) == tail
        }
        function starts(text, head) { return substr(text, 1, length(head)) == head }
        # Whether the bare version that has `before` in front of it and `after` behind it
        # is the version of the checkout.
        function ours(before, after,    low, pre, i) {
            if (class == "tags") return 0
            pre = substr(before, length(before))
            if (class == "other") {
                low = tolower(before)
                return !(ends(low, "new in ") || ends(low, "from ") || ends(low, "since ") || ends(low, "up to ") ||
                    ends(low, "until ") || ends(low, "before ") || ends(low, "after "))
            }
            if (pre == "\"" && (starts(after, "\"") || starts(after, "\\") || starts(after, "-"))) return 1
            if (ends(before, "aws.codegen ") || ends(before, "baws ")) return 1
            if (class == "blood") return ends(before, "blood-aws/") || ends(before, "scope blood-aws ")
            if (ends(before, "blood-aws ")) return 1
            for (i = 1; i <= count; i++) {
                if (side[i] == "<" && ends(before, words[i] " ")) return 1
                if (side[i] == ">" && starts(after, words[i])) return 1
            }
            return 0
        }
        # set(line, from, to, tag): every `from` in line that is a version of its own becomes
        # `to`. With tag, only after a `v` that starts a word; without, only where ours() says.
        function set(line, from, to, tag,    out, i, before, after, pre, pre2, take) {
            out = ""
            while ((i = index(line, from)) > 0) {
                before = out substr(line, 1, i - 1)
                after = substr(line, i + length(from))
                pre = substr(before, length(before))
                pre2 = substr(before, length(before) - 1, 1)
                take = 0
                if (after !~ /^[0-9]/ && !(tag == 2 && after ~ /^\./)) {
                    if (pre == "v" || pre == "V") {
                        take = tag && pre2 !~ /[A-Za-z0-9]/ && !list
                    } else if (!tag && pre !~ /[0-9.]/) {
                        take = ours(before, after)
                    }
                }
                out = before (take ? to : from)
                if (take) did = 1
                line = after
            }
            return out line
        }
        BEGIN {
            count = split(phrases, lines, "\n")
            for (i = 1; i <= count; i++) { side[i] = substr(lines[i], 1, 1); words[i] = substr(lines[i], 2) }
            split(old, o, "."); split(new, n, ".")
            short_old = o[1] "." o[2]; short_new = n[1] "." n[2]
        }
        {
            did = 0
            list = (class == "page" && others != "" && $0 ~ others)
            line = $0
            # The line of a test that needs a release which is not this one: it names the next.
            if (next_of != "" && line ~ /another release/) { line = set(line, new, next_of, 1); did = 0 }
            line = set(line, old, new, 1)
            line = set(line, old, new, 0)
            if (did && short_old != short_new) line = set(line, short_old, short_new, 2)
            print line
        }
    '
}

# class FILE > blood, page, other, or nothing for a file that is left as it is.
class() {
    case $1 in
        api/generator-compat.txt | docs/guide/upgrading.md | docs/data/crt-history.json | docs/package-lock.json | releases/*) ;;
        # This file: a script is not written over while it runs, and its test has versions of its own.
        scripts/prepare-release.sh) ;;
        *.blood) echo blood ;;
        *.md) echo page ;;
        *) echo other ;;
    esac
}

bump() {
    new=$1
    old=$(current)
    is_version "$old" || cannot "aws/aws.blood has no VERSION this can read"
    [ "$old" != "$new" ] || cannot "the checkout is $new already: --check $new says whether it is ready"
    [ "$(printf '%s\n%s\n' "$old" "$new" | sort -t . -k 1,1n -k 2,2n -k 3,3n | tail -n 1)" = "$new" ] ||
        cannot "the checkout is $old, and $new is not later"
    git -C "$root" rev-parse --is-inside-work-tree > /dev/null 2>&1 || cannot "$root is no Git checkout"
    [ -z "$(git -C "$root" status --porcelain --untracked-files=no)" ] ||
        cannot "tracked files of the checkout are changed: commit or stash them first, so that the change this makes can be read alone"
    work=$(mktemp -d "${TMPDIR:-/tmp}/prepare-release.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM

    # The tag of any other release, as a word of its own.
    others=$(released | grep -v -x -F -e "$old" -e "$new" | sed 's/\./[.]/g' | tr '\n' '|' | sed 's/|$//')
    if [ -n "$others" ]; then others="(^|[^A-Za-z0-9.])v($others)([^0-9.]|[.][^0-9]|[.]?\$)"; fi

    # The minor version after the new one.
    after_new=$(echo "$new" | awk -F . '{ print $1 "." $2 + 1 ".0" }')

    changed=0
    git -C "$root" grep -I -l -F -e "$old" -- . > "$work/files" || cannot "no tracked file names $old"
    while read -r file; do
        kind=$(class "$file")
        [ -n "$kind" ] || continue
        if [ ! -f "$root/$file" ] || [ -L "$root/$file" ]; then continue; fi
        rewrite "$old" "$new" "$kind" "$others" "$after_new" < "$root/$file" > "$work/out"
        # awk ends its last line: a file that does not is left without.
        if [ -n "$(tail -c 1 "$root/$file")" ]; then
            printf '%s' "$(cat "$work/out")" > "$work/out.cut" && mv "$work/out.cut" "$work/out"
        fi
        if ! cmp -s "$work/out" "$root/$file"; then
            cat "$work/out" > "$root/$file"
            changed=$((changed + 1))
        fi
    done < "$work/files"
    echo "$old -> $new: $changed files changed"

    # The generators the runtime keeps serving: the release this one follows joins them.
    compat=$root/$COMPAT
    compat_left=''
    if [ -f "$compat" ] && [ ! -L "$compat" ]; then
        if [ "${old%%.*}" != "${new%%.*}" ]; then
            compat_left="$COMPAT: a new major starts the list again: the tags of ${old%%.*}.x go, by hand"
        elif [ "${old##*.}" = 0 ] && ! listed "$old"; then
            if [ -n "$(tail -c 1 "$compat")" ]; then echo >> "$compat"; fi
            echo "v$old" >> "$compat"
            echo "$COMPAT lists v$old"
        fi
    fi

    if command -v node > /dev/null 2>&1 && [ -f "$root/docs/scripts/crt-history.mjs" ]; then
        (cd "$root" && node docs/scripts/crt-history.mjs --write) > "$work/history" 2>&1 ||
            cannot "node docs/scripts/crt-history.mjs --write failed: $(tail -n 3 "$work/history")"
        echo "docs/data/crt-history.json and the table of the README list $new"
    else
        echo "not done, for want of node or of the script: node docs/scripts/crt-history.mjs --write"
    fi

    if [ ! -f "$root/releases/$new.md" ]; then
        mkdir -p "$root/releases"
        {
            echo "$DRAFT of the notes of $new. Below are the notes of $old with the tag changed: write those of $new in their place, in the same form, and delete this line. scripts/prepare-release.sh --check refuses the file while the line is here. -->"
            if [ -f "$root/releases/$old.md" ]; then
                rewrite "$old" "$new" tags '' < "$root/releases/$old.md"
            fi
        } > "$root/releases/$new.md"
        echo "releases/$new.md is started, as a draft"
    fi

    echo
    echo "Left for a person, before this is committed (docs/project/contributing.md, \"Releasing\"):"
    echo "  - docs/guide/upgrading.md: the section \"From $old to $new\", and its lines at the top of the page"
    echo "  - docs/project/roadmap.md, and the pages that count what a release has (tests, declarations)"
    echo "  - docs/guide/your-project.md: which Blood $new is written for"
    echo "  - releases/$new.md: the notes"
    [ -z "$compat_left" ] || echo "  - $compat_left"
    git -C "$root" grep -n -I -F -e "v$old" -- . ':!api/generator-compat.txt' ':!docs/guide/upgrading.md' ':!releases' ':!scripts/prepare-release.sh' > "$work/left" || true
    if [ -s "$work/left" ]; then
        echo "  - $(wc -l < "$work/left" | tr -d ' ') lines still name v$old, beside another release or as history. Each is right or is to be changed:"
        cut -c1-160 "$work/left" | sed 's/^/      /'
    fi
    echo
    echo "Then: git diff, the checks (blood check, blood test, the build of the site), and a commit \"Version $new\"."
    echo
    check "$new"
}

check() {
    want=$1
    missing=0
    not_ready() {
        echo "not ready: $*"
        missing=$((missing + 1))
    }
    have=$(current)
    [ "$have" = "$want" ] || not_ready "aws.VERSION (aws/aws.blood) is '$have', not $want"
    git -C "$root" rev-parse --is-inside-work-tree > /dev/null 2>&1 || cannot "$root is no Git checkout"
    packages=0
    for file in $(git -C "$root" ls-files -- '*package.blood'); do
        packages=$((packages + 1))
        grep -q -x -F "    version: \"$want\"" "$root/$file" || not_ready "$file does not carry version: \"$want\""
    done
    [ "$packages" -gt 0 ] || not_ready "the checkout has no package.blood"
    clients=0
    for file in $(git -C "$root" grep -l -e '^// Generator: aws\.codegen ' -- 'aws/*/service.blood' || true); do
        clients=$((clients + 1))
        grep -q -F "// Generator: aws.codegen $want." "$root/$file" || not_ready "$file was not written by the generator of $want"
    done
    if [ -f "$root/README.md" ]; then
        grep -q -F -e "--version v$want" "$root/README.md" || not_ready "README.md has no command that installs v$want"
    fi
    if [ -f "$root/docs/guide/upgrading.md" ]; then
        anchor="{#to-$(echo "$want" | tr . -)}"
        grep -q -F -e "$anchor" "$root/docs/guide/upgrading.md" || not_ready "docs/guide/upgrading.md has no section $anchor"
    fi
    if [ -f "$root/docs/data/crt-history.json" ]; then
        released | grep -q -x -F "$want" || not_ready "docs/data/crt-history.json does not list $want: node docs/scripts/crt-history.mjs --write"
    fi
    if [ -f "$root/$COMPAT" ] && [ -f "$root/docs/data/crt-history.json" ]; then
        for earlier in $(released); do
            case $earlier in "${want%%.*}".*.0) ;; *) continue ;; esac
            [ "$earlier" != "$want" ] || continue
            [ "$(printf '%s\n%s\n' "$earlier" "$want" | sort -t . -k 1,1n -k 2,2n -k 3,3n | tail -n 1)" = "$want" ] || continue
            listed "$earlier" || not_ready "$COMPAT does not list v$earlier, a minor before $want whose generated code the runtime keeps compiling"
        done
    fi
    notes=$root/releases/$want.md
    if [ ! -s "$notes" ]; then
        not_ready "releases/$want.md, the notes of the release, is not there or is empty"
    elif grep -q -F -e "$DRAFT" "$notes"; then
        not_ready "releases/$want.md is still a draft: its line that starts '$DRAFT' is there"
    elif [ "$(wc -m < "$notes")" -gt 125000 ]; then
        not_ready "releases/$want.md has more than the 125,000 characters GitHub takes for a release"
    elif ! grep -q -F -e "v$want" "$notes"; then
        not_ready "releases/$want.md never names v$want"
    fi
    if [ "$missing" -ne 0 ]; then
        echo "$me: this checkout is not ready to be released as $want ($missing things missing)" >&2
        return 1
    fi
    echo "ready: aws.VERSION, $packages packages and $clients generated clients are $want, and releases/$want.md is there"
}

# ---- --self-test: the script on a repository written here.
# shellcheck disable=SC2016  # the backquotes are those of the pages
self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/prepare-release-test.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM
    fail() { echo "$me --self-test: $*" >&2; exit 1; }
    tree=$dir/tree
    mkdir -p "$tree/scripts" "$tree/aws/sqs" "$tree/docs/guide" "$tree/docs/data" "$tree/api" "$tree/releases" "$tree/.github/workflows"
    cp "$root/scripts/prepare-release.sh" "$root/scripts/watch-lib.sh" "$tree/scripts/"
    printf '/// The version. New in 1.5.0: nothing.\npub const VERSION: str = "1.5.0"\n' > "$tree/aws/aws.blood"
    printf 'Package {\n    name: "aws"\n    version: "1.5.0"\n}\n' > "$tree/aws/package.blood"
    printf 'Package {\n    name: "aws.sqs"\n    version: "1.5.0"\n}\n' > "$tree/aws/sqs/package.blood"
    printf '// Generated.\n// Generator: aws.codegen 1.5.0. Models: m.\n/// As the events of 1.5.0 are.\n' > "$tree/aws/sqs/service.blood"
    cat > "$tree/aws/tests.blood" << 'EOF'
assert agent == "blood-aws/1.5.0 app/tests"
assert line == "scope blood-aws 1.5.0"
assert said == "write it as the tag is, v1.5.0 or v1.5.0-rc.1\n"
assert locked == .Some("1.5.0")
/// What 1.5.0 added, and what 11.5.0 and 1.5.01 are not.
EOF
    cat > "$tree/README.md" << 'EOF'
- **New in 1.5.0: signing.**
scripts/install-crt.sh --prebuilt --version v1.5.0
The nine tags of 1.5.0 are those of every release. `baws 1.5.0` says so.
The generators of `v1.4.0` and `v1.5.0` are listed.
EOF
    cat > "$tree/docs/guide/upgrading.md" << 'EOF'
## From 1.4.0 to 1.5.0 {#to-1-5-0}
Write `v1.5.0`.
EOF
    cat > "$tree/scripts/install.sh" << 'EOF'
#!/bin/sh
# as v1.5.0, which says `baws 1.5.0`. New in 1.5.0: this. (new in 1.5.0)
for bad in latest 1.5.0 v1.5 v1 v1.5.0.0 V1.5.0 "v1.5.0-"; do :; done
EOF
    printf 'no newline at its end: v1.5.0' > "$tree/scripts/cut.txt"
    printf '{ "releases": [ { "version": "1.5.0" }, { "version": "1.4.0" } ] }\n' > "$tree/docs/data/crt-history.json"
    printf 'v1.4.0\n' > "$tree/api/generator-compat.txt"
    printf 'The notes of 1.5.0.\n\nscripts/install-baws.sh --version v1.5.0\n' > "$tree/releases/1.5.0.md"
    printf 'on: push\n# gh workflow run release-crt.yml --ref v1.5.0\n' > "$tree/.github/workflows/release-crt.yml"
    git -C "$tree" init -q
    git -C "$tree" add -A
    git -C "$tree" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m "1.5.0"
    script=$tree/scripts/prepare-release.sh
    # The tree has no docs/scripts/crt-history.mjs: its history file is written by the test.
    run() {
        status=0
        sh "$script" "$@" > "$dir/said" 2> "$dir/err" || status=$?
    }
    has() { grep -q -x -F -e "$2" "$tree/$1" || fail "$1 has no line '$2': $(cat "$tree/$1")"; }

    for bad in 1.6 v1.6.0 1.6.0-rc.1 01.6.0 '1.6.0 x' ''; do
        run "$bad"
        [ "$status" -eq 2 ] || fail "'$bad' for a version: status $status, not 2"
        run --check "$bad"
        [ "$status" -eq 2 ] || fail "--check '$bad': status $status, not 2"
    done
    run 1.4.9
    if [ "$status" -ne 2 ] || ! grep -q 'is not later' "$dir/err"; then fail "an earlier version was taken: $(cat "$dir/err")"; fi
    run 1.5.0
    [ "$status" -eq 2 ] || fail "the version the checkout has: status $status, not 2"
    echo "ok: what is no later version is refused"

    run --check 1.5.0
    [ "$status" -eq 0 ] || fail "--check of the version the tree has: status $status: $(cat "$dir/said" "$dir/err")"
    echo "ok: --check passes a checkout that is its version"

    echo x >> "$tree/README.md"
    run 1.6.0
    if [ "$status" -ne 2 ] || ! grep -q 'tracked files of the checkout are changed' "$dir/err"; then fail "a changed checkout was taken"; fi
    git -C "$tree" checkout -q -- README.md
    echo "ok: a checkout with changes is refused"

    run 1.6.0
    [ "$status" -eq 1 ] || fail "the change to 1.6.0: status $status, not 1 (the notes are a draft): $(cat "$dir/said" "$dir/err")"
    has aws/aws.blood 'pub const VERSION: str = "1.6.0"'
    has aws/aws.blood '/// The version. New in 1.5.0: nothing.'
    has aws/package.blood '    version: "1.6.0"'
    has aws/sqs/package.blood '    version: "1.6.0"'
    has aws/sqs/service.blood '// Generator: aws.codegen 1.6.0. Models: m.'
    has aws/sqs/service.blood '/// As the events of 1.5.0 are.'
    has aws/tests.blood 'assert agent == "blood-aws/1.6.0 app/tests"'
    has aws/tests.blood 'assert line == "scope blood-aws 1.6.0"'
    has aws/tests.blood 'assert said == "write it as the tag is, v1.6.0 or v1.6.0-rc.1\n"'
    has aws/tests.blood 'assert locked == .Some("1.6.0")'
    has aws/tests.blood '/// What 1.5.0 added, and what 11.5.0 and 1.5.01 are not.'
    has README.md '- **New in 1.5.0: signing.**'
    has README.md 'scripts/install-crt.sh --prebuilt --version v1.6.0'
    has README.md 'The nine tags of 1.6.0 are those of every release. `baws 1.6.0` says so.'
    has README.md 'The generators of `v1.4.0` and `v1.5.0` are listed.'
    has scripts/install.sh '# as v1.6.0, which says `baws 1.6.0`. New in 1.5.0: this. (new in 1.5.0)'
    has scripts/install.sh 'for bad in latest 1.6.0 v1.6 v1 v1.6.0.0 V1.6.0 "v1.6.0-"; do :; done'
    has .github/workflows/release-crt.yml '# gh workflow run release-crt.yml --ref v1.6.0'
    has docs/guide/upgrading.md 'Write `v1.5.0`.'
    has api/generator-compat.txt 'v1.4.0'
    has api/generator-compat.txt 'v1.5.0'
    [ "$(grep -c . "$tree/api/generator-compat.txt")" -eq 2 ] || fail "api/generator-compat.txt: $(cat "$tree/api/generator-compat.txt")"
    grep -q -x -F 'api/generator-compat.txt lists v1.5.0' "$dir/said" || fail "the tag added to api/generator-compat.txt was not said: $(cat "$dir/said")"
    has releases/1.5.0.md 'scripts/install-baws.sh --version v1.5.0'
    has releases/1.6.0.md 'scripts/install-baws.sh --version v1.6.0'
    has releases/1.6.0.md 'The notes of 1.5.0.'
    [ "$(cat "$tree/scripts/cut.txt")" = 'no newline at its end: v1.6.0' ] || fail "scripts/cut.txt: $(cat "$tree/scripts/cut.txt")"
    [ -z "$(tail -c 1 "$tree/scripts/cut.txt" | tr -d -c '\n')" ] || fail "a file without a last newline was given one"
    grep -q -F 'README.md:4:The generators of `v1.4.0` and `v1.5.0` are listed.' "$dir/said" || fail "the line that still names v1.5.0 was not shown: $(cat "$dir/said")"
    for words in 'docs/guide/upgrading.md has no section {#to-1-6-0}' 'docs/data/crt-history.json does not list 1.6.0' 'releases/1.6.0.md is still a draft'; do
        grep -q -F -e "not ready: $words" "$dir/said" || fail "after the change, not said: $words: $(cat "$dir/said")"
    done
    [ "$(grep -c '^not ready:' "$dir/said")" -eq 3 ] || fail "after the change, more or less than three things are missing: $(cat "$dir/said")"
    echo "ok: the version is set where it is the version, and left where it is history"

    # What a person does then.
    printf '## From 1.5.0 to 1.6.0 {#to-1-6-0}\n' >> "$tree/docs/guide/upgrading.md"
    printf '{ "releases": [ { "version": "1.6.0" }, { "version": "1.5.0" } ] }\n' > "$tree/docs/data/crt-history.json"
    sed -e 1d "$tree/releases/1.6.0.md" > "$dir/notes" && cat "$dir/notes" > "$tree/releases/1.6.0.md"
    run --check 1.6.0
    [ "$status" -eq 0 ] || fail "--check after a person finished: status $status: $(cat "$dir/said" "$dir/err")"
    grep -q -x -F 'ready: aws.VERSION, 2 packages and 1 generated clients are 1.6.0, and releases/1.6.0.md is there' "$dir/said" || fail "--check said: $(cat "$dir/said")"
    echo "ok: --check passes once the pages and the notes are written"

    # Each thing --check holds, taken away in turn.
    spoil() {
        what=$1 file=$2
        shift 2
        cp "$tree/$file" "$dir/kept"
        "$@" "$tree/$file" > "$dir/spoilt" && cat "$dir/spoilt" > "$tree/$file"
        run --check 1.6.0
        [ "$status" -eq 1 ] || fail "$what: status $status, not 1"
        grep -q -F -e "not ready: " "$dir/said" || fail "$what: nothing was said"
        cat "$dir/kept" > "$tree/$file"
        echo "ok: --check refuses $what"
    }
    spoil "a package of another version" aws/sqs/package.blood sed 's/1\.6\.0/1.5.0/'
    spoil "a client of another generator" aws/sqs/service.blood sed 's/codegen 1\.6\.0/codegen 1.5.0/'
    spoil "another aws.VERSION" aws/aws.blood sed 's/"1\.6\.0"/"1.6.1"/'
    spoil "a README that installs another tag" README.md sed 's/v1\.6\.0/v1.5.0/'
    spoil "no section in the upgrading page" docs/guide/upgrading.md sed '$d'
    spoil "a history that does not list the version" docs/data/crt-history.json sed 's/1\.6\.0/1.3.0/'
    spoil "a list of generators without the minor before" api/generator-compat.txt sed '/^v1\.5\.0$/d'
    spoil "notes that are a draft" releases/1.6.0.md sed '1s/^/<!-- DRAFT -->/'
    spoil "notes that never name the tag" releases/1.6.0.md sed 's/v1\.6\.0/it/'
    spoil "empty notes" releases/1.6.0.md sed d
    run --check 1.7.0
    [ "$status" -eq 1 ] || fail "--check of a version the tree is not: status $status, not 1"
    echo "ok: --check refuses a version the checkout is not"

    echo "$me --self-test: passed"
}

case ${1:-} in
    --self-test) [ "$#" -eq 1 ] || usage; self_test ;;
    --check)
        [ "$#" -eq 2 ] || usage
        is_version "$2" || usage
        check "$2"
        ;;
    *)
        [ "$#" -eq 1 ] || usage
        is_version "$1" || usage
        bump "$1"
        ;;
esac
