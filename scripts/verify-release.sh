#!/bin/sh
# Looks at a published release the way somebody who installs it does, and says what is
# wrong in one GitHub issue. The release workflow checks what it is about to attach; this
# asks afterwards, of what GitHub then serves: the files, their sums and who built them,
# the Homebrew tap, an install by the documented command, and a project that depends on
# the tag. .github/workflows/verify-release.yml runs it when the release workflow has
# ended, and by hand for any tag.
#
#   scripts/verify-release.sh TAG [--out DIR] PART...
#       Checks the parts named, in that order, and prints a line for each thing it held:
#       `ok`, `FAILED` or `skipped`. With --out, DIR/PART.result has the same lines and
#       DIR/PART.log the end of what a command that failed said. TAG is the tag of the
#       release, as v1.2.3 or v1.2.3-rc.1. Needs `gh`, GH_TOKEN and GH_REPO; it reads only.
#   scripts/verify-release.sh --issue TAG DIR [PART=RESULT...]
#       Makes the issues of the repository say what the results in DIR say: when a part
#       failed, the issue "Release TAG: verification failed" (label `release`) is opened, or
#       rewritten when it is open already; when none did, an open one is closed. PART=RESULT
#       names a part that had to report and how its job ended (success, failure,
#       cancelled, skipped, abandoned): a part that is named and has no result in DIR is a failure,
#       "did not report". Run with --print in place of --issue, it prints the `gh` commands
#       that write, and runs only those that read.
#   scripts/verify-release.sh --self-test
#       Runs the above against stand-ins for `gh`, `brew` and the network. Asks nobody.
#
# The parts:
#
#   files     the release is published and carries the nine files, by their names: the
#             four programs of baws, the four archives of the CRT, SHA256SUMS, and no
#             other baws or archive; SHA256SUMS has one line for each of the eight and the
#             SHA-256 of each file as it is downloaded; and GitHub says of each that the
#             release workflow built it from the tag, at the commit of the tag, on GitHub's
#             runners (`gh attestation verify`, as the notes of a release tell a reader)
#   tap       Formula/baws.rb of the Homebrew tap names the version, and after the address
#             of each of the three programs Homebrew installs, the SHA-256 SHA256SUMS has
#             for it. Skipped for a pre-release, which the tap never follows
#   install   the bootstrap of the tag, fetched and run as the README says
#             (raw.githubusercontent.com/.../TAG/scripts/install-baws.sh, --version TAG),
#             installs into a scratch directory, and the program says `baws X.Y.Z`. On the
#             system it runs on: Linux or macOS
#   brew      `brew install guizmaii-opensource/tap/baws` works with the Homebrew of the
#             machine, and the program it installs says `baws X.Y.Z`. Skipped for a
#             pre-release
#   consumer  scripts/check-consumer.sh with the repository and the tag: a program outside
#             the workspace depends on the packages by the tag, as `blood pkg add ...@TAG`
#             does, and builds. Needs Blood and an installed CRT, as that script does.
#             VERIFY_TREE names the checkout whose check-consumer.sh is run (default: this
#             one): the workflow gives it the checkout of the tag, so that the release is
#             held against the Blood it pins
#
# `install`, `brew` and `consumer` run what the release carries, on the machine: the jobs
# that run them may read and nothing else. Nothing a release says reaches the issue but
# inside a code block, with backquotes and control characters taken out
# (scripts/watch-lib.sh, `fenced`), and the names of files are held to the nine above.
#
# For the tests: VERIFY_TAP_FORMULA and VERIFY_INSTALLER name files that stand for the
# formula of the tap and for the bootstrap of the tag, which are otherwise fetched.
#
# Status: 0 every part named passed or was skipped; 1 one of them failed; 2 usage, or
# `gh` refused what --issue asked.
set -eu

me=verify-release.sh
LABEL=release
LABEL_COLOR=b60205
LABEL_SAYS="A published release is not what it should be (scripts/verify-release.sh)"
TAP=${VERIFY_TAP:-guizmaii-opensource/homebrew-tap}
TAP_NAME=${VERIFY_TAP_NAME:-guizmaii-opensource/tap}
SYSTEMS='linux-x86_64 linux-arm64 macos-arm64 windows-x86_64'

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

usage() {
    {
        echo "usage: scripts/verify-release.sh TAG [--out DIR] PART...     (files tap install brew consumer)"
        echo "       scripts/verify-release.sh --issue TAG DIR [PART=RESULT...] | --print TAG DIR [PART=RESULT...]"
        echo "       scripts/verify-release.sh --self-test"
    } >&2
    exit 2
}

is_release_tag() {
    printf '%s\n' "$1" | grep -Eq '^v[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}(-[0-9A-Za-z.]{1,40})?$'
}

is_part() {
    case $1 in files | tap | install | brew | consumer) return 0 ;; *) return 1 ;; esac
}

# The nine files of the release TAG, one a line, the sums last.
expected() {
    for system in $SYSTEMS; do
        case $system in windows-*) echo "baws-$1-$system.exe" ;; *) echo "baws-$1-$system" ;; esac
    done
    for system in $SYSTEMS; do echo "blood-aws-crt-$1-$system.tar.gz"; done
    echo SHA256SUMS
}

sha256_of() {
    if command -v sha256sum > /dev/null 2>&1; then
        sha256sum "$1" | cut -d ' ' -f 1
    else
        shasum -a 256 "$1" | cut -d ' ' -f 1
    fi
}

# ---- What a part says. Each line goes to the output and, with --out, to PART.result.
ok() {
    echo "ok: $*"
    echo "ok	$*" >> "$result"
}
failed() {
    echo "FAILED: $*"
    echo "failed	$*" >> "$result"
    bad=1
}
skipped() {
    echo "skipped: $*"
    echo "skipped	$*" >> "$result"
}
# said FILE: keeps the end of what a command said, for the issue.
said() {
    tail -n 30 "$1" | sed 's/^/    /'
    tail -n 30 "$1" >> "$log"
}

# the_release: asks GitHub for the release of the tag. $work/view has whether it is a draft,
# then a line for each file it carries: the number GitHub gives the file, and its name.
the_release() {
    gh api "repos/$GH_REPO/releases/tags/$tag" \
        --jq '(.draft | tostring), (.assets[] | "\(.id) \(.name)")' > "$work/view" 2> "$work/err" && [ -s "$work/view" ]
}

# fetch NAME DIR: downloads the file NAME of the release into DIR.
fetch() {
    number=$(sed 1d "$work/view" | awk -v name="$1" '{ n = $1; sub(/^[^ ]* /, "") } $0 == name { print n; exit }')
    case $number in *[!0-9]* | '') echo "the release has no file $1" > "$work/err"; return 1 ;; esac
    mkdir -p "$2"
    gh api -H 'Accept: application/octet-stream' "repos/$GH_REPO/releases/assets/$number" < /dev/null > "$2/$1" 2> "$work/err"
}

part_files() {
    if ! the_release; then
        failed "GitHub gave no release for the tag $tag"
        said "$work/err"
        return 0
    fi
    if [ "$(head -n 1 "$work/view")" != false ]; then failed "the release $tag is a draft, not published"; fi
    sed 1d "$work/view" | sed 's/^[^ ]* //' > "$work/assets"
    expected "$tag" > "$work/expected"
    missing=$(grep -v -x -F -f "$work/assets" "$work/expected" | tr '\n' ' ' || true)
    if [ -n "$missing" ]; then
        failed "the release $tag does not carry: $missing"
    else
        ok "the release $tag carries its nine files"
    fi
    stray=$(grep -E -x '(blood-aws-crt-|baws-).*' "$work/assets" | grep -c -v -x -F -f "$work/expected" || true)
    if [ "$stray" -ne 0 ]; then failed "the release $tag carries $stray files named baws-* or blood-aws-crt-* that are not its own"; fi

    mkdir "$work/release"
    while read -r file; do
        grep -q -x -F -e "$file" "$work/assets" || continue
        if ! fetch "$file" "$work/release"; then
            rm -f "$work/release/$file"
            failed "$file could not be downloaded"
            said "$work/err"
        fi
    done < "$work/expected"

    sums=$work/release/SHA256SUMS
    grep -v -x -F SHA256SUMS "$work/expected" > "$work/eight"
    if [ ! -f "$sums" ]; then
        failed "there is no SHA256SUMS to hold the files against"
    else
        lines=$(grep -c . "$sums" || true)
        if [ "$lines" -ne 8 ]; then failed "SHA256SUMS has $lines lines, and a release has eight files beside it"; fi
        matched=0
        while read -r file; do
            want=$(awk -v name="$file" '{ f = $2; sub(/^\*/, "", f) } NF == 2 && f == name { print $1 }' "$sums")
            if ! printf '%s\n' "$want" | grep -Eq '^[0-9a-f]{64}$'; then
                failed "SHA256SUMS has no line, or more than one, for $file"
            elif [ ! -f "$work/release/$file" ]; then
                :
            elif [ "$(sha256_of "$work/release/$file")" != "$want" ]; then
                failed "$file, as downloaded, is not the file SHA256SUMS lists"
            else
                matched=$((matched + 1))
            fi
        done < "$work/eight"
        if [ "$matched" -eq 8 ]; then ok "each of the eight files has the SHA-256 that SHA256SUMS lists"; fi
    fi

    commit=$(gh api "repos/$GH_REPO/commits/$tag" --jq .sha 2> "$work/err") || commit=''
    if ! is_commit "$commit"; then
        failed "GitHub did not say which commit the tag $tag names, so nothing could be asked about who built the files"
        said "$work/err"
        return 0
    fi
    attested=0
    while read -r file; do
        [ -f "$work/release/$file" ] || continue
        if gh attestation verify "$work/release/$file" --repo "$GH_REPO" \
            --signer-workflow "$GH_REPO/.github/workflows/release-crt.yml" \
            --source-ref "refs/tags/$tag" --source-digest "$commit" --deny-self-hosted-runners \
            < /dev/null > "$work/err" 2>&1; then
            attested=$((attested + 1))
        else
            failed "gh attestation verify does not confirm that the release workflow built $file from $tag at $commit"
            said "$work/err"
        fi
    done < "$work/eight"
    if [ "$attested" -eq 8 ]; then ok "each of the eight files was built by the release workflow, from $tag at $commit"; fi
}

part_tap() {
    case $tag in *-*) skipped "the tap does not follow a pre-release"; return 0 ;; esac
    formula=$work/baws.rb
    if [ -n "${VERIFY_TAP_FORMULA:-}" ]; then
        cp "$VERIFY_TAP_FORMULA" "$formula"
    elif ! curl -q --proto '=https' --tlsv1.2 --silent --show-error --fail --location --retry 3 --max-time 120 \
        --max-filesize 1048576 -o "$formula" "https://raw.githubusercontent.com/$TAP/HEAD/Formula/baws.rb" 2> "$work/err"; then
        failed "Formula/baws.rb of $TAP could not be fetched"
        said "$work/err"
        return 0
    fi
    if ! the_release || ! fetch SHA256SUMS "$work/sums"; then
        failed "SHA256SUMS of $tag could not be downloaded, so the formula has nothing to be held against"
        said "$work/err"
        return 0
    fi
    version=${tag#v}
    if grep -q -x -F "  version \"$version\"" "$formula"; then
        ok "the formula of $TAP names the version $version"
    else
        has=$(sed -n 's/^  version "\([0-9][0-9A-Za-z.-]*\)"$/\1/p' "$formula" | head -n 1)
        failed "the formula of $TAP names the version '${has:-none}', not $version: the tap was not updated for this release"
    fi
    for system in macos-arm64 linux-x86_64 linux-arm64; do
        file=baws-$tag-$system
        want=$(awk -v name="$file" '{ f = $2; sub(/^\*/, "", f) } NF == 2 && f == name { print $1 }' "$work/sums/SHA256SUMS")
        if ! printf '%s\n' "$want" | grep -Eq '^[0-9a-f]{64}$'; then
            failed "SHA256SUMS of $tag has no line for $file"
            continue
        fi
        # Every address of the file in the formula, and the line after each.
        if awk -v url="url \"https://github.com/$GH_REPO/releases/download/$tag/$file\"" -v sum="sha256 \"$want\"" '
            { line = $0; sub(/^[[:space:]]+/, "", line) }
            after { if (line != sum) wrong = 1; after = 0 }
            line == url { found = 1; after = 1 }
            END { exit (found && !wrong && !after) ? 0 : 1 }
        ' "$formula"; then
            ok "the formula gives $file the SHA-256 of the release"
        else
            failed "the formula does not give $file, at its address in the release $tag, the SHA-256 that SHA256SUMS lists"
        fi
    done
}

# says_version PROGRAM: the program says `baws X.Y.Z` first, X.Y.Z being what the tag names.
says_version() {
    release=${tag#v}
    release=${release%%-*}
    first=$("$1" --version 2> "$work/err" | head -n 1) || first=''
    if [ "$first" = "baws $release" ]; then
        ok "$2 says: baws $release"
    else
        failed "$2 does not say 'baws $release' first when asked for its version"
        printf '%s\n' "$first" > "$work/said"
        cat "$work/err" >> "$work/said"
        said "$work/said"
    fi
}

part_install() {
    installer=$work/install-baws.sh
    if [ -n "${VERIFY_INSTALLER:-}" ]; then
        cp "$VERIFY_INSTALLER" "$installer"
    elif ! curl -q --proto '=https' --tlsv1.2 -fsSL --retry 3 --max-time 120 --max-filesize 1048576 -o "$installer" \
        "https://raw.githubusercontent.com/$GH_REPO/$tag/scripts/install-baws.sh" 2> "$work/err"; then
        failed "the bootstrap of $tag could not be fetched (raw.githubusercontent.com/$GH_REPO/$tag/scripts/install-baws.sh)"
        said "$work/err"
        return 0
    fi
    if BAWS_INSTALL_DIR="$work/bin" sh "$installer" --version "$tag" < /dev/null > "$work/out" 2>&1 && [ -x "$work/bin/baws" ]; then
        ok "the bootstrap of $tag installs baws on $(uname -sm)"
        says_version "$work/bin/baws" "the baws it installed"
    else
        failed "the bootstrap of $tag does not install baws on $(uname -sm)"
        said "$work/out"
    fi
}

part_brew() {
    case $tag in *-*) skipped "the tap does not follow a pre-release"; return 0 ;; esac
    brew=${BREW:-}
    if [ -z "$brew" ]; then
        if command -v brew > /dev/null 2>&1; then
            brew=brew
        elif [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then
            brew=/home/linuxbrew/.linuxbrew/bin/brew
        else
            failed "there is no Homebrew on this machine to install with"
            return 0
        fi
    fi
    if HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1 \
        "$brew" install "$TAP_NAME/baws" < /dev/null > "$work/out" 2>&1; then
        ok "brew install $TAP_NAME/baws works on $(uname -sm)"
        prefix=$("$brew" --prefix 2> /dev/null) || prefix=''
        if [ -x "$prefix/bin/baws" ]; then
            says_version "$prefix/bin/baws" "the baws Homebrew installed"
        else
            failed "Homebrew installed no $prefix/bin/baws"
        fi
    else
        failed "brew install $TAP_NAME/baws fails on $(uname -sm)"
        said "$work/out"
    fi
}

part_consumer() {
    tree=${VERIFY_TREE:-$root}
    if [ ! -f "$tree/scripts/check-consumer.sh" ]; then
        failed "there is no scripts/check-consumer.sh in $tree"
        return 0
    fi
    if "$tree/scripts/check-consumer.sh" "github:$GH_REPO" "$tag" < /dev/null > "$work/out" 2>&1; then
        ok "a program outside the workspace depends on the packages by the tag $tag, and builds"
    else
        failed "a program that depends on the packages by the tag $tag does not build (scripts/check-consumer.sh github:$GH_REPO $tag)"
        said "$work/out"
    fi
}

verify() {
    tag=$1
    shift
    out=''
    if [ "${1:-}" = --out ]; then
        [ "$#" -ge 2 ] || usage
        out=$2
        shift 2
    fi
    [ "$#" -ge 1 ] || usage
    for part in "$@"; do is_part "$part" || usage; done
    is_release_tag "$tag" || cannot "'$(printf '%s' "$tag" | tr -c 'A-Za-z0-9.+-' '?')' is no tag of a release: v1.2.3, or v1.2.3-rc.1"
    command -v gh > /dev/null 2>&1 || cannot "needs gh"
    [ -n "${GH_REPO:-}" ] || cannot "GH_REPO is not set (owner/name)"
    top=$(mktemp -d "${TMPDIR:-/tmp}/verify-release.XXXXXX")
    trap 'rm -rf "$top"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM
    if [ -z "$out" ]; then
        out=$top/out
        mkdir "$out"
    else
        mkdir -p "$out"
        out=$(CDPATH='' cd -- "$out" && pwd -P)
    fi
    bad=0
    for part in "$@"; do
        work=$top/$part
        mkdir "$work"
        result=$out/$part.result
        log=$out/$part.log
        : > "$result"
        : > "$log"
        echo "== $part"
        "part_$part"
        [ -s "$log" ] || rm -f "$log"
    done
    return "$bad"
}

# ---- --issue TAG DIR [PART=RESULT...], --print.
issue_of() {
    how=$1
    tag=$2
    dir=$3
    shift 3
    is_release_tag "$tag" || cannot "'$(printf '%s' "$tag" | tr -c 'A-Za-z0-9.+-' '?')' is no tag of a release"
    [ -d "$dir" ] || cannot "$dir is no directory"
    command -v gh > /dev/null 2>&1 || cannot "--issue needs gh"
    title="Release $tag: verification failed"
    work=$(mktemp -d "${TMPDIR:-/tmp}/verify-release.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM
    act() {
        if [ "$how" = print ]; then
            printf 'would run: gh'
            for word in "$@"; do
                case $word in
                    *[!A-Za-z0-9_./:=-]* | '') printf " '%s'" "$word" ;;
                    *) printf ' %s' "$word" ;;
                esac
            done
            printf '\n'
        else
            gh "$@" || cannot "gh $1 $2 failed"
        fi
    }

    # The parts that reported, and those that had to and did not.
    failures=0
    : > "$work/body"
    parts=''
    for pair in "$@"; do
        part=${pair%%=*}
        how_ended=${pair#*=}
        is_part "$part" || usage
        case $how_ended in success | failure | cancelled | skipped | abandoned) ;; *) usage ;; esac
        parts="$parts $part"
        if [ ! -f "$dir/$part.result" ] && [ "$how_ended" != skipped ]; then
            failures=$((failures + 1))
            {
                echo "### \`$part\`"
                echo
                echo "- **Did not report.** The job that checks it ended as \`$how_ended\` before it wrote a result: its log says why."
                echo
            } >> "$work/body"
        fi
    done
    for file in "$dir"/*.result; do
        [ -f "$file" ] || continue
        part=${file##*/}
        part=${part%.result}
        is_part "$part" || continue
        case " $parts " in *" $part "*) ;; *) parts="$parts $part" ;; esac
        count=$(grep -c '^failed	' "$file" || true)
        [ "$count" -gt 0 ] || continue
        failures=$((failures + count))
        {
            echo "### \`$part\`"
            echo
            # What this script wrote, and names it held to their form: one line each.
            grep '^failed	' "$file" | cut -f 2- | tr -c "A-Za-z0-9 .,:;()/_=+@'\\n-" '?' | cut -c1-400 | sed 's/^/- /'
            echo
            if [ -s "$dir/$part.log" ]; then
                echo "What the commands that failed said, the last lines:"
                echo
                fenced 60 < "$dir/$part.log"
                echo
            fi
        } >> "$work/body"
    done

    open=$(gh issue list --state open --label "$LABEL" --limit 100 --json number,title \
        --jq "sort_by(-.number) | .[] | select(.title == \"$title\") | .number") || cannot "gh issue list failed"
    kept=''
    for number in $open; do
        case $number in *[!0-9]* | '') cannot "gh issue list gave '$number' for a number" ;; esac
        if [ -z "$kept" ]; then kept=$number; continue; fi
        act issue close "$number" --reason "not planned" --comment "Replaced by #$kept."
    done
    if [ "$failures" -eq 0 ]; then
        if [ -n "$kept" ]; then
            act issue close "$kept" --reason completed --comment "Verified again on $(today), and nothing failed:$parts.${VERIFY_RUN_URL:+ $VERIFY_RUN_URL}"
            echo "closed #$kept: the release $tag passes"
        else
            echo "nothing to do: the release $tag passes ($(echo "$parts" | sed 's/^ //')), and no issue is open"
        fi
        return 0
    fi
    {
        echo "The release [\`$tag\`](https://github.com/$GH_REPO/releases/tag/$tag) was looked at as somebody who installs it would, and $failures things are not as they should be. The release stays as it is: nothing was changed, and a tag is never moved."
        echo
        cat "$work/body"
        echo "### What to do"
        echo
        echo "- A job of the release workflow that failed or got no runner: run its failed jobs again (\`gh run rerun RUN --failed --repo $GH_REPO\`), then this check (\`gh workflow run verify-release.yml --repo $GH_REPO -f tag=$tag\`). It rewrites this issue, and closes it when nothing fails."
        echo "- The tap: \`scripts/brew-formula.sh $tag > Formula/baws.rb\` in a clone of \`$TAP\`, as docs/project/contributing.md, \"Releasing\", has it."
        echo "- A file that is not what it should be cannot be mended under the same tag: the way out is the next version."
        echo
        echo '---'
        echo
        if [ -n "${VERIFY_RUN_URL:-}" ]; then where=" in [this run]($VERIFY_RUN_URL)"; else where=''; fi
        echo "Written by \`scripts/verify-release.sh\`$where on $(today). To see the same on a clone: \`GH_REPO=$GH_REPO scripts/verify-release.sh $tag files tap install\`."
    } > "$work/issue.md"
    [ "$(wc -c < "$work/issue.md")" -le 65000 ] || cannot "the text of the issue is longer than an issue takes"
    if [ -n "$kept" ]; then
        act issue edit "$kept" --title "$title" --body-file "$work/issue.md"
        echo "rewrote #$kept: $title"
    else
        found=$(gh label list --search "$LABEL" --json name --jq ".[] | select(.name == \"$LABEL\") | .name") || cannot "gh label list failed"
        if [ -z "$found" ]; then act label create "$LABEL" --color "$LABEL_COLOR" --description "$LABEL_SAYS"; fi
        act issue create --title "$title" --label "$LABEL" --body-file "$work/issue.md"
        echo "opened: $title"
    fi
    if [ "$how" = print ]; then
        echo
        cat "$work/issue.md"
    fi
}

# ---- --self-test: the script against stand-ins.
self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/verify-release-test.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM
    fail() { echo "$me --self-test: $*" >&2; exit 1; }
    T=v9.8.7
    commit=0123456789abcdef0123456789abcdef01234567

    # A `gh` that serves the release in GH_RELEASE (a directory of its files; `draft` in it
    # makes it one), says of every file but those GH_UNSIGNED names that it is attested,
    # answers `issue list` and `label list` from files, and writes down what it was asked.
    mkdir "$dir/bin"
    cat > "$dir/bin/gh" << 'GH'
#!/bin/sh
echo "$*" >> "$GH_LOG"
case "$1 $2" in
    "api repos/o/r/releases/tags/v9.8.7")
        [ -d "$GH_RELEASE" ] || { echo "HTTP 404: Not Found" >&2; exit 1; }
        if [ -f "$GH_RELEASE/draft" ]; then echo true; else echo false; fi
        ls "$GH_RELEASE" | grep -v -x draft | awk '{ print 100 + NR, $0 }'
        ;;
    "api -H")
        number=${4##*/}
        file=$(ls "$GH_RELEASE" | grep -v -x draft | awk -v n="$number" '100 + NR == n')
        [ -n "$file" ] && [ "$3" = "Accept: application/octet-stream" ] || { echo "HTTP 404: Not Found" >&2; exit 1; }
        cat "$GH_RELEASE/$file"
        ;;
    "api repos/o/r/commits/"*) echo "${GH_COMMIT-0123456789abcdef0123456789abcdef01234567}" ;;
    "attestation verify")
        case " ${GH_UNSIGNED:-} " in *" ${3##*/} "*) echo "Error: no attestations found for ${3##*/}" >&2; exit 1 ;; esac
        case "$*" in
            *"--repo o/r --signer-workflow o/r/.github/workflows/release-crt.yml --source-ref refs/tags/v9.8.7 --source-digest 0123456789abcdef0123456789abcdef01234567 --deny-self-hosted-runners") ;;
            *) echo "the stand-in was not asked the full question: $*" >&2; exit 1 ;;
        esac
        ;;
    "issue list") cat "$GH_OPEN" ;;
    "label list") cat "$GH_LABELS" ;;
    "issue create" | "issue edit" | "issue close" | "label create") ;;
    *) echo "gh: not what the stand-in knows: $*" >&2; exit 1 ;;
esac
GH
    # A bootstrap that installs a `baws` which says the version in BAWS_SAYS, and a `brew`.
    cat > "$dir/installer" << 'SH'
#!/bin/sh
[ "$1 $2" = "--version v9.8.7" ] || { echo "install-baws.sh: asked for '$*'" >&2; exit 2; }
[ -z "${INSTALL_FAILS:-}" ] || { echo "install-baws.sh: baws-v9.8.7-linux-x86_64 is not the file that was expected." >&2; exit 1; }
mkdir -p "$BAWS_INSTALL_DIR"
printf '#!/bin/sh\necho "baws %s"\necho "blood 0.0.25"\n' "${BAWS_SAYS:-9.8.7}" > "$BAWS_INSTALL_DIR/baws"
chmod 755 "$BAWS_INSTALL_DIR/baws"
SH
    cat > "$dir/bin/brew" << 'SH'
#!/bin/sh
case $1 in
    install)
        [ "$2" = guizmaii-opensource/tap/baws ] || exit 1
        [ -z "${BREW_FAILS:-}" ] || { echo "Error: SHA256 mismatch" >&2; exit 1; }
        mkdir -p "$BREW_PREFIX/bin"
        printf '#!/bin/sh\necho "baws %s"\n' "${BAWS_SAYS:-9.8.7}" > "$BREW_PREFIX/bin/baws"
        chmod 755 "$BREW_PREFIX/bin/baws"
        ;;
    --prefix) echo "$BREW_PREFIX" ;;
esac
SH
    chmod 755 "$dir/bin/gh" "$dir/bin/brew"
    mkdir -p "$dir/tree/scripts"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\n[ "$1 $2" = "github:o/r v9.8.7" ] || exit 2\n[ -z "${CONSUMER_FAILS:-}" ] || { echo "error: no matching package"; exit 1; }\necho built\n' > "$dir/tree/scripts/check-consumer.sh"
    chmod 755 "$dir/tree/scripts/check-consumer.sh"

    # The release, its sums, and the formula of the tap as scripts/brew-formula.sh writes it.
    release() {
        rm -rf "$dir/release"
        mkdir "$dir/release"
        expected "$T" | grep -v -x SHA256SUMS > "$dir/names"
        while read -r file; do
            echo "the bytes of $file" > "$dir/release/$file"
            echo "$(sha256_of "$dir/release/$file")  $file" >> "$dir/release/SHA256SUMS"
        done < "$dir/names"
        BAWS_REPOSITORY=o/r "$root/scripts/brew-formula.sh" "$T" "$dir/release/SHA256SUMS" > "$dir/baws.rb" || fail "scripts/brew-formula.sh wrote no formula"
    }
    run() {
        status=0
        rm -rf "$dir/out"
        : > "$dir/asked"
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_RELEASE="$dir/release" GH_OPEN="$dir/open" GH_LABELS="$dir/labels" \
            GH_REPO=o/r GITHUB_ACTIONS='' VERIFY_TAP_FORMULA="$dir/baws.rb" VERIFY_INSTALLER="$dir/installer" \
            VERIFY_TREE="$dir/tree" BREW_PREFIX="$dir/brew" BREW="$dir/bin/brew" \
            "$root/scripts/verify-release.sh" "$@" > "$dir/said" 2> "$dir/err" || status=$?
    }
    all="files tap install brew consumer"
    # passes WHAT: the last run found nothing.
    passes() {
        [ "$status" -eq 0 ] || fail "$1: status $status: $(cat "$dir/said" "$dir/err")"
        if grep -q '^FAILED' "$dir/said"; then fail "$1: $(grep '^FAILED' "$dir/said")"; fi
        echo "ok: $1"
    }
    # finds WHAT WORDS: the last run failed, and said WORDS in a line that starts FAILED.
    finds() {
        [ "$status" -eq 1 ] || fail "$1: status $status, not 1: $(cat "$dir/said" "$dir/err")"
        grep '^FAILED' "$dir/said" | grep -q -F -e "$2" || fail "$1: not said: $2: $(cat "$dir/said")"
        echo "ok: $1 is found"
    }

    release
    # shellcheck disable=SC2086
    run "$T" --out "$dir/out" $all
    passes "a release that is whole passes every part"
    [ "$(grep -c '^ok' "$dir/said")" -eq 12 ] || fail "a whole release: not twelve things held: $(cat "$dir/said")"
    [ "$(grep -c 'attestation verify' "$dir/asked")" -eq 8 ] || fail "not eight files were asked about"
    for part in $all; do [ -s "$dir/out/$part.result" ] || fail "no result of $part was written"; done

    release; rm "$dir/release/baws-$T-windows-x86_64.exe"
    run "$T" files
    finds "a release without baws.exe" "does not carry: baws-$T-windows-x86_64.exe"
    release; echo x > "$dir/release/baws-$T-linux-riscv"
    run "$T" files
    finds "a release with a program that is not its own" "carries 1 files named baws-* or blood-aws-crt-* that are not its own"
    release; echo more >> "$dir/release/blood-aws-crt-$T-macos-arm64.tar.gz"
    run "$T" files
    finds "an archive that is not the one of the sums" "blood-aws-crt-$T-macos-arm64.tar.gz, as downloaded, is not the file SHA256SUMS lists"
    release; sed -e 1d "$dir/release/SHA256SUMS" > "$dir/s" && cp "$dir/s" "$dir/release/SHA256SUMS"
    run "$T" files
    finds "sums with seven lines" "SHA256SUMS has 7 lines"
    release; rm "$dir/release/SHA256SUMS"
    run "$T" files
    finds "a release without its sums" "there is no SHA256SUMS"
    release
    GH_UNSIGNED="baws-$T-macos-arm64" run "$T" --out "$dir/out" files
    finds "a file nobody attested" "gh attestation verify does not confirm that the release workflow built baws-$T-macos-arm64 from $T at $commit"
    grep -q -F 'no attestations found' "$dir/out/files.log" || fail "what gh said of the file was not kept"
    GH_COMMIT=main run "$T" files
    finds "a tag GitHub names no commit for" "did not say which commit the tag"
    release; : > "$dir/release/draft"
    run "$T" files
    finds "a draft" "is a draft, not published"
    rm -rf "$dir/release"
    run "$T" files
    finds "a tag without a release" "GitHub gave no release for the tag $T"

    release; sed -e 's/version "9\.8\.7"/version "9.8.6"/' "$dir/baws.rb" > "$dir/f" && cp "$dir/f" "$dir/baws.rb"
    run "$T" tap
    finds "a tap that has the formula of the release before" "names the version '9.8.6', not 9.8.7"
    release; awk '/sha256/ && !done { sub(/"[0-9a-f]+"/, "\"" sprintf("%064d", 0) "\""); done = 1 } { print }' "$dir/baws.rb" > "$dir/f" && cp "$dir/f" "$dir/baws.rb"
    run "$T" tap
    finds "a formula with another SHA-256 for a program" "does not give baws-$T-macos-arm64"
    release; grep -v "linux-arm64\"" "$dir/baws.rb" > "$dir/f" && cp "$dir/f" "$dir/baws.rb"
    run "$T" tap
    finds "a formula without one of the programs" "does not give baws-$T-linux-arm64"

    release
    INSTALL_FAILS=1 run "$T" --out "$dir/out" install
    finds "a bootstrap that refuses the program" "does not install baws"
    grep -q -F 'is not the file that was expected' "$dir/out/install.log" || fail "what the bootstrap said was not kept"
    BAWS_SAYS=9.8.6 run "$T" install
    finds "a baws of another version" "does not say 'baws 9.8.7' first"
    BREW_FAILS=1 run "$T" brew
    finds "a brew install that fails" "brew install guizmaii-opensource/tap/baws fails"
    BAWS_SAYS=9.8.6 run "$T" brew
    finds "a baws of another version from Homebrew" "the baws Homebrew installed does not say 'baws 9.8.7'"
    CONSUMER_FAILS=1 run "$T" consumer
    finds "a tag a project cannot depend on" "does not build"

    # A pre-release: the tap and Homebrew are skipped, and the version is the one it is to be.
    run v9.8.7-rc.1 tap brew
    [ "$status" -eq 0 ] || fail "a pre-release: status $status"
    [ "$(grep -c '^skipped: the tap does not follow a pre-release' "$dir/said")" -eq 2 ] || fail "a pre-release was not skipped twice: $(cat "$dir/said")"
    echo "ok: the tap is not asked about a pre-release"
    for bad in 9.8.7 v9.8 latest 'v9.8.7;id' 'v9.8.7 x' ''; do
        run "$bad" files
        [ "$status" -eq 2 ] || fail "'$bad' for a tag: status $status, not 2"
    done
    run "$T" files nothing
    [ "$status" -eq 2 ] || fail "a part that is none: status $status, not 2"
    echo "ok: what is no tag, and what is no part, is refused"

    # The issue.
    echo "$LABEL" > "$dir/labels"
    : > "$dir/open"
    release
    # shellcheck disable=SC2086
    run "$T" --out "$dir/out" $all
    cp -R "$dir/out" "$dir/good"
    run --issue "$T" "$dir/good" files=success tap=success install=success brew=success consumer=success
    [ "$status" -eq 0 ] || fail "--issue for a release that passes: status $status: $(cat "$dir/err")"
    grep -q -F 'nothing to do' "$dir/said" || fail "--issue for a release that passes: $(cat "$dir/said")"
    if grep -q -e '^issue create' -e '^issue edit' -e '^issue close' "$dir/asked"; then fail "an issue was written for a release that passes"; fi
    echo 12 > "$dir/open"
    run --issue "$T" "$dir/good" files=success
    grep -q -x 'issue close 12 --reason completed --comment Verified again on .*' "$dir/asked" || fail "the open issue was not closed: $(cat "$dir/asked")"
    echo "ok: a release that passes opens no issue, and closes the one that is open"

    # A release whose file says something that is no text for an issue.
    rm "$dir/release/baws-$T-linux-arm64"
    GH_UNSIGNED="baws-$T-macos-arm64" run "$T" --out "$dir/out" files
    cp -R "$dir/out" "$dir/bad"
    cp "$dir/good/tap.result" "$dir/bad/"
    # shellcheck disable=SC2016
    printf '%s\n' 'Error: `rm -rf` <img src=x> [link](http://example.invalid) @someone' > "$dir/bad/files.log"
    : > "$dir/open"
    : > "$dir/labels"
    run --issue "$T" "$dir/bad" files=failure tap=success brew=cancelled consumer=skipped
    [ "$status" -eq 0 ] || fail "--issue for a release that fails: status $status: $(cat "$dir/err")"
    grep -q -x "label create release --color $LABEL_COLOR --description .*" "$dir/asked" || fail "the label was not made"
    grep -q -x "issue create --title Release $T: verification failed --label release --body-file .*" "$dir/asked" || fail "the issue was not opened: $(cat "$dir/asked")"
    echo 12 > "$dir/open"
    echo "$LABEL" > "$dir/labels"
    run --issue "$T" "$dir/bad" files=failure
    grep -q -x "issue edit 12 --title Release $T: verification failed --body-file .*" "$dir/asked" || fail "the open issue was not rewritten"
    printf '12\n9\n' > "$dir/open"
    run --print "$T" "$dir/bad" files=failure tap=success brew=cancelled consumer=skipped
    [ "$status" -eq 0 ] || fail "--print: status $status: $(cat "$dir/err")"
    if grep -q -e '^issue create' -e '^issue edit' -e '^issue close' -e '^label create' "$dir/asked"; then fail "--print wrote"; fi
    grep -q -F "would run: gh issue close 9 --reason 'not planned'" "$dir/said" || fail "--print did not close the older issue"
    grep -q -F "does not carry: baws-$T-linux-arm64" "$dir/said" || fail "the issue does not name the missing file"
    grep -q -F "gh attestation verify does not confirm that the release workflow built baws-$T-macos-arm64" "$dir/said" || fail "the issue does not name the file nobody attested"
    # shellcheck disable=SC2016
    grep -q -F '**Did not report.** The job that checks it ended as `cancelled`' "$dir/said" || fail "a part that did not report is not in the issue"
    [ "$(grep -c 'Did not report' "$dir/said")" -eq 1 ] || fail "a part that passed, or was skipped, is said not to have reported"
    # What the command said is in a code block, with nothing in it that markdown reads.
    grep -q -x -F "Error: 'rm -rf' <img src=x> [link](http://example.invalid) @someone" "$dir/said" || fail "what a command said is not in the issue as text: $(cat "$dir/said")"
    awk '/^```text$/ { inside = 1; next } /^```$/ { inside = 0 } /img src/ && !inside { exit 1 }' "$dir/said" || fail "what a command said is outside a code block"
    echo "ok: a release that fails has one issue, opened or rewritten, and what a command said is in a code block"

    echo "$me --self-test: passed"
}

case ${1:-} in
    --self-test) [ "$#" -eq 1 ] || usage; self_test ;;
    --issue | --print)
        [ "$#" -ge 3 ] || usage
        how=run
        [ "$1" = --issue ] || how=print
        shift
        issue_of "$how" "$@"
        ;;
    '' | -*) usage ;;
    *) [ "$#" -ge 2 ] || usage; verify "$@" ;;
esac
