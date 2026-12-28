#!/bin/sh
# Says whether Blood (https://github.com/anomalyco/blood) has released a version newer than
# the one this repository pins (`toolchain:` in workspace.blood), and what taking it asks
# for. It changes nothing in the checkout: what it finds is a title and a text for one
# GitHub issue, which it can also open, rewrite and close. .github/workflows/blood.yml runs
# it once a day.
#
#   scripts/watch-blood.sh [--try] [--out DIR]
#       Asks GitHub for the tags of Blood. A release is a tag `vX.Y.Z`; any other tag is not
#       looked at (scripts/watch-lib.sh). When no release is newer than the pinned one, says
#       so and ends. Otherwise prints the title and the text of the issue.
#       With --try it also tries the newest release, on Linux and macOS: see "The try".
#   scripts/watch-blood.sh --issue DIR
#       Makes the issues of the repository say what DIR says (the --out of a run above): at
#       most one is open, with the label `blood` and a title that starts "Blood moved:", as
#       scripts/watch-models.sh keeps its own. Needs `gh`, GH_TOKEN and GH_REPO. Run with
#       --print in place of --issue, it prints the `gh` commands and runs only those that read.
#   scripts/watch-blood.sh --self-test
#       Runs the reading of tags, the text and --issue on tags and a `gh` it writes itself:
#       no network and no Blood.
#
# BLOOD_WATCH_PINNED stands for the pinned version and BLOOD_WATCH_REPO for Blood's
# repository, to see what the script says of another pin or of a repository that does not
# answer. BLOOD_WATCH_RUN_URL is linked in the text.
#
# The try (--try). The archive of the newest release for this system and the SHA256SUMS.txt
# of the same release are fetched, the archive is held against its line there and unpacked
# into a scratch directory, the files of this checkout are copied to another with the pin of
# workspace.blood raised, and `blood check` runs there with that toolchain. The text then
# says that it passed, or that it failed, with the end of what it printed. Nothing of it is
# pinned by this repository, which is the point: so it runs with a scratch HOME, and
# belongs in a job that may write nothing. A try that cannot be made (no archive yet, no
# network, another system) is said in the text and fails nothing.
#
# DIR (--out; a temporary directory that is removed, without it) then holds:
#
#   state      `current` (no release is newer than the pin) or `moved`
#   title      for `moved`: Blood moved: <pinned> → <latest>
#   body.md    for `moved`: the text of the issue
#   summary    one line, for a log
#   try        for `moved`: `passed`, `failed` or `not tried`
#   try.log    with --try: what the try printed
#
# What comes from elsewhere is in the text as versions (digits and dots, which is all a tag
# may be here) and, for the try, inside one code block.
#
# Status: 0 it could say what it found, whatever that is (a newer Blood that refuses this
# repository is a finding); 1 the self-test failed; 2 usage, or it could not look: GitHub did
# not answer, workspace.blood pins no toolchain, `gh` refused.
set -eu

me=watch-blood.sh
PREFIX='Blood moved:'
LABEL=blood
LABEL_COLOR=dc1f3a
LABEL_SAYS="Blood released a version newer than the pinned one (scripts/watch-blood.sh)"

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
self=$0
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

REPO=${BLOOD_WATCH_REPO:-https://github.com/anomalyco/blood}
SITE=https://github.com/anomalyco/blood
RAW=https://raw.githubusercontent.com/anomalyco/blood

usage() {
    {
        echo "usage: scripts/watch-blood.sh [--try] [--out DIR]"
        echo "       scripts/watch-blood.sh --issue DIR | --print DIR"
        echo "       scripts/watch-blood.sh --self-test"
    } >&2
    exit 2
}

# ---- try NEW: fills $out/try and $out/try.log. Uses $work and $pinned.
try() {
    new=$1
    not() {
        echo "not tried" > "$out/try"
        echo "$*" > "$out/try.why"
        echo "$me: the newer Blood was not tried: $*" >&2
    }
    case "$(uname -sm)" in
        "Linux x86_64") host=linux-x86_64 ;;
        "Linux aarch64") host=linux-arm64 ;;
        "Darwin arm64") host=macos-arm64 ;;
        *) not "Blood publishes no toolchain for this system"; return 0 ;;
    esac
    archive=blood-$new-$host.tar.gz
    mkdir -p "$work/fetched" "$work/home/.blood/toolchains/v$new" "$work/tree"
    for file in SHA256SUMS.txt "$archive"; do
        curl -fsSL --retry 3 --retry-all-errors --connect-timeout 30 -o "$work/fetched/$file" \
            "$SITE/releases/download/v$new/$file" 2> "$out/try.log" ||
            { not "the release v$new has no $file to fetch yet, or GitHub did not answer"; return 0; }
    done
    want=$(awk -v name="$archive" '$2 == name && $1 ~ /^[0-9a-f]+$/ && length($1) == 64 { print $1; n++ } END { if (n != 1) exit 1 }' \
        "$work/fetched/SHA256SUMS.txt") || { not "SHA256SUMS.txt of v$new has no line, or more than one, for $archive"; return 0; }
    got=$(if command -v sha256sum > /dev/null 2>&1; then sha256sum "$work/fetched/$archive"; else shasum -a 256 "$work/fetched/$archive"; fi | cut -d ' ' -f 1)
    [ "$got" = "$want" ] || { not "$archive is not the file SHA256SUMS.txt of its release names: nothing of it was unpacked"; return 0; }
    tar -xzf "$work/fetched/$archive" -C "$work/home/.blood/toolchains/v$new" 2> "$out/try.log" ||
        { not "$archive could not be unpacked"; return 0; }
    [ -x "$work/home/.blood/toolchains/v$new/blood" ] || { not "$archive holds no blood"; return 0; }
    (cd "$root" && git ls-files -z --cached --others --exclude-standard > "$work/files") || { not "$root is no Git checkout"; return 0; }
    (cd "$root" && tar --null -T "$work/files" -cf -) | (cd "$work/tree" && tar -xf -) || { not "could not copy the checkout"; return 0; }
    sed "s/\(toolchain: *\"\)$(printf '%s' "$pinned" | sed 's/\./\\./g')\"/\1$new\"/" "$root/workspace.blood" > "$work/tree/workspace.blood"
    limit=''
    if command -v timeout > /dev/null 2>&1; then limit='timeout 1200'; fi
    status=0
    # The words of $limit are two words.
    # shellcheck disable=SC2086
    (cd "$work/tree" && HOME="$work/home" BLOOD_TOOLCHAIN="$new" PATH="$work/home/.blood/toolchains/v$new:$PATH" \
        $limit blood check) > "$out/try.log" 2>&1 || status=$?
    echo "$me: blood check ended with status $status" >> "$out/try.log"
    if [ "$status" -eq 0 ]; then echo passed > "$out/try"; else echo failed > "$out/try"; fi
}

# ---- text PINNED LATEST NEWER: NEWER is the file of the newer releases (release_tags).
text() {
    old=$1
    new=$2
    tried=$(cat "$out/try")
    {
        echo "Blood has released a version newer than the one this repository pins (\`toolchain:\` in \`workspace.blood\`)."
        echo
        echo '| | Pinned | Latest |'
        echo '|---|---|---|'
        echo "| Blood | [$old]($SITE/releases/tag/v$old) | [$new]($SITE/releases/tag/v$new) |"
        echo
        echo "What Blood changed: $SITE/compare/v$old...v$new. The releases since the pinned one, oldest first:"
        echo
        while read -r _ tag _; do
            echo "- [${tag#v}]($SITE/releases/tag/$tag), with its [\`UPGRADE.md\`]($SITE/releases/download/$tag/UPGRADE.md) where the release has one"
        done < "$3"
        echo
        echo "### Does this repository type-check with Blood $new?"
        echo
        case $tried in
            passed)
                echo "**Yes**: \`blood check\` passed with Blood $new, in a copy of the checkout whose \`workspace.blood\` pins it. The tests, the linter, the generator and the other three systems were not run: CI says those, on a branch."
                ;;
            failed)
                echo "**No**: \`blood check\` failed with Blood $new, in a copy of the checkout whose \`workspace.blood\` pins it. Blood is pre-alpha, and a new version of it can refuse code the last one took. The end of what it printed:"
                echo
                fenced 40 < "$out/try.log"
                ;;
            *)
                if [ -s "$out/try.why" ]; then
                    echo "**Not tried**: $(cat "$out/try.why")."
                else
                    echo "**Not tried** in this run: \`scripts/watch-blood.sh --try\` tries it."
                fi
                ;;
        esac
        echo
        echo '### To take the update'
        echo
        echo "On a branch, with the work in hand. Blood $new first, and what its own migration rules would change (\`--apply\` writes it):"
        echo
        echo '```sh'
        echo "curl -fsSLO $RAW/v$new/tools/install/install.sh && sh install.sh --version $new"
        echo "blood rewrite --to $new --from $old"
        echo '```'
        echo
        echo "Then the pin, in every file that holds it. \`blood-toolchain.sha256\` takes the sums of the new release, which CI holds every archive and installer against; \`blood-earlier.sha256\` keeps the sum of the old one, for the releases listed in \`api/generator-compat.txt\` that were written for it:"
        echo
        echo '```sh'
        cat << EOF
grep -F 'blood-$old-linux-x86_64.tar.gz' .github/actions/setup/blood-toolchain.sha256 >> .github/actions/setup/blood-earlier.sha256
{
  curl -fsSL $SITE/releases/download/v$new/SHA256SUMS.txt | grep -E '  blood-$new-(linux-x86_64|linux-arm64|macos-arm64)[.]tar[.]gz\$|  blood-$new-windows-x86_64[.]zip\$'
  for f in install.sh install.ps1; do
    echo "\$(curl -fsSL $RAW/v$new/tools/install/\$f | sha256sum | cut -d ' ' -f 1)  blood-$new-\$f"
  done
} > .github/actions/setup/blood-toolchain.sha256
blood toolchain use $new                           # workspace.blood
sed -i.bak 's/toolchain: "$old"/toolchain: "$new"/' telemetry/workspace.blood && rm telemetry/workspace.blood.bak
scripts/telemetry.sh pkg update                        # telemetry/package.lock, at the tag v$new
sed -i.bak 's/^priv const BLOOD: str = "$old"/priv const BLOOD: str = "$new"/' baws/main.blood && rm baws/main.blood.bak
blood check && blood test && blood lint
EOF
        echo '```'
        echo
        echo "No script raises the pin: the lines above are all of it, and the tests of \`baws\` that write the version out say where they expect another. What is left is to read: the files below name Blood $old, most of them in a sentence that says what that version does or refuses. Each such sentence is to be tried again with $new, and the README's install lines, [Moving your project to Blood $old](https://github.com/guizmaii-opensource/blood-aws/blob/main/docs/guide/your-project.md) and \"What Blood $old changed\" in \`docs/research.md\` get their successors. CI then says the rest, on the four systems. [When Blood moves](https://github.com/guizmaii-opensource/blood-aws/blob/main/docs/project/compatibility.md#blood) says which kind of release carries the move."
        echo
        echo "<details><summary>The files that name Blood $old, with the number of lines that do</summary>"
        echo
        { git -C "$root" grep -c -F -e "$old" -- . ':!docs/package-lock.json' ':!aws/*/types.blood' ':!aws/*/enums.blood' 2> /dev/null || true; } | fenced 400
        echo
        echo '</details>'
        echo
        echo '---'
        echo
        if [ -n "${BLOOD_WATCH_RUN_URL:-}" ]; then where=" in [this run]($BLOOD_WATCH_RUN_URL)"; else where=''; fi
        echo "Written by \`scripts/watch-blood.sh\`$where on $(today). It rewrites this issue once a day while the pin is behind, and closes it when the pin is the newest release. To see the same on a clone: \`scripts/watch-blood.sh\`, with \`--try\` for the type check."
    } > "$out/body.md"
    echo "$PREFIX $old → $new" > "$out/title"
}

# ---- found PINNED TAGS: what a run says, from the file of release tags. Uses $out, $work, $try.
found() {
    pinned=$1
    is_tag "v$pinned" || cannot "workspace.blood pins '$pinned', which is no version"
    after "v$pinned" < "$2" > "$work/newer"
    if [ ! -s "$work/newer" ]; then
        echo current > "$out/state"
        echo "no change: Blood $pinned, which workspace.blood pins, is the newest release of $REPO" > "$out/summary"
        cat "$out/summary"
        return 0
    fi
    latest=$(tail -n 1 "$work/newer" | cut -d ' ' -f 2)
    latest=${latest#v}
    echo "not tried" > "$out/try"
    if [ "$try" = yes ]; then try "$latest"; fi
    echo moved > "$out/state"
    text "$pinned" "$latest" "$work/newer"
    echo "$(cat "$out/title") (blood check with it: $(cat "$out/try"))" > "$out/summary"
}

self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/watch-blood.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    failed=0
    check() {
        what=$1 file=$2
        shift 2
        for wanted in "$@"; do
            if ! grep -qF -- "$wanted" "$file"; then
                echo "self-test: $what does not say: $wanted" >&2
                sed 's/^/    /' "$file" >&2
                failed=1
            fi
        done
    }
    tab=$(printf '\t')
    # What a repository may answer: releases out of order, an annotated tag, a pre-release, a
    # tag that is more than a version, and a line that is no tag.
    cat > "$dir/raw" << EOF
1111111111111111111111111111111111111111${tab}refs/tags/v0.0.9
2222222222222222222222222222222222222222${tab}refs/tags/v0.0.26
3333333333333333333333333333333333333333${tab}refs/tags/v0.0.26^{}
4444444444444444444444444444444444444444${tab}refs/tags/v0.0.25
5555555555555555555555555555555555555555${tab}refs/tags/v0.0.10
6666666666666666666666666666666666666666${tab}refs/tags/v0.1.0-rc.1
7777777777777777777777777777777777777777${tab}refs/tags/v0.0.27\`x\`
8888888888888888888888888888888888888888${tab}refs/tags/nightly
9999999999999999999999999999999999999999${tab}refs/heads/v9.9.9
EOF
    release_tags < "$dir/raw" > "$dir/tags"
    if [ "$(cut -d ' ' -f 2,3 "$dir/tags" | tr '\n' ' ')" != "v0.0.9 1111111111111111111111111111111111111111 v0.0.10 5555555555555555555555555555555555555555 v0.0.25 4444444444444444444444444444444444444444 v0.0.26 3333333333333333333333333333333333333333 " ]; then
        echo "self-test: the release tags are not read as they should be:" >&2
        sed 's/^/    /' "$dir/tags" >&2
        failed=1
    fi
    out=$dir/out
    work=$dir/work
    mkdir "$out" "$work"
    try=no
    found 0.0.26 "$dir/tags" > /dev/null
    check "the state of a pin that is the newest" "$out/state" current
    found 0.0.10 "$dir/tags"
    check "the state of a pin that is behind" "$out/state" moved
    check "the title" "$out/title" "Blood moved: 0.0.10 → 0.0.26"
    check "the text" "$out/body.md" "compare/v0.0.10...v0.0.26" "- [0.0.25](" "- [0.0.26](" '**Not tried** in this run' \
        "blood toolchain use 0.0.26" "blood rewrite --to 0.0.26 --from 0.0.10" "blood-0.0.10-linux-x86_64.tar.gz"
    if grep -q -e '- \[0\.0\.9\]' -e '0\.1\.0' -e '0\.0\.27' "$out/body.md"; then
        echo "self-test: the text names a release that is not newer, or a tag that is no release" >&2
        failed=1
    fi
    echo failed > "$out/try"
    # The backquotes are text here, not a command.
    # shellcheck disable=SC2016
    printf 'error: no such thing @someone `x` [l](http://e)\n' > "$out/try.log"
    text 0.0.10 0.0.26 "$work/newer"
    # shellcheck disable=SC2016
    check "the text of a try that failed" "$out/body.md" '**No**: `blood check` failed with Blood 0.0.26' "error: no such thing @someone 'x' [l](http://e)"
    if awk '/^```/ { inside = !inside; next } !inside && /@/ { found = 1 } END { exit !found }' "$out/body.md"; then
        echo "self-test: the text has an @ outside a code block" >&2
        failed=1
    fi

    fake_gh "$dir"
    asked() {
        echo "$1" > "$out/state"
        printf '%s' "$2" > "$dir/open"
        printf '%s' "$3" > "$dir/labels"
        : > "$dir/asked"
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_OPEN="$dir/open" GH_LABELS="$dir/labels" \
            sh "$self" --issue "$out" > "$dir/said" 2>&1 || {
            echo "self-test: --issue failed for $1" >&2
            sed 's/^/    /' "$dir/said" >&2
            failed=1
        }
    }
    asked moved '' ''
    check "a first issue" "$dir/asked" 'label create blood' \
        "issue create --title Blood moved: 0.0.10 → 0.0.26 --label blood --body-file $out/body.md"
    asked moved '12
7
' 'blood
'
    check "an issue that is open" "$dir/asked" 'issue close 7 --reason not planned' \
        "issue edit 12 --title Blood moved: 0.0.10 → 0.0.26 --body-file $out/body.md"
    asked current '12
' ''
    check "a pin that caught up" "$dir/asked" 'issue close 12 --reason completed'
    # A title that is more than the prefix and two versions is not handed to gh.
    # shellcheck disable=SC2016
    echo 'Blood moved: 0.0.10 → $(id)' > "$out/title"
    echo moved > "$out/state"
    : > "$dir/asked"
    if PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_OPEN="$dir/open" GH_LABELS="$dir/labels" sh "$self" --issue "$out" > /dev/null 2>&1 ||
        grep -q 'issue edit\|issue create' "$dir/asked"; then
        echo "self-test: a title that is more than versions was taken" >&2
        failed=1
    fi

    [ "$failed" -eq 0 ] || exit 1
    echo "ok: watch-blood.sh reads the release tags, writes the issue and keeps one open"
}

out=''
try=no
while [ "$#" -gt 0 ]; do
    case $1 in
        --out)
            [ "$#" -ge 2 ] || usage
            out=$2
            shift 2
            ;;
        --try)
            try=yes
            shift
            ;;
        --issue | --print)
            if [ "$#" -ne 2 ] || [ -n "$out" ] || [ "$try" = yes ]; then usage; fi
            if [ "$1" = --issue ]; then issue "$2" run; else issue "$2" print; fi
            exit 0
            ;;
        --self-test)
            if [ "$#" -ne 1 ] || [ -n "$out" ] || [ "$try" = yes ]; then usage; fi
            self_test
            exit 0
            ;;
        *) usage ;;
    esac
done

work=$(mktemp -d "${TMPDIR:-/tmp}/watch-blood.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM
if [ -z "$out" ]; then
    out=$work/out
    mkdir "$out"
else
    mkdir -p "$out"
    out=$(CDPATH='' cd -- "$out" && pwd -P)
    rm -f "$out/state" "$out/title" "$out/body.md" "$out/summary" "$out/try" "$out/try.log" "$out/try.why"
fi

pinned=${BLOOD_WATCH_PINNED:-$(sed -n 's/.*toolchain: *"\([0-9][0-9.]*\)".*/\1/p' "$root/workspace.blood")}
[ -n "$pinned" ] || cannot "workspace.blood pins no toolchain"
remote_tags "$REPO" > "$work/tags"
found "$pinned" "$work/tags"
if [ "$(cat "$out/state")" = moved ]; then
    echo "title: $(cat "$out/title")"
    echo
    cat "$out/body.md"
fi
