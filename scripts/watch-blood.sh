#!/bin/sh
# Says whether Blood (https://github.com/anomalyco/blood) has released a version newer than
# the one this repository pins (`toolchain:` in workspace.blood), makes the mechanical part
# of the move to it, and keeps one pull request that carries that part.
# .github/workflows/blood.yml runs it once a day.
#
#   scripts/watch-blood.sh [--try] [--out DIR]
#       Asks GitHub for the tags of Blood. A release is a tag `vX.Y.Z`; any other tag is not
#       looked at (scripts/watch-lib.sh). When no release is newer than the pinned one, says
#       so and ends. Otherwise prints the title and the text of the pull request.
#       With --try it also fetches the newest release and makes the move in a scratch copy
#       of the checkout, on Linux and macOS: see "The move". It changes nothing in the
#       checkout.
#   scripts/watch-blood.sh --apply
#       Makes the move in this checkout, with the newest release fetched into a scratch
#       directory. It commits nothing, and installs nothing: `blood` of the machine is as
#       it was.
#   scripts/watch-blood.sh --pr DIR
#       Makes the pull requests of the repository say what DIR says (the --out of a run
#       with --try): see "The pull request" in scripts/watch-pr-lib.sh. Needs `gh`,
#       GH_TOKEN, GH_REPO, and a checkout that may push. Run with --print in place of --pr,
#       it prints what it would push and the `gh` commands that write, runs only those
#       that read, and leaves the checkout as it is.
#   scripts/watch-blood.sh --self-test
#       Runs the reading of tags, the move and the pull request on tags, a `blood`, a
#       repository and a `gh` it writes itself: no network and no Blood.
#
# BLOOD_WATCH_PINNED stands for the pinned version and BLOOD_WATCH_REPO for Blood's
# repository, to see what the script says of another pin or of a repository that does not
# answer. BLOOD_WATCH_RUN_URL is linked in the text.
#
# The move (--try, --apply). The archive of the newest release for this system and the
# SHA256SUMS.txt of the same release are fetched, the archive is held against its line
# there and unpacked into a scratch directory, with a scratch HOME. Then, in a copy of the
# files of the checkout (--try) or in the checkout (--apply), with that toolchain:
#
#   .github/actions/setup/blood-toolchain.sha256   the sums of the four archives, from
#       SHA256SUMS.txt of the release, and of the two installers, computed here over what
#       raw.githubusercontent.com serves at the tag. CI holds every archive and installer
#       against these.
#   .github/actions/setup/blood-earlier.sha256     gains the sum of the old archive for
#       Linux, for the releases of api/generator-compat.txt that were written for it
#   telemetry/package.lock                         `scripts/telemetry.sh pkg update`, then
#       `pkg fetch`: Blood's own packages at the tag of the new release. Before the rules:
#       since 0.0.27, `blood rewrite` refuses a workspace whose lock file is behind ("the
#       ref pin ... run blood pkg update"), and one whose packages are not fetched.
#   `blood rewrite --to NEW --from OLD --apply`    Blood's own migration rules, in the
#       telemetry workspace and then at the root. What they change is whatever they change.
#   workspace.blood, telemetry/workspace.blood     the pin, where the rules did not raise it
#   baws/main.blood                                `BLOOD`, the version `baws` is written for
#   README.md                                      the badge and the three install lines
#
# The lock file comes first, and the two rewrites after it, while both workspaces still pin
# the old Blood: scripts/telemetry.sh runs nothing once the two pins differ, and the rules
# raise the pin of the workspace they run in.
#
# What the move does not write: a manifest. When the new Blood refuses the manifest of a
# workspace (0.0.27 wanted a `source` in every `Grant`, and no grant on the way to a direct
# dependency), no `blood` command runs there, the lock file and the rules among them. The
# text then says that the rules could not run, in which workspace, and the lines in which
# Blood says why; a person changes the manifest and runs --apply again, or the three
# commands by hand.
#
# and, with --try, `blood check` runs. A step that fails (a rule that cannot be applied, a
# package that cannot be fetched, a type check that refuses the code) is a finding: the text
# says it, with the end of what was printed, and the rest of the move is made. Nothing of
# the new Blood is pinned by this repository, which is the point: so --try belongs in a job
# that may write nothing. When the release has no archive to fetch yet, there is no move,
# and the state is `waiting`.
#
# What a move does not do, and the text lists for a person: the sentences of the pages that
# say what one version of Blood does ("Moving your project to Blood ...", "What Blood ...
# changed"), and the notes of the release that carries the move.
#
# DIR (--out; a temporary directory that is removed, without it) then holds:
#
#   state      `current` (no release is newer than the pin), `moved`, or `waiting`
#   versions   for `moved`: the pinned version, a space, the newest
#   title      for `moved`: Blood: <pinned> → <latest>
#   body.md    for `moved`: the text of the pull request
#   summary    one line, for a log
#   try        `passed`, `failed` or `not tried`: the type check
#   try.log    with --try: what the type check printed
#   move/files, move/tree/...   with --try: the paths the move changed, and those files
#   move/rewrite, move/lock     `ok`, `failed` or `nothing`; move/*.log: what was printed
#   move/rewrite.where          where the rules could not run, a line each: `the telemetry
#       workspace`, `the workspace at the root`
#
# --pr takes from DIR the two versions and the files of move/tree, and holds each first:
# versions are digits and dots; a path is one git tracks in the checkout, of a kind the
# move may change (`pr_allowed` below: Blood sources, the two files of sums, the README,
# the lock file; never a script or a workflow), no link, of a bounded size; the files of
# sums have the shape of sums of that release. It runs nothing DIR holds. The text of the
# pull request has what `blood` printed inside code blocks only.
#
# Status: 0 it could say what it found, whatever that is (a newer Blood that refuses this
# repository is a finding); 1 the self-test failed; 2 usage, or it could not look or could
# not write: GitHub did not answer, workspace.blood pins no toolchain, DIR is not what a run
# wrote for this checkout, `git` or `gh` refused.
set -eu

me=watch-blood.sh
PREFIX='Blood:'
BRANCH=deps/blood
PR_STARTS='ci.yml website.yml'
PR_CURRENT='Blood has no release newer than the pinned one any more'
SUMS=.github/actions/setup/blood-toolchain.sha256
EARLIER=.github/actions/setup/blood-earlier.sha256

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"
# shellcheck source=scripts/watch-pr-lib.sh
. "$root/scripts/watch-pr-lib.sh"

REPO=${BLOOD_WATCH_REPO:-https://github.com/anomalyco/blood}
SITE=https://github.com/anomalyco/blood
RAW=https://raw.githubusercontent.com/anomalyco/blood
OURS=https://github.com/guizmaii-opensource/blood-aws/blob/main

usage() {
    {
        echo "usage: scripts/watch-blood.sh [--try] [--out DIR]"
        echo "       scripts/watch-blood.sh --apply"
        echo "       scripts/watch-blood.sh --pr DIR | --print DIR"
        echo "       scripts/watch-blood.sh --self-test"
    } >&2
    exit 2
}

sha256() {
    if command -v sha256sum > /dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1
}

dots() {
    printf '%s' "$1" | sed 's/\./\\./g'
}

pin_of() {
    sed -n 's/.*toolchain: *"\([0-9][0-9.]*\)".*/\1/p' "$1/workspace.blood"
}

# newer OLD NEW: status 0 when the version NEW is a later release than OLD.
newer() {
    printf '0000000000000000000000000000000000000000\trefs/tags/v%s\n' "$2" | release_tags | after "v$1" | grep -q .
}

# ---- fetch NEW: the toolchain of the release into $work/home, and the six sums of the
# release into $work/sums. Status 1, with the reason in $why, when it cannot be.
fetch() {
    new=$1
    case "$(uname -sm)" in
        "Linux x86_64") host=linux-x86_64 ;;
        "Linux aarch64") host=linux-arm64 ;;
        "Darwin arm64") host=macos-arm64 ;;
        *)
            why="Blood publishes no toolchain for this system"
            return 1
            ;;
    esac
    archive=blood-$new-$host.tar.gz
    mkdir -p "$work/fetched" "$work/home/.blood/toolchains/v$new"
    for file in SHA256SUMS.txt "$archive"; do
        if ! curl -fsSL --retry 3 --retry-all-errors --connect-timeout 30 -o "$work/fetched/$file" \
            "$SITE/releases/download/v$new/$file" 2> "$work/fetch.log"; then
            why="the release v$new has no $file to fetch yet, or GitHub did not answer"
            return 1
        fi
    done
    : > "$work/sums"
    for name in "blood-$new-linux-x86_64.tar.gz" "blood-$new-linux-arm64.tar.gz" "blood-$new-macos-arm64.tar.gz" "blood-$new-windows-x86_64.zip"; do
        if ! sum=$(awk -v name="$name" '$2 == name && $1 ~ /^[0-9a-f]+$/ && length($1) == 64 { print $1; n++ } END { if (n != 1) exit 1 }' \
            "$work/fetched/SHA256SUMS.txt"); then
            why="SHA256SUMS.txt of v$new has no line, or more than one, for $name"
            return 1
        fi
        echo "$sum  $name" >> "$work/sums"
    done
    for file in install.sh install.ps1; do
        if ! curl -fsSL --retry 3 --retry-all-errors --connect-timeout 30 -o "$work/fetched/$file" \
            "$RAW/v$new/tools/install/$file" 2> "$work/fetch.log"; then
            why="Blood has no tools/install/$file at the tag v$new, or GitHub did not answer"
            return 1
        fi
        echo "$(sha256 "$work/fetched/$file")  blood-$new-$file" >> "$work/sums"
    done
    want=$(awk -v name="$archive" '$2 == name { print $1 }' "$work/sums")
    if [ "$(sha256 "$work/fetched/$archive")" != "$want" ]; then
        why="$archive is not the file SHA256SUMS.txt of its release names: nothing of it was unpacked"
        return 1
    fi
    if ! tar -xzf "$work/fetched/$archive" -C "$work/home/.blood/toolchains/v$new" 2> "$work/fetch.log"; then
        why="$archive could not be unpacked"
        return 1
    fi
    if [ ! -x "$work/home/.blood/toolchains/v$new/blood" ]; then
        why="$archive holds no blood"
        return 1
    fi
    BLOOD_NEW=$work/home/.blood/toolchains/v$new
}

# with_new NEW COMMAND...: the command with the fetched toolchain and the scratch HOME.
with_new() {
    wn=$1
    shift
    HOME="$work/home" BLOOD_TOOLCHAIN="$wn" PATH="$BLOOD_NEW:$PATH" "$@"
}

# ---- move TREE OLD NEW NOTES: makes the move in TREE, a Git work tree, from $work/sums and
# with the toolchain of `fetch`. NOTES is a directory that gets `rewrite` and `lock` (`ok`,
# `failed`, `nothing`) and what was printed.
move() {
    tree=$1
    old=$2
    new=$3
    notes=$4
    old_re=$(dots "$old")
    mkdir -p "$notes"
    [ -s "$work/sums" ] || cannot "no sums of Blood $new were fetched"
    [ -f "$tree/$SUMS" ] || cannot "no $SUMS"
    # The sum of the old archive for Linux stays, once, for the generators written for it.
    kept=$(grep -F "  blood-$old-linux-x86_64.tar.gz" "$tree/$SUMS" || true)
    if [ -n "$kept" ] && ! grep -qxF -- "$kept" "$tree/$EARLIER" 2> /dev/null; then
        printf '%s\n' "$kept" >> "$tree/$EARLIER"
    fi
    cat "$work/sums" > "$tree/$SUMS"
    # Blood's own packages, at the tag of the new release. First: the rules below run on
    # no workspace whose lock file is behind or whose packages are not fetched, and
    # scripts/telemetry.sh runs nothing once the rules raised one pin of the two.
    status=0
    {
        echo "\$ scripts/telemetry.sh pkg update"
        (cd "$tree" && with_new "$new" sh scripts/telemetry.sh pkg update) || status=$?
        echo "\$ scripts/telemetry.sh pkg fetch"
        (cd "$tree" && with_new "$new" sh scripts/telemetry.sh pkg fetch) || status=$?
    } > "$notes/lock.log" 2>&1
    if [ "$status" -eq 0 ]; then echo ok > "$notes/lock"; else echo failed > "$notes/lock"; fi
    # Blood's own rules: the telemetry workspace first, while both workspaces still pin the
    # same Blood, which scripts/telemetry.sh asks for. Where they could not run is kept.
    echo nothing > "$notes/rewrite"
    : > "$notes/rewrite.where"
    status=0
    {
        echo "\$ scripts/telemetry.sh rewrite --to $new --from $old --apply --allow-dirty"
        (cd "$tree" && with_new "$new" sh scripts/telemetry.sh rewrite --to "$new" --from "$old" --apply --allow-dirty) || {
            status=$?
            echo 'the telemetry workspace' >> "$notes/rewrite.where"
        }
        echo "\$ blood rewrite --to $new --from $old --apply --allow-dirty"
        (cd "$tree" && with_new "$new" blood rewrite --to "$new" --from "$old" --apply --allow-dirty) || {
            status=$?
            echo 'the workspace at the root' >> "$notes/rewrite.where"
        }
    } > "$notes/rewrite.log" 2>&1
    if [ "$status" -ne 0 ]; then echo failed > "$notes/rewrite"; fi
    # The pin, where the rules left it; the two workspaces have one Blood.
    for file in workspace.blood telemetry/workspace.blood; do
        sed "s/\(toolchain: *\"\)$old_re\"/\1$new\"/" "$tree/$file" > "$work/edited"
        cat "$work/edited" > "$tree/$file"
        grep -q "toolchain: *\"$(dots "$new")\"" "$tree/$file" || cannot "could not raise the pin of $file"
    done
    if [ "$(cat "$notes/rewrite")" != failed ]; then
        git -C "$tree" status --porcelain > "$work/after" 2> /dev/null || true
        # More than the two pins and the sums, and the rules changed a source.
        if grep -v -e ' workspace\.blood$' -e ' telemetry/workspace\.blood$' -e " $SUMS\$" -e " $EARLIER\$" \
            -e ' telemetry/package\.lock$' "$work/after" |
            grep -q .; then echo ok > "$notes/rewrite"; fi
    fi
    sed "s/^\(priv const BLOOD: str = \"\)$old_re\"/\1$new\"/" "$tree/baws/main.blood" > "$work/edited"
    cat "$work/edited" > "$tree/baws/main.blood"
    grep -qxF "priv const BLOOD: str = \"$new\"" "$tree/baws/main.blood" || cannot "could not write BLOOD of baws/main.blood"
    # The lines of the README that are a version and nothing else. Its sentences are a person's.
    sed -e "s/Blood-$old_re-\([0-9a-f]*\)\" alt=\"Blood $old_re\"/Blood-$new-\1\" alt=\"Blood $new\"/" \
        -e "s/^# 1\. Blood $old_re\$/# 1. Blood $new/" \
        -e "s/^sh install\.sh --version $old_re\$/sh install.sh --version $new/" \
        -e "s/blood toolchain use $old_re\$/blood toolchain use $new/" "$tree/README.md" > "$work/edited"
    cat "$work/edited" > "$tree/README.md"
}

# ---- try NEW: fills $out/try, $out/try.log and $out/move. Uses $work and $pinned.
try() {
    new=$1
    not() {
        echo "$*" > "$out/try.why"
        echo "$me: the newer Blood was not tried: $*" >&2
    }
    why=''
    if ! fetch "$new"; then
        not "$why"
        return 0
    fi
    mkdir -p "$work/tree"
    if ! (cd "$root" && git ls-files -z --cached --others --exclude-standard > "$work/files"); then
        not "$root is no Git checkout"
        return 0
    fi
    if ! (cd "$root" && tar --null -T "$work/files" -cf -) | (cd "$work/tree" && tar -xf -); then
        not "could not copy the checkout"
        return 0
    fi
    # A repository of its own, to say afterwards what the move changed.
    if ! (cd "$work/tree" && git init -q -b main . && git add -A &&
        git -c user.name=copy -c user.email=copy@example.invalid commit -q -m "the checkout") > /dev/null 2>&1; then
        not "could not make a repository of the copy"
        return 0
    fi
    mkdir -p "$out/move/tree"
    move "$work/tree" "$pinned" "$new" "$out/move"
    limit=''
    if command -v timeout > /dev/null 2>&1; then limit='timeout 1200'; fi
    status=0
    # The words of $limit are two words.
    # shellcheck disable=SC2086
    (cd "$work/tree" && with_new "$new" $limit blood check) > "$out/try.log" 2>&1 || status=$?
    echo "$me: blood check ended with status $status" >> "$out/try.log"
    if [ "$status" -eq 0 ]; then echo passed > "$out/try"; else echo failed > "$out/try"; fi
    # What the move changed: the files, and a file it made or took away is said and left.
    git -C "$work/tree" status --porcelain --untracked-files=all > "$work/status"
    : > "$out/move/files"
    : > "$out/move/others"
    while IFS= read -r line; do
        path=${line#???}
        case $line in
            ' M '*)
                if pr_allowed "$path" && [ -f "$work/tree/$path" ] && [ ! -L "$work/tree/$path" ]; then
                    mkdir -p "$out/move/tree/$(dirname "$path")"
                    cp "$work/tree/$path" "$out/move/tree/$path"
                    echo "$path" >> "$out/move/files"
                else
                    echo "$line" >> "$out/move/others"
                fi
                ;;
            *) echo "$line" >> "$out/move/others" ;;
        esac
    done < "$work/status"
    (cd "$work/tree" && git diff --stat -- . ":!$SUMS" ":!$EARLIER" ':!telemetry/package.lock' | tail -n 60) > "$out/move/stat" 2> /dev/null || true
    # The files that still name the old version, in the tree as the move left it.
    { git -C "$work/tree" grep -c -F -e "$pinned" -- . ':!docs/package-lock.json' ':!aws/*/types.blood' ':!aws/*/enums.blood' \
        ":!$EARLIER" ':!docs/data/crt-history.json' 2> /dev/null || true; } > "$out/move/names"
}

# ---- text PINNED LATEST NEWER: NEWER is the file of the newer releases (release_tags).
text() {
    old=$1
    new=$2
    tried=$(cat "$out/try")
    note() { if [ -f "$out/move/$1" ]; then cat "$out/move/$1"; else echo none; fi; }
    {
        echo "Blood has released a version newer than the one this repository pins (\`toolchain:\` in \`workspace.blood\`). This is the mechanical part of the move to it: the pin, the sums, Blood's own migration rules and the lock file. The rest is a person's, and listed below."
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
                echo "**Yes**: \`blood check\` passed with Blood $new, in the copy of the checkout the move was made in. The tests, the linter, the generator and the other three systems were not run there: CI says those, on this branch."
                ;;
            failed)
                echo "**No**: \`blood check\` failed with Blood $new, in the copy of the checkout the move was made in. Blood is pre-alpha, and a new version of it can refuse code the last one took. This pull request carries the move all the same: the code that is refused is mended on this branch, or the pull request is closed. The end of what it printed:"
                echo
                fenced 40 < "$out/try.log"
                ;;
            *)
                if [ -s "$out/try.why" ]; then
                    echo "**Not tried**: $(cat "$out/try.why")."
                else
                    echo "**Not tried** in this run: \`scripts/watch-blood.sh --try\` tries it, and makes the move."
                fi
                ;;
        esac
        echo
        if [ -f "$out/move/files" ]; then
            echo '### What this pull request changes'
            echo
            echo "\`scripts/watch-blood.sh --try\` made the move in a copy of the checkout, with Blood $new fetched from its release and held against the \`SHA256SUMS.txt\` of that release, and writes the same on a clone with \`--apply\`:"
            echo
            echo "- **The sums**, \`$SUMS\`, which CI holds every archive and installer of Blood against. Those of the four archives are the lines of [\`SHA256SUMS.txt\`]($SITE/releases/download/v$new/SHA256SUMS.txt) of the release. Those of \`install.sh\` and \`install.ps1\` were computed by the job, over the files [as served at the tag]($RAW/v$new/tools/install/install.sh): no file of Blood's names them, so they say that the installers are the ones fetched on $(today), and not who wrote them. \`$EARLIER\` gains the sum of the archive of $old for Linux."
            case $(note rewrite) in
                ok)
                    echo "- **Blood's migration rules**, \`blood rewrite --to $new --from $old --apply\`, in the telemetry workspace and at the root, **changed sources**. They are part of the commit, and are read as any change is:"
                    echo
                    fenced 60 < "$out/move/stat"
                    ;;
                failed)
                    where=$(paste -s -d , "$out/move/rewrite.where" 2> /dev/null | sed 's/,/ and /')
                    echo "- **Blood's migration rules could not run** in ${where:-one of the two workspaces}: \`blood rewrite --to $new --from $old --apply\` ended with an error there, so nothing says what the rules would have changed in it. That is no finding about the code: it is what Blood does with a workspace it cannot load, one whose manifest it refuses or whose lock file it could not move. This job writes no manifest. Once what stops Blood is changed by hand on this branch, \`scripts/telemetry.sh pkg update\`, \`scripts/telemetry.sh rewrite --to $new --from $old --apply\` and the same \`blood rewrite\` at the root run the rules. What a workspace where they did run had rewritten is in the commit."
                    echo
                    # The lines in which Blood, or scripts/telemetry.sh, says what stopped it.
                    if grep -E '^(rewrite|pkg|error|telemetry\.sh):' "$out/move/rewrite.log" > "$out/move/rewrite.why" 2> /dev/null; then
                        echo "  Why, in Blood's words:"
                        echo
                        fenced 10 < "$out/move/rewrite.why"
                        echo
                    fi
                    echo "  The end of what it printed:"
                    echo
                    fenced 40 < "$out/move/rewrite.log"
                    ;;
                *)
                    echo "- **Blood's migration rules changed nothing** but the pin: \`blood rewrite --to $new --from $old --apply\`, in the telemetry workspace and at the root, found no source to rewrite."
                    ;;
            esac
            echo "- **The pin**: \`toolchain:\` in \`workspace.blood\` and \`telemetry/workspace.blood\`, \`BLOOD\` in \`baws/main.blood\`, which is the version \`baws\` says it is written for, and the badge and the three install lines of \`README.md\`."
            if [ "$(note lock)" = ok ]; then
                echo "- **\`telemetry/package.lock\`**, by \`scripts/telemetry.sh pkg update\`, before the rules ran: Blood's own packages at the tag \`v$new\`."
            else
                echo "- **\`telemetry/package.lock\` is not moved**: \`scripts/telemetry.sh pkg update\` or \`pkg fetch\` failed, so the job \"Telemetry workspace\" of CI fails until both are run on this branch, and Blood's rules do not run in a workspace whose lock file is behind. The end of what it printed:"
                echo
                fenced 20 < "$out/move/lock.log"
            fi
            if [ -s "$out/move/others" ]; then
                echo "- **Left out**: the move also made, removed or changed these in its copy, and none of them is a file this job may push. They are a person's to look at:"
                echo
                fenced 40 < "$out/move/others"
            fi
            echo
            echo "$(wc -l < "$out/move/files" | tr -d ' ') files in all. Nothing else is touched: no script, no workflow, no page of the website."
            echo
        fi
        echo '### Before this is merged'
        echo
        echo "A new Blood compiles every line of the library, so this is not merged on a green run alone:"
        echo
        echo "- [ ] **CI is green on this branch**, on the four systems: \`blood check\`, the tests, the linter, the generator, every generated client, the examples against AWS Emulator. A comment below links the run. Where it is red, the mending is committed to this branch, which the job then leaves alone."
        echo "- [ ] **The release notes and each \`UPGRADE.md\` above are read**, for what a version of Blood now does differently at run time: a type check does not say that."
        echo "- [ ] **The sentences that say what Blood $old does are tried again with $new.** The files below still name $old, most of them in a sentence about what that version does or refuses. Each stays, goes, or names $new."
        echo "- [ ] **The pages get their successors**: [Moving your project to Blood $old]($OURS/docs/guide/your-project.md) becomes the section for $new, \"What Blood $old changed\" in [\`docs/research.md\`]($OURS/docs/research.md) gets one for $new, [Upgrading]($OURS/docs/guide/upgrading.md) says what a program does, and the sentence of the README that says which Blood this is written against."
        echo "- [ ] **\`api/generator-compat.txt\`** is looked at: the releases listed there are built with the Blood they were written for, and \`$EARLIER\` has the sum of each such Blood. A line of it that no listed release needs goes."
        echo "- [ ] **The notes of the release that carries this say so.** [When Blood moves]($OURS/docs/project/compatibility.md#blood) says which kind of release that is; the version of the library, the roadmap and the table of \`docs/data/crt-history.json\` move with that release, not here."
        echo
        bot_pr_note
        echo
        echo "<details><summary>The files that name Blood $old after the move, with the number of lines that do</summary>"
        echo
        if [ -f "$out/move/names" ]; then
            fenced 400 < "$out/move/names"
        else
            { git -C "$root" grep -c -F -e "$old" -- . ':!docs/package-lock.json' ':!aws/*/types.blood' ':!aws/*/enums.blood' 2> /dev/null || true; } | fenced 400
        fi
        echo
        echo '</details>'
        echo
        echo '---'
        echo
        if [ -n "${BLOOD_WATCH_RUN_URL:-}" ]; then where=" in [this run]($BLOOD_WATCH_RUN_URL)"; else where=''; fi
        echo "Written by \`scripts/watch-blood.sh\`$where on $(today). It looks once a day, rewrites this text while the pin is behind, and closes the pull request when the pin is the newest release. To see the same on a clone: \`scripts/watch-blood.sh --try\`, and \`scripts/watch-blood.sh --apply\` for the move."
    } > "$out/body.md"
    echo "$PREFIX $old → $new" > "$out/title"
    echo "$old $new" > "$out/versions"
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
    text "$pinned" "$latest" "$work/newer"
    if [ "$try" = yes ] && [ ! -f "$out/move/files" ]; then
        # A release that is tagged and has no archive yet: tomorrow's run makes the move.
        echo waiting > "$out/state"
        echo "Blood $latest is newer than the pinned $pinned, and the move was not made: $(cat "$out/try.why")" > "$out/summary"
        if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::warning::$(cat "$out/summary")"; fi
        return 0
    fi
    echo moved > "$out/state"
    echo "$(cat "$out/title") (blood check with it: $(cat "$out/try"))" > "$out/summary"
}

# ---- What scripts/watch-pr-lib.sh asks for.

# The files a move may change: sources of Blood, the two files of sums, the README and the
# lock file of the telemetry workspace. Never a script, a workflow or an action.
pr_allowed() {
    case $1 in
        "$SUMS" | "$EARLIER" | README.md | telemetry/package.lock) return 0 ;;
        .* | */.* | scripts/* | docs/* | *..* | /*) return 1 ;;
        *.blood) return 0 ;;
        *) return 1 ;;
    esac
}

pr_check() {
    pc=$1
    held_file "$pc/versions" 40 "$pc/versions"
    pc_rest=''
    read -r pc_old pc_new pc_rest < "$pc/versions" || true
    if ! is_tag "v$pc_old" || ! is_tag "v$pc_new" || [ -n "$pc_rest" ]; then cannot "$pc/versions is not two versions"; fi
    [ "$(pin_of "$root")" = "$pc_old" ] || cannot "$pc moves Blood from $pc_old, and workspace.blood pins $(pin_of "$root")"
    newer "$pc_old" "$pc_new" || cannot "$pc moves Blood to $pc_new, which is not newer than $pc_old"
    [ -d "$pc/move/tree" ] || cannot "$pc holds no move: it is not the --out of a run with --try"
    held_file "$pc/move/files" 200000 "$pc/move/files"
    [ -s "$pc/move/files" ] || cannot "$pc/move/files names no file"
    # Nothing in the move but directories and files: no link, no pipe, no device.
    [ -z "$(find "$pc/move" ! -type f ! -type d | head -n 1)" ] || cannot "$pc/move holds something that is neither a file nor a directory"
    [ "$(wc -l < "$pc/move/files" | tr -d ' ')" -le 3000 ] || cannot "$pc/move/files names more than 3000 files"
    [ "$(find "$pc/move/tree" -type f | wc -l | tr -d ' ')" -eq "$(wc -l < "$pc/move/files" | tr -d ' ')" ] ||
        cannot "$pc/move/tree does not hold exactly the files $pc/move/files names"
    [ "$(sort "$pc/move/files" | uniq -d | wc -l | tr -d ' ')" -eq 0 ] || cannot "$pc/move/files names a file twice"
    pc_total=0
    while IFS= read -r path; do
        printf '%s\n' "$path" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)*$|^\.github/actions/setup/blood-(toolchain|earlier)\.sha256$' ||
            cannot "$pc/move/files has a line that is no path of this repository"
        pr_allowed "$path" || cannot "$pc/move names $path, which is not a file a move may change"
        git -C "$root" ls-files --error-unmatch -- "$path" > /dev/null 2>&1 || cannot "$pc/move names $path, which git does not track here"
        if [ -L "$root/$path" ] || [ ! -f "$root/$path" ]; then cannot "$path is no file of the checkout, or is a link"; fi
        held_file "$pc/move/tree/$path" 8388608 "$path of $pc/move/tree"
        pc_total=$((pc_total + $(wc -c < "$pc/move/tree/$path" | tr -d ' ')))
    done < "$pc/move/files"
    [ "$pc_total" -le 67108864 ] || cannot "$pc/move/tree is larger than 64 MiB"
    # The files that CI trusts have the shape of what they are.
    grep -qxF "$SUMS" "$pc/move/files" || cannot "$pc/move does not write $SUMS"
    grep -qxF workspace.blood "$pc/move/files" || cannot "$pc/move does not write workspace.blood"
    pc_re=$(dots "$pc_new")
    if [ "$(wc -l < "$pc/move/tree/$SUMS" | tr -d ' ')" -ne 6 ] ||
        [ "$(grep -Ec "^[0-9a-f]{64}  blood-$pc_re-(linux-x86_64\.tar\.gz|linux-arm64\.tar\.gz|macos-arm64\.tar\.gz|windows-x86_64\.zip|install\.sh|install\.ps1)\$" "$pc/move/tree/$SUMS")" -ne 6 ] ||
        [ "$(cut -d ' ' -f 3 "$pc/move/tree/$SUMS" | sort -u | wc -l | tr -d ' ')" -ne 6 ]; then
        cannot "$SUMS of $pc/move is not the six sums of Blood $pc_new"
    fi
    if grep -qxF "$EARLIER" "$pc/move/files" &&
        grep -Evq '^[0-9a-f]{64}  blood-[0-9]{1,9}(\.[0-9]{1,9}){1,3}-linux-x86_64\.tar\.gz$' "$pc/move/tree/$EARLIER"; then
        cannot "$EARLIER of $pc/move has a line that is no sum of an archive of Blood"
    fi
    [ "$(pin_of "$pc/move/tree")" = "$pc_new" ] || cannot "workspace.blood of $pc/move does not pin Blood $pc_new"
    title="$PREFIX $pc_old → $pc_new"
}

pr_move() {
    while IFS= read -r path; do
        # cat, and not cp: the file keeps its mode, and is written through no link.
        cat "$1/move/tree/$path" > "$root/$path" || cannot "could not write $path"
    done < "$1/move/files"
}

pr_message() {
    read -r pm_old pm_new < "$1/versions"
    echo "Blood $pm_old -> $pm_new: the sums, Blood's migration rules, the pin and the lock file,"
    echo "in $(wc -l < "$1/move/files" | tr -d ' ') files."
    echo
    echo "Written by scripts/watch-blood.sh --try, in a copy of the checkout."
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
    quiet() { "$@" > /dev/null 2>&1; }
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
    check "the title" "$out/title" "Blood: 0.0.10 → 0.0.26"
    check "the text" "$out/body.md" "compare/v0.0.10...v0.0.26" "- [0.0.25](" "- [0.0.26](" '**Not tried** in this run'
    if grep -q -e '- \[0\.0\.9\]' -e '0\.1\.0' -e '0\.0\.27' "$out/body.md"; then
        echo "self-test: the text names a release that is not newer, or a tag that is no release" >&2
        failed=1
    fi

    # The move, in a repository that has what it reads and writes, with a `blood` that
    # rewrites one source and writes the lock file: no network, no Blood.
    tree=$dir/tree
    quiet git init --bare -b main "$dir/origin.git"
    quiet git init -b main "$tree"
    mkdir -p "$tree/scripts" "$tree/baws" "$tree/telemetry" "$tree/.github/actions/setup" "$tree/.github/workflows" "$tree/aws"
    cp "$root/scripts/watch-blood.sh" "$root/scripts/watch-lib.sh" "$root/scripts/watch-pr-lib.sh" "$tree/scripts/"
    # As the real one, it runs nothing once the two workspaces pin two Bloods.
    cat > "$tree/scripts/telemetry.sh" << 'EOF'
#!/bin/sh
cd "$(dirname "$0")/../telemetry" || exit 1
pin() { sed -n 's/.*toolchain: *"\([0-9][0-9.]*\)".*/\1/p' "$1"; }
if [ "$(pin ../workspace.blood)" != "$(pin workspace.blood)" ]; then
    echo "telemetry.sh: workspace.blood pins Blood $(pin ../workspace.blood) and telemetry/workspace.blood pins Blood $(pin workspace.blood)" >&2
    exit 1
fi
exec blood "$@"
EOF
    echo 'Workspace { members: ["aws"], toolchain: "0.0.10" }' > "$tree/workspace.blood"
    printf 'Workspace {\n    members: ["otel"]\n    toolchain: "0.0.10"\n}\n' > "$tree/telemetry/workspace.blood"
    echo 'Lock { ref: "refs/tags/v0.0.10" }' > "$tree/telemetry/package.lock"
    printf 'priv const BLOOD: str = "0.0.10"\n' > "$tree/baws/main.blood"
    echo 'fn old() {}' > "$tree/aws/a.blood"
    echo 'on: push' > "$tree/.github/workflows/ci.yml"
    cat > "$tree/README.md" << 'EOF'
<img src="https://img.shields.io/badge/Blood-0.0.10-dc1f3a" alt="Blood 0.0.10">
This is written against 0.0.10.
# 1. Blood 0.0.10
sh install.sh --version 0.0.10
blood new app && cd app && blood toolchain use 0.0.10
EOF
    z=0000000000000000000000000000000000000000000000000000000000000000
    printf '%s\n' "${z}  blood-0.0.10-linux-x86_64.tar.gz" "${z}  blood-0.0.10-install.sh" > "$tree/$SUMS"
    printf '%s\n' "1${z#0}  blood-0.0.9-linux-x86_64.tar.gz" > "$tree/$EARLIER"
    (cd "$tree" && git add . && git -c user.name=somebody -c user.email=somebody@example.com commit -q -m first &&
        git remote add origin "$dir/origin.git" && quiet git push origin main)
    mkdir -p "$dir/toolchain"
    # A `blood` that does what 0.0.27 does about the order: its rules refuse a workspace
    # whose lock file is behind or whose packages are not fetched, and raise the pin of the
    # workspace they ran in. It keeps what it was asked, in order.
    cat > "$dir/toolchain/blood" << 'EOF'
#!/bin/sh
echo "blood $*"
here=$(basename "$PWD")
echo "$here: $1 $2" >> "$BLOOD_FAKE_ASKED"
raise() {
    sed "s/\\(toolchain: *\"\\)[0-9.]*\"/\\1$BLOOD_TOOLCHAIN\"/" workspace.blood > workspace.new &&
        cat workspace.new > workspace.blood && rm workspace.new
}
refused() {
    [ -n "${BLOOD_FAKE_REFUSES:-}" ] || return 1
    echo "$1: workspace.blood: $BLOOD_FAKE_REFUSES"
}
case "$1 $2 $here" in
    "rewrite --to tree")
        if refused rewrite; then exit 1; fi
        sed 's/old/new/' aws/a.blood > aws/a.new && cat aws/a.new > aws/a.blood && rm aws/a.new
        raise
        ;;
    "rewrite --to telemetry")
        if refused rewrite; then exit 1; fi
        if ! grep -q "refs/tags/v$BLOOD_TOOLCHAIN\"" package.lock; then
            echo "rewrite: package.lock: 'http' exceeds its package.blood edge: the ref pin (expected refs/tags/v$BLOOD_TOOLCHAIN for toolchain $BLOOD_TOOLCHAIN; run blood pkg update)"
            exit 1
        fi
        if [ ! -f "$BLOOD_FAKE_ASKED.fetched" ]; then
            echo "rewrite: missing or invalid package provenance receipt; run blood pkg fetch"
            exit 1
        fi
        raise
        ;;
    "pkg update telemetry")
        if refused pkg; then exit 1; fi
        echo "Lock { ref: \"refs/tags/v$BLOOD_TOOLCHAIN\" }" > package.lock
        ;;
    "pkg fetch telemetry")
        if refused pkg; then exit 1; fi
        : > "$BLOOD_FAKE_ASKED.fetched"
        ;;
esac
EOF
    chmod 755 "$dir/toolchain/blood"
    BLOOD_NEW=$dir/toolchain
    f=ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    for name in linux-x86_64.tar.gz linux-arm64.tar.gz macos-arm64.tar.gz windows-x86_64.zip install.sh install.ps1; do
        echo "$f  blood-0.0.26-$name"
    done > "$work/sums"
    mkdir -p "$work/home"
    BLOOD_FAKE_ASKED=$dir/asked
    export BLOOD_FAKE_ASKED
    # A new Blood that refuses the manifests: nothing runs, the move says where and is made
    # as far as it goes, and the text says that the rules could not run, with Blood's reason.
    BLOOD_FAKE_REFUSES="Grant needs a field 'source'"
    export BLOOD_FAKE_REFUSES
    move "$tree" 0.0.10 0.0.26 "$dir/refused" > "$dir/said" 2>&1 || {
        echo "self-test: the move failed where Blood refuses the manifest" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    }
    unset BLOOD_FAKE_REFUSES
    check "what the move says of rules that could not run" "$dir/refused/rewrite" failed
    check "what the move says of a lock file that could not be moved" "$dir/refused/lock" failed
    check "where the rules could not run" "$dir/refused/rewrite.where" 'the telemetry workspace' 'the workspace at the root'
    check "the pin after a move without the rules" "$tree/telemetry/workspace.blood" 'toolchain: "0.0.26"'
    check "the lock file after a move without the rules" "$tree/telemetry/package.lock" 'refs/tags/v0.0.10'
    mkdir -p "$out/move"
    cp "$dir/refused/rewrite" "$dir/refused/lock" "$dir/refused/rewrite.where" "$dir/refused/rewrite.log" "$dir/refused/lock.log" "$out/move/"
    echo workspace.blood > "$out/move/files"
    : > "$out/move/others"
    echo failed > "$out/try"
    : > "$out/try.log"
    text 0.0.10 0.0.26 "$work/newer"
    # shellcheck disable=SC2016
    check "the text of rules that could not run" "$out/body.md" \
        "**Blood's migration rules could not run** in the telemetry workspace and the workspace at the root" \
        "Why, in Blood's words:" "rewrite: workspace.blood: Grant needs a field 'source'" 'This job writes no manifest' \
        '**`telemetry/package.lock` is not moved**' "pkg: workspace.blood: Grant needs a field 'source'"
    rm -rf "$out/move" "$out/try" "$out/try.log" "$out/body.md"
    (cd "$tree" && quiet git checkout .)
    rm -f "$dir/asked" "$dir/asked.fetched"
    move "$tree" 0.0.10 0.0.26 "$dir/notes" > "$dir/said" 2>&1 || {
        echo "self-test: the move failed" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    }
    # The order: the lock file and the packages before the rules, the telemetry workspace
    # before the root, and nothing asked of the telemetry workspace once a pin is raised.
    printf '%s\n' 'telemetry: pkg update' 'telemetry: pkg fetch' 'telemetry: rewrite --to' 'tree: rewrite --to' > "$dir/order"
    if ! cmp -s "$dir/order" "$dir/asked"; then
        echo "self-test: the move asked this of blood, in this order:" >&2
        sed 's/^/    /' "$dir/asked" >&2
        echo "  and not:" >&2
        sed 's/^/    /' "$dir/order" >&2
        failed=1
    fi
    [ ! -s "$dir/notes/rewrite.where" ] || { echo "self-test: the rules ran and the move says they did not" >&2; failed=1; }
    check "what the move says of the lock file" "$dir/notes/lock" ok
    check "workspace.blood after the move" "$tree/workspace.blood" 'toolchain: "0.0.26"'
    check "telemetry/workspace.blood after the move" "$tree/telemetry/workspace.blood" 'toolchain: "0.0.26"'
    check "baws/main.blood after the move" "$tree/baws/main.blood" 'priv const BLOOD: str = "0.0.26"'
    check "the README after the move" "$tree/README.md" 'Blood-0.0.26-dc1f3a" alt="Blood 0.0.26"' '# 1. Blood 0.0.26' \
        'sh install.sh --version 0.0.26' 'blood toolchain use 0.0.26' 'This is written against 0.0.10.'
    check "the sums after the move" "$tree/$SUMS" "$f  blood-0.0.26-install.ps1"
    check "the earlier sums after the move" "$tree/$EARLIER" "blood-0.0.9-linux-x86_64.tar.gz" "${z}  blood-0.0.10-linux-x86_64.tar.gz"
    check "the lock file after the move" "$tree/telemetry/package.lock" 'refs/tags/v0.0.26'
    check "the source the rules rewrite" "$tree/aws/a.blood" 'fn new() {}'
    check "what the move says of the rules" "$dir/notes/rewrite" ok
    if grep -q '0\.0\.10' "$tree/$SUMS" || [ "$(wc -l < "$tree/$EARLIER")" -ne 2 ]; then
        echo "self-test: the files of sums are not those of the new release and the old archive" >&2
        failed=1
    fi
    # What a run with --try hands over: the files the move changed, and the tree as it was.
    mkdir -p "$out/move/tree"
    (cd "$tree" && git status --porcelain | sed 's/^...//') > "$out/move/files"
    while IFS= read -r path; do
        mkdir -p "$out/move/tree/$(dirname "$path")"
        cp "$tree/$path" "$out/move/tree/$path"
    done < "$out/move/files"
    cp "$dir/notes/rewrite" "$dir/notes/lock" "$out/move/"
    (cd "$tree" && git diff --stat) > "$out/move/stat"
    : > "$out/move/others"
    (cd "$tree" && quiet git checkout . && git status --porcelain > "$dir/status")
    [ ! -s "$dir/status" ] || { echo "self-test: the tree was not put back" >&2; failed=1; }
    echo passed > "$out/try"
    text 0.0.10 0.0.26 "$work/newer"
    echo moved > "$out/state"
    echo summary > "$out/summary"
    # shellcheck disable=SC2016
    check "the text of a move" "$out/body.md" '**Yes**: `blood check` passed with Blood 0.0.26' '**changed sources**' \
        'own packages at the tag `v0.0.26`' '8 files in all' 'computed by the job'
    echo failed > "$out/try"
    # The backquotes are text here, not a command.
    # shellcheck disable=SC2016
    printf 'error: no such thing @someone `x` [l](http://e)\n' > "$out/try.log"
    text 0.0.10 0.0.26 "$work/newer"
    # shellcheck disable=SC2016
    check "the text of a type check that failed" "$out/body.md" '**No**: `blood check` failed with Blood 0.0.26' "error: no such thing @someone 'x' [l](http://e)"
    if awk '/^```/ { inside = !inside; next } !inside && /@/ { found = 1 } END { exit !found }' "$out/body.md"; then
        echo "self-test: the text has an @ outside a code block" >&2
        failed=1
    fi

    fake_gh "$dir"
    asked() {
        # asked HOW OPEN CLOSED: what gh was asked, in $dir/asked; what was said, in $dir/said.
        printf '%s' "$2" > "$dir/prs"
        printf '%s' "$3" > "$dir/closed"
        : > "$dir/asked"
        status=0
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_PRS="$dir/prs" GH_CLOSED="$dir/closed" WATCH_WAIT=0 HOME="$dir" \
            sh "$tree/scripts/watch-blood.sh" "$1" "$out" > "$dir/said" 2>&1 || status=$?
    }
    branch() { git -C "$dir/origin.git" rev-parse -q --verify "refs/heads/$BRANCH" 2> /dev/null || true; }

    asked --print '' ''
    check "what --print says" "$dir/said" "would run: git push" "would run: gh pr create --head $BRANCH --base main" \
        'would run: gh workflow run ci.yml' 'would run: gh workflow run website.yml'
    if [ -n "$(branch)" ] || [ -n "$(git -C "$tree" status --porcelain)" ]; then
        echo "self-test: --print pushed or wrote something" >&2
        failed=1
    fi

    asked --pr '' ''
    if [ "$status" -ne 0 ]; then
        echo "self-test: --pr failed for a first pull request" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    fi
    one=$(branch)
    check "a first pull request" "$dir/asked" \
        "pr create --head $BRANCH --base main --title Blood: 0.0.10 → 0.0.26 --body-file $out/body.md" \
        "workflow run ci.yml --ref $BRANCH" "workflow run website.yml --ref $BRANCH" "pr comment 7 --body Started on"
    if [ -z "$one" ]; then
        echo "self-test: --pr pushed no branch" >&2
        failed=1
    else
        if [ "$(git -C "$dir/origin.git" log -1 --format='%an <%ae>|%cn' "$one")" != "$BOT_NAME <$BOT_EMAIL>|$BOT_NAME" ] ||
            [ "$(git -C "$dir/origin.git" rev-parse "$one^")" != "$(git -C "$dir/origin.git" rev-parse main)" ] ||
            [ "$(git -C "$dir/origin.git" diff --name-only main "$one" | tr '\n' ' ')" != "$EARLIER $SUMS README.md aws/a.blood baws/main.blood telemetry/package.lock telemetry/workspace.blood workspace.blood " ]; then
            echo "self-test: the commit of the branch is not one commit of the bot on main, of the files of the move" >&2
            git -C "$dir/origin.git" diff --name-only main "$one" >&2
            failed=1
        fi
        git -C "$dir/origin.git" show "$one:workspace.blood" > "$dir/pushed"
        check "workspace.blood of the branch" "$dir/pushed" 'toolchain: "0.0.26"'
    fi
    (cd "$tree" && quiet git checkout main && git status --porcelain > "$dir/status")
    [ ! -s "$dir/status" ] || { echo "self-test: --pr left changes in the checkout" >&2; failed=1; }

    # The day after: the same move. Nothing is pushed, the text is rewritten, nothing started.
    asked --pr '7
' ''
    check "a pull request that is open" "$dir/asked" "pr edit 7 --title"
    if [ "$(branch)" != "$one" ] || grep -q 'workflow run' "$dir/asked"; then
        echo "self-test: the same move was pushed, or CI started, a second time" >&2
        failed=1
    fi
    (cd "$tree" && quiet git checkout main)

    # A pull request of that title that a person closed is not opened again.
    asked --pr '' 'Blood: 0.0.10 → 0.0.26
'
    check "a pull request a person closed" "$dir/said" 'is not opened again'
    (cd "$tree" && quiet git checkout main)

    # A release with no archive yet: nothing is touched.
    echo waiting > "$out/state"
    asked --pr '7
' ''
    check "a release that has no archive yet" "$dir/said" 'nothing to do yet'
    if [ -s "$dir/asked" ] || [ "$(branch)" != "$one" ]; then
        echo "self-test: something was asked of gh or pushed for a release that has no archive yet" >&2
        failed=1
    fi
    echo moved > "$out/state"

    # What is not a move of this checkout writes nothing. Each of these is put right again.
    refused() {
        # refused WHAT: --pr has to fail, push nothing and edit nothing.
        asked --pr '7
' ''
        if [ "$status" -eq 0 ] || [ "$(branch)" != "$one" ] || grep -q 'pr edit\|pr create' "$dir/asked"; then
            echo "self-test: this was taken for a move: $1" >&2
            sed 's/^/    /' "$dir/said" >&2
            failed=1
        fi
        (cd "$tree" && quiet git checkout -f main && quiet git clean -fd)
    }
    cp -R "$out/move" "$dir/move.good"
    again() { rm -rf "$out/move" && cp -R "$dir/move.good" "$out/move" && echo "0.0.10 0.0.26" > "$out/versions"; }
    echo "0.0.11 0.0.26" > "$out/versions"
    refused "a move from another pin"
    again
    # shellcheck disable=SC2016
    echo '0.0.10 0.0.26$(id)' > "$out/versions"
    refused "a version that is more than a version"
    again
    echo "0.0.10 0.0.9" > "$out/versions"
    refused "a move to an older Blood"
    again
    mkdir -p "$out/move/tree/scripts" && echo 'id' > "$out/move/tree/scripts/telemetry.sh" && echo scripts/telemetry.sh >> "$out/move/files"
    refused "a script"
    again
    mkdir -p "$out/move/tree/.github/workflows" && echo 'on: push' > "$out/move/tree/.github/workflows/ci.yml" && echo .github/workflows/ci.yml >> "$out/move/files"
    refused "a workflow"
    again
    mkdir -p "$out/move/tree/aws" && echo 'fn b() {}' > "$out/move/tree/aws/b.blood" && echo aws/b.blood >> "$out/move/files"
    refused "a file git does not track"
    again
    echo ../outside.blood >> "$out/move/files"
    refused "a path that leaves the checkout"
    again
    rm "$out/move/tree/aws/a.blood" && ln -s /etc/passwd "$out/move/tree/aws/a.blood"
    refused "a link"
    again
    echo 'fn extra() {}' > "$out/move/tree/aws/extra.blood"
    refused "a file the list does not name"
    again
    echo "$f  blood-0.0.26-linux-x86_64.tar.gz; id" > "$out/move/tree/$SUMS"
    refused "sums that are more than sums"
    again
    sed 's/0\.0\.26/0.0.27/' "$dir/move.good/tree/$SUMS" > "$out/move/tree/$SUMS"
    refused "the sums of another release"
    again
    echo 'Workspace { members: ["aws"], toolchain: "0.0.10" }' > "$out/move/tree/workspace.blood"
    refused "a pin that did not move"
    again

    # Somebody commits to the branch: it is left, whatever the state.
    (cd "$tree" && quiet git fetch origin "$BRANCH" && quiet git checkout -q FETCH_HEAD && echo fix > fix && git add fix &&
        git -c user.name=somebody -c user.email=somebody@example.com commit -q -m fix && quiet git push origin "HEAD:refs/heads/$BRANCH" && quiet git checkout main)
    three=$(branch)
    asked --pr '7
' ''
    check "a branch somebody committed to" "$dir/said" 'it holds a commit that is not this job'
    echo current > "$out/state"
    asked --pr '7
' ''
    check "a pin that caught up" "$dir/asked" 'pr close 7'
    if [ "$(branch)" != "$three" ]; then
        echo "self-test: a branch somebody committed to was pushed to or deleted" >&2
        failed=1
    fi
    # The job's own branch goes when the pin is current.
    (cd "$tree" && quiet git push --force origin "$one:refs/heads/$BRANCH")
    asked --pr '' ''
    if [ -n "$(branch)" ]; then
        echo "self-test: the branch was not deleted when the pin was current" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    fi

    [ "$failed" -eq 0 ] || exit 1
    echo "ok: watch-blood.sh reads the release tags, makes the move, and keeps one branch and one pull request"
}

mode=look
out=''
dir=''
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
        --apply)
            if [ "$#" -ne 1 ] || [ -n "$out" ] || [ "$try" = yes ]; then usage; fi
            mode=apply
            shift
            ;;
        --pr | --print)
            if [ "$#" -ne 2 ] || [ -n "$out" ] || [ "$try" = yes ]; then usage; fi
            mode=$1
            dir=$2
            break
            ;;
        --self-test)
            if [ "$#" -ne 1 ] || [ -n "$out" ] || [ "$try" = yes ]; then usage; fi
            self_test
            exit 0
            ;;
        *) usage ;;
    esac
done

GIT_TERMINAL_PROMPT=0
export GIT_TERMINAL_PROMPT
work=$(mktemp -d "${TMPDIR:-/tmp}/watch-blood.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

case $mode in
    --pr)
        bot_pr "$dir" run
        exit 0
        ;;
    --print)
        bot_pr "$dir" print
        exit 0
        ;;
esac

if [ -z "$out" ]; then
    out=$work/out
    mkdir "$out"
else
    mkdir -p "$out"
    out=$(CDPATH='' cd -- "$out" && pwd -P)
    rm -rf "$out/move"
    rm -f "$out/state" "$out/versions" "$out/title" "$out/body.md" "$out/summary" "$out/try" "$out/try.log" "$out/try.why"
fi

pinned=${BLOOD_WATCH_PINNED:-$(pin_of "$root")}
[ -n "$pinned" ] || cannot "workspace.blood pins no toolchain"
remote_tags "$REPO" > "$work/tags"

if [ "$mode" = apply ]; then
    after "v$pinned" < "$work/tags" > "$work/newer"
    if [ ! -s "$work/newer" ]; then
        echo "no change: Blood $pinned, which workspace.blood pins, is the newest release of $REPO"
        exit 0
    fi
    latest=$(tail -n 1 "$work/newer" | cut -d ' ' -f 2)
    latest=${latest#v}
    why=''
    fetch "$latest" || cannot "Blood $latest could not be fetched: $why"
    move "$root" "$pinned" "$latest" "$work/notes"
    echo "moved this checkout from Blood $pinned to $latest: the sums, the pin, baws/main.blood and the README"
    if [ -s "$work/notes/rewrite.where" ]; then
        echo "Blood's migration rules could not run in: $(paste -s -d , "$work/notes/rewrite.where" | sed 's/,/, /')."
        echo "This script writes no manifest: change by hand what Blood names below, then run it again."
    fi
    echo "blood rewrite: $(cat "$work/notes/rewrite"). What it printed:"
    sed 's/^/    /' "$work/notes/rewrite.log"
    echo "scripts/telemetry.sh pkg update and pkg fetch, before the rules: $(cat "$work/notes/lock")"
    if [ "$(cat "$work/notes/lock")" != ok ]; then sed 's/^/    /' "$work/notes/lock.log"; fi
    echo "left to do: install Blood $latest, then blood check && blood test && blood lint, and the sentences that name $pinned"
    exit 0
fi

found "$pinned" "$work/tags"
if [ "$(cat "$out/state")" = moved ]; then
    echo "title: $(cat "$out/title")"
    echo
    cat "$out/body.md"
elif [ "$(cat "$out/state")" = waiting ]; then
    cat "$out/summary"
fi
