#!/bin/sh
# Says whether a link of the website that leaves the site is dead, and keeps one GitHub
# issue about it: "Website: dead links" (label `website`), rewritten while one is dead and
# closed when none is. .github/workflows/links.yml runs it once a week. The links inside
# the site, and their anchors, are not this script's: every build of the site checks them
# (docs/scripts/links.mjs, which `npm run build` runs).
#
#   scripts/watch-links.sh [--out DIR] [DIST]
#       Asks for every address the built site (DIST, default docs/.vitepress/dist: run
#       `npm run build` in docs/ first) links to, and prints what it found: the dead ones,
#       and apart from them those that could not be checked. It is `node
#       docs/scripts/links.mjs --external`, whose head says what "dead" is.
#   scripts/watch-links.sh --issue DIR
#       Makes the issues of the repository say what DIR says (the --out of a run above), as
#       scripts/watch-lib.sh keeps one issue. Needs `gh`, GH_TOKEN and GH_REPO. Run with
#       --print in place of --issue, it prints the `gh` commands and runs only those that
#       read.
#   scripts/watch-links.sh --self-test
#       Runs the check on a site and a server it makes itself, and --issue on a `gh` it
#       writes itself: no network beyond this machine. Needs node.
#
# A site that answers 401, 403 or 429, an error of a server and an answer that does not
# come are "could not check", never "dead": they are listed, and open no issue by
# themselves. LINKS_RUN_URL is linked in the text.
#
# Status: 0 it could say what it found; 1 the self-test failed; 2 usage, or it could not
# look: no built site, no node, `gh` refused.
set -eu

me=watch-links.sh
PREFIX='Website: dead links'
LABEL=website
LABEL_COLOR=1d76db
LABEL_SAYS="A link of the website leads nowhere (scripts/watch-links.sh)"
ISSUE_CURRENT='No link of the website is dead any more'

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
self=$0
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

usage() {
    {
        echo "usage: scripts/watch-links.sh [--out DIR] [DIST]"
        echo "       scripts/watch-links.sh --issue DIR | --print DIR"
        echo "       scripts/watch-links.sh --self-test"
    } >&2
    exit 2
}

self_test() {
    command -v node > /dev/null 2>&1 || cannot "the self-test needs node"
    node "$root/docs/scripts/links.mjs" --self-test || exit 1
    dir=$(mktemp -d "${TMPDIR:-/tmp}/watch-links.XXXXXX")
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
    out=$dir/out
    mkdir "$out"
    echo "$PREFIX" > "$out/title"
    echo "the text" > "$out/body.md"
    echo "2 links that leave the website are dead, 1 could not be checked" > "$out/summary"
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
    check "a first issue" "$dir/asked" 'label create website' "issue create --title Website: dead links --label website --body-file $out/body.md"
    asked moved '12
' 'website
'
    check "an issue that is open" "$dir/asked" "issue edit 12 --title Website: dead links --body-file $out/body.md"
    echo "no link that leaves the website is dead: 40 are alive, 3 could not be checked" > "$out/summary"
    asked current '12
' ''
    check "links that are mended" "$dir/asked" 'issue close 12 --reason completed --comment No link of the website is dead any more: no link that leaves the website is dead: 40 are alive'
    # A title that is another than the one is not handed to gh.
    # shellcheck disable=SC2016
    echo 'Website: dead links $(id)' > "$out/title"
    echo moved > "$out/state"
    : > "$dir/asked"
    if PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_OPEN="$dir/open" GH_LABELS="$dir/labels" sh "$self" --issue "$out" > /dev/null 2>&1 ||
        grep -q 'issue edit\|issue create' "$dir/asked"; then
        echo "self-test: a title that is more than the one was taken" >&2
        failed=1
    fi
    [ "$failed" -eq 0 ] || exit 1
    echo "ok: watch-links.sh keeps one issue about the dead links of the website"
}

out=''
dist=''
while [ "$#" -gt 0 ]; do
    case $1 in
        --out)
            [ "$#" -ge 2 ] || usage
            out=$2
            shift 2
            ;;
        --issue | --print)
            if [ "$#" -ne 2 ] || [ -n "$out" ] || [ -n "$dist" ]; then usage; fi
            if [ "$1" = --issue ]; then issue "$2" run; else issue "$2" print; fi
            exit 0
            ;;
        --self-test)
            if [ "$#" -ne 1 ] || [ -n "$out" ] || [ -n "$dist" ]; then usage; fi
            self_test
            exit 0
            ;;
        -*) usage ;;
        *)
            [ -z "$dist" ] || usage
            dist=$1
            shift
            ;;
    esac
done

command -v node > /dev/null 2>&1 || cannot "node is not installed"
work=$(mktemp -d "${TMPDIR:-/tmp}/watch-links.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM
[ -n "$out" ] || out=$work/out
status=0
if [ -n "$dist" ]; then
    node "$root/docs/scripts/links.mjs" --external --out "$out" "$dist" || status=$?
else
    node "$root/docs/scripts/links.mjs" --external --out "$out" || status=$?
fi
[ "$status" -eq 0 ] || cannot "docs/scripts/links.mjs could not look (status $status)"
