#!/bin/sh
# Says whether a tool that the checks of this repository fetch at a pinned version has a
# release newer than its pin. Dependabot keeps the actions of the workflows and the packages
# of the website current, and cannot see these: a version and a SHA-256 written in a script.
# It changes nothing in the checkout: what it finds is a title and a text for one GitHub
# issue, which it can also open, rewrite and close. .github/workflows/tools.yml runs it once
# a day.
#
#   scripts/watch-tools.sh [--out DIR]
#       Asks GitHub for the tags of each tool's repository. A release is a tag `v1.2.3`; any
#       other tag is not looked at (scripts/watch-lib.sh). When no tool has a release newer
#       than its pin, says so and ends. Otherwise prints the title and the text of the issue.
#   scripts/watch-tools.sh --issue DIR
#       Makes the issues of the repository say what DIR says (the --out of a run above): at
#       most one is open, with the label `tools` and a title that starts "Pinned tools
#       moved:", as scripts/watch-models.sh keeps its own. Needs `gh`, GH_TOKEN and GH_REPO.
#       Run with --print in place of --issue, it prints the `gh` commands and runs only
#       those that read.
#
# The tools, and where each is pinned:
#
#   otelcol              VERSION of scripts/fetch-otelcol.sh, with the SHA-256 of its archive:
#                        the OpenTelemetry Collector of scripts/check-telemetry.sh
#   aws-lambda-rie       RIE_TAG of scripts/check-lambda.sh, with two SHA-256: AWS's emulator
#                        of the Lambda runtime interface
#   aws-otel-collector   the tag and the digest in COLLECTOR_IMAGE of aws-proof/parts/telemetry.sh:
#                        the AWS Distro for OpenTelemetry Collector of the proof on AWS
#
# AWS Emulator is not here: scripts/install-aws-emulator.sh installs the latest package of
# AWS's LTS channel, which is no pin. TOOLS_WATCH_PINS names a file that stands for the
# three pins, NAME|REPOSITORY|TAG|WHERE on a line, to see what the script says of others.
#
# DIR (--out) holds `state` (`current` or `moved`), and for `moved` the `title` (Pinned tools
# moved: <tool> <version>, ...), `body.md` and `summary`. What comes from a tool's
# repository is in the text as versions, which are digits and dots.
#
# Status: 0 it could say what it found; 2 usage, or it could not look: GitHub did not
# answer, a script no longer has the pin where this reads it, `gh` refused.
set -eu

me=watch-tools.sh
PREFIX='Pinned tools moved:'
LABEL=tools
LABEL_COLOR=0e8a16
LABEL_SAYS="A tool the checks fetch at a pinned version has a newer release (scripts/watch-tools.sh)"

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

usage() {
    {
        echo "usage: scripts/watch-tools.sh [--out DIR]"
        echo "       scripts/watch-tools.sh --issue DIR | --print DIR"
    } >&2
    exit 2
}

# ---- pins > NAME|REPOSITORY|TAG|WHERE, read from the three scripts.
pins() {
    if [ -n "${TOOLS_WATCH_PINS:-}" ]; then
        cat "$TOOLS_WATCH_PINS" || cannot "cannot read $TOOLS_WATCH_PINS"
        return 0
    fi
    otelcol=$(sed -n 's/^VERSION=\([0-9][0-9.]*\)$/\1/p' "$root/scripts/fetch-otelcol.sh")
    rie=$(sed -n 's/^RIE_TAG=\(v[0-9][0-9.]*\)$/\1/p' "$root/scripts/check-lambda.sh")
    adot=$(sed -n 's/^COLLECTOR_IMAGE=.*aws-otel-collector:\(v[0-9][0-9.]*\)@.*/\1/p' "$root/aws-proof/parts/telemetry.sh")
    [ -n "$otelcol" ] || cannot "scripts/fetch-otelcol.sh has no VERSION=1.2.3"
    [ -n "$rie" ] || cannot "scripts/check-lambda.sh has no RIE_TAG=v1.2"
    [ -n "$adot" ] || cannot "aws-proof/parts/telemetry.sh has no tag in COLLECTOR_IMAGE"
    echo "otelcol|https://github.com/open-telemetry/opentelemetry-collector-releases|v$otelcol|scripts/fetch-otelcol.sh"
    echo "aws-lambda-rie|https://github.com/aws/aws-lambda-runtime-interface-emulator|$rie|scripts/check-lambda.sh"
    echo "aws-otel-collector|https://github.com/aws-observability/aws-otel-collector|$adot|aws-proof/parts/telemetry.sh"
}

# ---- how NAME: what moving that pin takes, as the script that holds it says.
how() {
    case $1 in
        otelcol) echo "\`VERSION\` and \`SHA256_LINUX_X86_64\` of \`scripts/fetch-otelcol.sh\`: fetch the archive, read what it is, and write its \`sha256sum\`, as the head of the script says. Then \`scripts/check-telemetry.sh\`." ;;
        aws-lambda-rie) echo "\`RIE_TAG\`, \`RIE_SHA256_x86_64\` and \`RIE_SHA256_arm64\` of \`scripts/check-lambda.sh\`, the sums of the two files of the release. Then \`scripts/check-lambda.sh\`." ;;
        aws-otel-collector) echo "The tag and \`COLLECTOR_DIGEST\` of \`aws-proof/parts/telemetry.sh\`: the digest of the image index, taken as the comment above it says. It is run by the proof on AWS alone, which CI does not run." ;;
        *) echo "Its pin, where it is written." ;;
    esac
}

look() {
    pins > "$work/table"
    : > "$work/moves"
    while IFS='|' read -r name repo tag where; do
        printf '%s\n' "$name" | grep -Eq '^[a-z0-9][a-z0-9-]{0,40}$' || cannot "'$name' is no name of a tool"
        is_tag "$tag" || cannot "the pin of $name, '$tag', is no version"
        remote_tags "$repo" > "$work/tags"
        after "$tag" < "$work/tags" > "$work/newer"
        [ -s "$work/newer" ] || continue
        new=$(tail -n 1 "$work/newer" | cut -d ' ' -f 2)
        is_tag "$new" || cannot "$repo gave '$new' for its newest release"
        echo "$name|$repo|$tag|$new|$where" >> "$work/moves"
    done < "$work/table" || exit 2
    tools=$(wc -l < "$work/table" | tr -d ' ')
    if [ ! -s "$work/moves" ]; then
        echo current > "$out/state"
        echo "no change: each of the $tools pinned tools is at its newest release" > "$out/summary"
        return 0
    fi
    echo moved > "$out/state"
    echo "$PREFIX $(awk -F '|' '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $1, substr($4, 2) }' "$work/moves")" > "$out/title"
    {
        echo "A tool that the checks of this repository fetch at a pinned version has a newer release. Dependabot does not see these pins: each is a version and a SHA-256 in a script."
        echo
        echo '| Tool | Pinned | Latest | What changed | Pinned in |'
        echo '|---|---|---|---|---|'
        while IFS='|' read -r name repo old new where; do
            echo "| $name | [$old]($repo/releases/tag/$old) | [$new]($repo/releases/tag/$new) | [$old...$new]($repo/compare/$old...$new) | \`$where\` |"
        done < "$work/moves"
        echo
        echo '### To take an update'
        echo
        echo "Nothing here is urgent by itself: these tools are what the library is checked against, and no program that uses the library runs them. A newer one is worth taking for what it checks, and each pin moves alone."
        echo
        while IFS='|' read -r name _ _ _ _; do
            echo "- **$name.** $(how "$name")"
        done < "$work/moves"
        echo
        echo '---'
        echo
        if [ -n "${TOOLS_WATCH_RUN_URL:-}" ]; then where=" in [this run]($TOOLS_WATCH_RUN_URL)"; else where=''; fi
        echo "Written by \`scripts/watch-tools.sh\`$where on $(today). It rewrites this issue once a day while a pin is behind, and closes it when none is. To see the same on a clone: \`scripts/watch-tools.sh\`."
    } > "$out/body.md"
    cat "$out/title" > "$out/summary"
}

out=''
while [ "$#" -gt 0 ]; do
    case $1 in
        --out)
            [ "$#" -ge 2 ] || usage
            out=$2
            shift 2
            ;;
        --issue | --print)
            if [ "$#" -ne 2 ] || [ -n "$out" ]; then usage; fi
            if [ "$1" = --issue ]; then issue "$2" run; else issue "$2" print; fi
            exit 0
            ;;
        *) usage ;;
    esac
done

GIT_TERMINAL_PROMPT=0
export GIT_TERMINAL_PROMPT
work=$(mktemp -d "${TMPDIR:-/tmp}/watch-tools.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM
if [ -z "$out" ]; then
    out=$work/out
    mkdir "$out"
else
    mkdir -p "$out"
    out=$(CDPATH='' cd -- "$out" && pwd -P)
    rm -f "$out/state" "$out/title" "$out/body.md" "$out/summary"
fi
look
if [ "$(cat "$out/state")" = moved ]; then
    echo "title: $(cat "$out/title")"
    echo
    cat "$out/body.md"
else
    cat "$out/summary"
fi
