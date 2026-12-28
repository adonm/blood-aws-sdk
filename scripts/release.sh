#!/bin/sh
# Publishes a release of this repository, in the four steps of the workflow "Release"
# (.github/workflows/release.yml), which is all that runs it: a person starts that workflow
# for a version, and this holds the commit against everything a release has to be before it
# makes the tag. It sets no version and writes no page: that is the commit a person makes
# first, with scripts/prepare-release.sh. It never moves a tag, and it never deletes one.
#
#   scripts/release.sh check X.Y.Z [COMMIT]
#       Reads only. The checkout is the head of the default branch (and COMMIT, when one is
#       given: "I mean this commit"); scripts/prepare-release.sh --check X.Y.Z passes; the
#       tag vX.Y.Z is not there and no release has it; X.Y.Z is later than every release;
#       CI passed for the commit, as a push to the default branch; the environment
#       `release` of the repository is there and is held to chosen branches. It warns, and
#       goes on, when Blood has a release newer than the one workspace.blood pins.
#   scripts/release.sh rehearse COMMIT
#       Starts the release workflow as a dry run on the default branch (`gh workflow run
#       release-crt.yml --ref BRANCH`), waits for it, and passes when that run was for
#       COMMIT and succeeded. It builds everything a release builds and publishes nothing.
#   scripts/release.sh publish X.Y.Z COMMIT
#       Sees once more that the tag is not there, then creates the release vX.Y.Z at
#       COMMIT, which creates the tag: titled "blood-aws X.Y.Z", with releases/X.Y.Z.md of
#       the checkout as its notes, as the latest release. Then sees that the tag names
#       COMMIT, and starts the release workflow for the tag, which attaches the files and
#       pushes the Homebrew formula. Its last line is `run=N`, the number of that run.
#   scripts/release.sh follow X.Y.Z RUN
#       Waits for the run RUN of the release workflow, then sees to it that the release is
#       verified: .github/workflows/verify-release.yml starts by itself when the release
#       workflow ends, and when no run of it has appeared after two minutes, this starts
#       one. Fails when the release workflow failed.
#   scripts/release.sh --self-test
#       Runs the above against a `gh` that stands in for GitHub. Asks nobody.
#
# Why the release workflow is started here. A release that a workflow creates with the
# token of its job starts no other workflow: GitHub makes no `release` event, and no `push`
# event for the tag, from what that token did, so that workflows do not start each other
# without end. The one exception is a workflow that is started by name
# (`workflow_dispatch`), and .github/workflows/release-crt.yml can be: for a tag that has a
# release it does what it does when a release is published. So CI does not run once more
# for the tag, as it does when a person publishes a release: what that run adds, a project
# that depends on the packages by the tag, is a part of the verification.
#
# Waiting. A run is asked for once a minute (RELEASE_POLL, seconds), for three hours at
# most (RELEASE_WAIT). A run that ends without success is given five minutes
# (RELEASE_GRACE) to be started again, since .github/workflows/rerun.yml runs the failed
# jobs of a run again when a runner was all that was missing; when it is not, the wait
# ends as a failure.
#
# Needs `gh`, GH_TOKEN and GH_REPO. `check` needs to read; `rehearse` and `follow`,
# "Actions: write"; `publish`, "Contents: write" and "Actions: write".
#
# Status: 0 done; 1 the commit is not ready, a run failed, or GitHub refused; 2 usage, or
# it could not look.
set -eu

me=release.sh
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

BLOOD=${RELEASE_BLOOD_REPO:-https://github.com/anomalyco/blood}
ENVIRONMENT=release
POLL=${RELEASE_POLL:-60}
WAIT=${RELEASE_WAIT:-10800}
GRACE=${RELEASE_GRACE:-300}

usage() {
    {
        echo "usage: scripts/release.sh check X.Y.Z [COMMIT]"
        echo "       scripts/release.sh rehearse COMMIT"
        echo "       scripts/release.sh publish X.Y.Z COMMIT"
        echo "       scripts/release.sh follow X.Y.Z RUN"
        echo "       scripts/release.sh --self-test"
    } >&2
    exit 2
}

is_version() {
    printf '%s\n' "$1" | grep -Eq '^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$'
}

needs() {
    command -v gh > /dev/null 2>&1 || cannot "needs gh"
    [ -n "${GH_REPO:-}" ] || cannot "GH_REPO is not set (owner/name)"
    for number in "$POLL" "$WAIT" "$GRACE"; do
        case $number in *[!0-9]* | '') cannot "RELEASE_POLL, RELEASE_WAIT and RELEASE_GRACE are numbers of seconds" ;; esac
    done
}

no() {
    echo "$me: $*" >&2
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$*"; fi
    exit 1
}

default_branch() {
    branch=$(gh api "repos/$GH_REPO" --jq .default_branch) || cannot "GitHub did not say which branch of $GH_REPO is the default one"
    git check-ref-format --branch "$branch" > /dev/null 2>&1 || cannot "GitHub gave '$branch' for the default branch"
    printf '%s\n' "$branch"
}

# tags > the tags of the repository that start as TAG does, one a line.
tags_like() {
    gh api --paginate "repos/$GH_REPO/git/matching-refs/tags/$1" --jq '.[].ref' || cannot "GitHub did not say which tags $GH_REPO has"
}

# start WORKFLOW REF [INPUT=VALUE] > the number of the run it started.
start() {
    since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    if [ -n "${3:-}" ]; then
        started=$(gh api -X POST "repos/$GH_REPO/actions/workflows/$1/dispatches" -f "ref=$2" -F return_run_details=true \
            -f "inputs[${3%%=*}]=${3#*=}" --jq '.workflow_run_id // empty') || no "could not start $1 for $2 (does the token have Actions: write?)"
    else
        started=$(gh api -X POST "repos/$GH_REPO/actions/workflows/$1/dispatches" -f "ref=$2" -F return_run_details=true \
            --jq '.workflow_run_id // empty') || no "could not start $1 for $2 (does the token have Actions: write?)"
    fi
    # GitHub answers with the number of the run. Where it does not, the run is the newest
    # one started by name for that ref since the call.
    tries=0
    while [ -z "$started" ] && [ "$tries" -lt 12 ]; do
        tries=$((tries + 1))
        sleep "$((POLL > 10 ? 10 : POLL))"
        started=$(gh api "repos/$GH_REPO/actions/workflows/$1/runs?event=workflow_dispatch&per_page=10" \
            --jq "[.workflow_runs[] | select(.head_branch == \"$2\" and .created_at >= \"$since\")] | sort_by(.created_at) | last | .id // empty") ||
            cannot "GitHub did not list the runs of $1"
    done
    case $started in *[!0-9]* | '') no "$1 was started for $2, and GitHub named no run of it" ;; esac
    printf '%s\n' "$started"
}

# wait_for RUN: until the run has succeeded (0), or failed and was not started again (1).
# What it ended as, and its commit, are left in $ended and $ended_at.
wait_for() {
    waited=0
    since_failure=-1
    while :; do
        state=$(gh api "repos/$GH_REPO/actions/runs/$1" --jq '[.status, (.conclusion // "none"), (.run_attempt | tostring), .head_sha] | join(" ")') ||
            cannot "GitHub did not say how the run $1 stands"
        # shellcheck disable=SC2086
        set -- "$1" $state
        ended=$3
        ended_at=$5
        if [ "$2" = completed ]; then
            if [ "$3" = success ]; then
                echo "the run $1 succeeded, at its attempt $4"
                return 0
            fi
            if [ "$since_failure" -lt 0 ]; then
                since_failure=0
                echo "the run $1 ended as $3, at its attempt $4: waiting ${GRACE} s for it to be started again"
            fi
            if [ "$since_failure" -ge "$GRACE" ]; then
                echo "the run $1 ended as $3, at its attempt $4, and was not started again"
                return 1
            fi
            since_failure=$((since_failure + (POLL > 0 ? POLL : 1)))
        else
            if [ "$since_failure" -ge 0 ]; then echo "the run $1 was started again: attempt $4"; fi
            since_failure=-1
        fi
        if [ "$waited" -ge "$WAIT" ]; then
            echo "the run $1 is not over after $WAIT s"
            ended=timeout
            return 1
        fi
        sleep "$POLL"
        waited=$((waited + (POLL > 0 ? POLL : 1)))
    done
}

check() {
    version=$1
    given=${2:-}
    is_version "$version" || usage
    if [ -n "$given" ] && ! is_commit "$given"; then usage; fi
    needs
    tag=v$version
    missing=0
    not_ready() {
        echo "not ready: $*"
        if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$*"; fi
        missing=$((missing + 1))
    }

    branch=$(default_branch)
    head=$(gh api "repos/$GH_REPO/commits/$branch" --jq .sha) || cannot "GitHub did not say where $branch is"
    is_commit "$head" || cannot "GitHub gave '$head' for the head of $branch"
    here=$(git -C "$root" rev-parse --verify 'HEAD^{commit}') || cannot "$root is no Git checkout"
    if [ "$here" != "$head" ]; then
        not_ready "the checkout is at $here, and $branch is at $head: a release is made of the head of $branch"
    elif [ -n "$given" ] && [ "$given" != "$head" ]; then
        not_ready "the commit that was given is $given, and $branch is at $head: start this again for the commit you mean"
    else
        echo "ok: the commit is $head, the head of $branch"
    fi

    if "$root/scripts/prepare-release.sh" --check "$version" > "$work/ready" 2>&1; then
        echo "ok: $(tail -n 1 "$work/ready")"
    else
        grep '^not ready: ' "$work/ready" | sed 's/^not ready: //' > "$work/lines" || true
        [ -s "$work/lines" ] || echo "scripts/prepare-release.sh --check $version failed: $(tail -n 1 "$work/ready")" > "$work/lines"
        while read -r line; do not_ready "$line"; done < "$work/lines"
    fi

    if tags_like "$tag" | grep -q -x -F "refs/tags/$tag"; then
        not_ready "the tag $tag is there already. A tag is never moved: the next release is the next version"
    else
        echo "ok: there is no tag $tag"
    fi
    gh api --paginate "repos/$GH_REPO/releases?per_page=100" --jq '.[].tag_name' > "$work/releases" || cannot "GitHub did not list the releases of $GH_REPO"
    if grep -q -x -F "$tag" "$work/releases"; then
        not_ready "a release $tag is there already, a draft perhaps"
    fi
    later=$(grep -E -x 'v[0-9]+\.[0-9]+\.[0-9]+' "$work/releases" | sed 's/^v//' | { cat; echo "$version"; } |
        sort -t . -k 1,1n -k 2,2n -k 3,3n | tail -n 1)
    if [ "$later" != "$version" ]; then
        not_ready "$version is not later than the release $later, and this makes the latest release"
    else
        echo "ok: $version is later than each of the $(grep -c . "$work/releases" || true) releases"
    fi

    # CI, as the push of the checkout's commit to the default branch started it: its newest run.
    ci=$(gh api "repos/$GH_REPO/actions/workflows/ci.yml/runs?head_sha=$here&per_page=50" \
        --jq "[.workflow_runs[] | select(.event == \"push\" and .head_branch == \"$branch\")] | sort_by(.created_at) | last | if . == null then \"none\" else \"\\(.status) \\(.conclusion // \"none\") \\(.id)\" end") ||
        cannot "GitHub did not list the runs of CI for $here"
    case $ci in
        "completed success "*) echo "ok: CI passed for the commit (run ${ci##* })" ;;
        none) not_ready "CI has no run for the push of $here to $branch" ;;
        completed*) not_ready "CI did not pass for the commit: its run ${ci##* } ended as $(echo "$ci" | cut -d ' ' -f 2)" ;;
        *) not_ready "CI is not over for the commit (run ${ci##* }): start this again when it has passed" ;;
    esac

    # The environment the publishing job names. One that is not there would be made by
    # GitHub at that moment, with no rule at all.
    if rules=$(gh api "repos/$GH_REPO/environments/$ENVIRONMENT" \
        --jq '(if .deployment_branch_policy == null then "any" else "chosen" end) + " " + ([.protection_rules[]? | select(.type == "required_reviewers")] | length | tostring)' 2> "$work/err"); then
        case $rules in
            "chosen "*)
                echo "ok: the environment $ENVIRONMENT is held to chosen branches"
                if [ "${rules#* }" = 0 ]; then
                    echo "warning: the environment $ENVIRONMENT asks nobody to approve: whoever may start this workflow on $branch may publish"
                    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::warning title=Nobody approves::The environment $ENVIRONMENT has no required reviewer: whoever may start this workflow on $branch may publish a release."; fi
                fi
                ;;
            *) not_ready "the environment $ENVIRONMENT lets any branch deploy: Settings, Environments, $ENVIRONMENT, \"Deployment branches and tags\", \"Selected branches and tags\", $branch" ;;
        esac
    elif grep -q -e 'HTTP 404' -e 'Not Found' "$work/err"; then
        not_ready "the repository has no environment $ENVIRONMENT: Settings, Environments, \"New environment\", $ENVIRONMENT, with $branch as its one deployment branch and yourself as required reviewer (docs/project/contributing.md, \"Releasing\")"
    else
        cannot "GitHub did not say what the environment $ENVIRONMENT is: $(head -n 1 "$work/err" | cut -c1-200)"
    fi

    # Blood: a warning, since a release may be written for the Blood before the newest.
    pinned=$(sed -n 's/.*toolchain: *"\([0-9][0-9.]*\)".*/\1/p' "$root/workspace.blood" | head -n 1)
    if newest=$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags "$BLOOD" 2> /dev/null | release_tags | tail -n 1 | cut -d ' ' -f 2) && [ -n "$newest" ]; then
        if [ "$newest" = "v$pinned" ]; then
            echo "ok: Blood $pinned, which workspace.blood pins, is Blood's newest release"
        else
            echo "warning: workspace.blood pins Blood $pinned, and Blood's newest release is ${newest#v}"
            if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::warning title=Blood has moved::workspace.blood pins Blood $pinned, and Blood's newest release is ${newest#v}. The release is written for $pinned: say so in its notes, or move first."; fi
        fi
    else
        echo "warning: Blood's tags could not be read, so nothing is said of whether $pinned is its newest release"
    fi

    if [ "$missing" -ne 0 ]; then
        echo "$me: $here is not ready to be released as $version ($missing things missing)" >&2
        return 1
    fi
    echo "ready: $here can be released as $version"
}

rehearse() {
    commit=$1
    is_commit "$commit" || usage
    needs
    branch=$(default_branch)
    run=$(start release-crt.yml "$branch")
    echo "the dry run of the release workflow on $branch is the run $run: https://github.com/$GH_REPO/actions/runs/$run"
    if ! wait_for "$run"; then no "the dry run of the release workflow did not succeed (run $run, $ended). Nothing was published"; fi
    [ "$ended_at" = "$commit" ] ||
        no "the dry run was for $ended_at, and the commit to release is $commit: $branch moved meanwhile. Nothing was published; start this again"
    echo "rehearsed: the release workflow built and checked $commit as a dry run"
}

publish() {
    version=$1
    commit=$2
    is_version "$version" || usage
    is_commit "$commit" || usage
    needs
    tag=v$version
    notes=$root/releases/$version.md
    here=$(git -C "$root" rev-parse --verify 'HEAD^{commit}') || cannot "$root is no Git checkout"
    [ "$here" = "$commit" ] || no "the checkout is at $here, and the commit to release is $commit. Nothing was published"
    "$root/scripts/prepare-release.sh" --check "$version" > "$work/ready" 2>&1 ||
        no "the checkout is not ready to be released as $version: $(grep -m 1 '^not ready' "$work/ready" || tail -n 1 "$work/ready"). Nothing was published"
    if tags_like "$tag" | grep -q -x -F "refs/tags/$tag"; then
        no "the tag $tag is there already. A tag is never moved. Nothing was published"
    fi
    gh api -X POST "repos/$GH_REPO/releases" -f "tag_name=$tag" -f "target_commitish=$commit" -f "name=blood-aws $version" \
        -F "body=@$notes" -F draft=false -F prerelease=false -f make_latest=true --jq .html_url > "$work/url" ||
        no "GitHub did not create the release $tag (does the token have Contents: write?). Look whether a tag or a draft was left behind before this is started again"
    echo "published: $(head -n 1 "$work/url" | tr -c 'A-Za-z0-9:/._\n-' '?')"
    named=$(gh api "repos/$GH_REPO/commits/$tag" --jq .sha) || named=''
    [ "$named" = "$commit" ] ||
        no "the release $tag is published, and its tag names '$named', not $commit. Somebody made the tag at the same moment: look at the release before anything else is done. The release workflow was not started"
    echo "the tag $tag names $commit"
    run=$(start release-crt.yml "$tag")
    echo "the release workflow attaches the files in the run $run: https://github.com/$GH_REPO/actions/runs/$run"
    echo "run=$run"
}

follow() {
    version=$1
    run=$2
    is_version "$version" || usage
    case $run in *[!0-9]* | '') usage ;; esac
    needs
    tag=v$version
    since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    passed=1
    wait_for "$run" || passed=0
    # The verification starts by itself when the release workflow ends. Two minutes for
    # it to appear; then it is started here.
    tries=0
    seen=''
    while [ -z "$seen" ] && [ "$tries" -lt 12 ]; do
        tries=$((tries + 1))
        seen=$(gh api "repos/$GH_REPO/actions/workflows/verify-release.yml/runs?event=workflow_run&per_page=20" \
            --jq "[.workflow_runs[] | select(.created_at >= \"$since\")] | sort_by(.created_at) | last | .id // empty") || seen=''
        [ -n "$seen" ] || sleep "$((POLL > 10 ? 10 : POLL))"
    done
    case $seen in
        *[!0-9]* | '')
            seen=$(start verify-release.yml "$(default_branch)" "tag=$tag")
            echo "the verification of $tag was started here, as the run $seen: https://github.com/$GH_REPO/actions/runs/$seen"
            ;;
        *) echo "the verification of $tag started by itself, as the run $seen: https://github.com/$GH_REPO/actions/runs/$seen" ;;
    esac
    if [ "$passed" -ne 1 ]; then
        no "the release $tag is published, and the release workflow did not attach its files (run $run, $ended). Run its failed jobs again: gh run rerun $run --failed --repo $GH_REPO. The verification says what is missing, in an issue"
    fi
    echo "released: $tag is published and its files are attached. The verification says, in an issue, if something is not as it should be"
}

# ---- --self-test: the script against a `gh` that answers from files.
self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/release-test.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM
    fail() { echo "$me --self-test: $*" >&2; exit 1; }
    command -v jq > /dev/null 2>&1 || fail "needs jq, which stands in for gh's --jq"

    # A `gh` that knows `api`. A path is answered from the file of that name under GH_DIR,
    # through jq when --jq is given, as gh does; a file NAME.seq has one answer a line,
    # given in turn, the last one for good. What is sent is written down, with its fields,
    # and answered from POST_NAME when that is there.
    mkdir "$dir/bin"
    cat > "$dir/bin/gh" << 'GH'
#!/bin/sh
echo "$*" >> "$GH_LOG"
[ "$1" = api ] || { echo "gh: the stand-in knows api alone" >&2; exit 1; }
shift
path='' filter='' method=GET
while [ "$#" -gt 0 ]; do
    case $1 in
        --paginate) shift ;;
        --jq) filter=$2; shift 2 ;;
        -X) method=$2; shift 2 ;;
        -f | -F | -H) shift 2 ;;
        *) path=$1; shift ;;
    esac
done
name=$(printf '%s' "$path" | tr '/?=&' '____')
if [ "$method" = POST ]; then
    case " ${GH_REFUSES:-} " in *" $name "*) echo "HTTP 403: Resource not accessible by integration" >&2; exit 1 ;; esac
    name=POST_$name
    [ -f "$GH_DIR/$name" ] || exit 0
fi
if [ -f "$GH_DIR/$name.seq" ]; then
    count=$(cat "$GH_DIR/$name.count" 2> /dev/null || echo 0)
    count=$((count + 1))
    echo "$count" > "$GH_DIR/$name.count"
    lines=$(grep -c . "$GH_DIR/$name.seq")
    [ "$count" -le "$lines" ] || count=$lines
    sed -n "${count}p" "$GH_DIR/$name.seq" > "$GH_DIR/$name.now"
    file=$GH_DIR/$name.now
else
    file=$GH_DIR/$name
fi
[ -f "$file" ] || { echo "gh: HTTP 404: Not Found ($path)" >&2; exit 1; }
if [ -n "$filter" ]; then jq -r "$filter" "$file"; else cat "$file"; fi
GH
    chmod 755 "$dir/bin/gh"

    # A checkout: this script, a prepare-release.sh that passes unless NOT_READY is set,
    # a workspace.blood, the notes, and one commit. And a repository that stands for Blood.
    tree=$dir/tree
    mkdir -p "$tree/scripts" "$tree/releases" "$dir/blood"
    cp "$root/scripts/release.sh" "$root/scripts/watch-lib.sh" "$tree/scripts/"
    cat > "$tree/scripts/prepare-release.sh" << 'SH'
#!/bin/sh
[ "$1 $2" = "--check 9.8.7" ] || exit 2
if [ -n "${NOT_READY:-}" ]; then echo "not ready: releases/9.8.7.md is still a draft"; exit 1; fi
echo "ready: aws.VERSION, 3 packages and 1 generated clients are 9.8.7, and releases/9.8.7.md is there"
SH
    chmod 755 "$tree/scripts/prepare-release.sh"
    printf 'Workspace {\n    toolchain: "0.0.25"\n}\n' > "$tree/workspace.blood"
    printf 'The notes of v9.8.7.\n' > "$tree/releases/9.8.7.md"
    git -C "$tree" init -q
    git -C "$tree" add -A
    git -C "$tree" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m "Version 9.8.7"
    head=$(git -C "$tree" rev-parse HEAD)
    other=0123456789abcdef0123456789abcdef01234567
    git -C "$dir/blood" init -q
    git -C "$dir/blood" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q --allow-empty -m blood
    git -C "$dir/blood" tag v0.0.24
    git -C "$dir/blood" tag v0.0.25

    put() { cat > "$dir/gh/$(printf '%s' "$1" | tr '/?=&' '____')"; }
    # github: what GitHub says of a repository in which 9.8.7 can be released.
    github() {
        rm -rf "$dir/gh"
        mkdir "$dir/gh"
        echo '{"default_branch":"main"}' | put repos/o/r
        echo "{\"sha\":\"$head\"}" | put repos/o/r/commits/main
        echo '[{"ref":"refs/tags/v9.8.7-rc.1"}]' | put repos/o/r/git/matching-refs/tags/v9.8.7
        echo '[{"tag_name":"v9.8.6"},{"tag_name":"v9.8.7-rc.1"},{"tag_name":"v9.7.0"}]' | put "repos/o/r/releases?per_page=100"
        echo "{\"workflow_runs\":[{\"id\":41,\"event\":\"push\",\"head_branch\":\"main\",\"status\":\"completed\",\"conclusion\":\"failure\",\"created_at\":\"2026-12-28T10:00:00Z\"},{\"id\":42,\"event\":\"push\",\"head_branch\":\"main\",\"status\":\"completed\",\"conclusion\":\"success\",\"created_at\":\"2026-12-28T11:00:00Z\"},{\"id\":43,\"event\":\"workflow_dispatch\",\"head_branch\":\"main\",\"status\":\"completed\",\"conclusion\":\"failure\",\"created_at\":\"2026-12-28T12:00:00Z\"}]}" |
            put "repos/o/r/actions/workflows/ci.yml/runs?head_sha=$head&per_page=50"
        echo '{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true},"protection_rules":[{"type":"required_reviewers"},{"type":"branch_policy"}]}' |
            put repos/o/r/environments/release
    }
    run() {
        status=0
        : > "$dir/asked"
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_DIR="$dir/gh" GH_REPO=o/r GITHUB_ACTIONS='' \
            RELEASE_BLOOD_REPO="$dir/blood" RELEASE_POLL=0 RELEASE_WAIT=40 RELEASE_GRACE=3 \
            sh "$tree/scripts/release.sh" "$@" > "$dir/said" 2> "$dir/err" || status=$?
    }
    wrote() { grep -q -e '-X POST' "$dir/asked"; }
    # refuses WHAT WORDS: `check` ended with 1, said WORDS, and sent nothing.
    refuses() {
        [ "$status" -eq 1 ] || fail "$1: status $status, not 1: $(cat "$dir/said" "$dir/err")"
        grep -q -F -e "$2" "$dir/said" "$dir/err" || fail "$1: not said: $2: $(cat "$dir/said" "$dir/err")"
        if wrote; then fail "$1: something was sent to GitHub"; fi
        echo "ok: $1 is refused"
    }

    # ---- check
    github
    run check 9.8.7
    [ "$status" -eq 0 ] || fail "check of a commit that is ready: status $status: $(cat "$dir/said" "$dir/err")"
    grep -q -x "ready: $head can be released as 9.8.7" "$dir/said" || fail "check did not say ready: $(cat "$dir/said")"
    grep -q -x 'ok: CI passed for the commit (run 42)' "$dir/said" || fail "check did not take the newest push run of CI: $(cat "$dir/said")"
    grep -q -x 'ok: Blood 0.0.25, which workspace.blood pins, is Blood.s newest release' "$dir/said" || fail "check said of Blood: $(cat "$dir/said")"
    if grep -q '^warning' "$dir/said"; then fail "check warned of a commit that is ready: $(cat "$dir/said")"; fi
    if wrote; then fail "check sent something to GitHub"; fi
    run check 9.8.7 "$head"
    [ "$status" -eq 0 ] || fail "check with the commit named: status $status"
    echo "ok: check passes a commit that is ready, and writes nothing"

    run check 9.8.7 "$other"
    refuses "another commit than the head of the default branch" "the commit that was given is $other"
    github; echo "{\"sha\":\"$other\"}" | put repos/o/r/commits/main
    run check 9.8.7
    refuses "a checkout that is not the head of the default branch" "a release is made of the head of main"
    github
    NOT_READY=1 run check 9.8.7
    refuses "a checkout prepare-release.sh does not pass" "not ready: releases/9.8.7.md is still a draft"
    github; echo '[{"ref":"refs/tags/v9.8.7"}]' | put repos/o/r/git/matching-refs/tags/v9.8.7
    run check 9.8.7
    refuses "a tag that is there" "the tag v9.8.7 is there already. A tag is never moved"
    github; echo '[{"tag_name":"v9.8.7"}]' | put "repos/o/r/releases?per_page=100"
    run check 9.8.7
    refuses "a release that is there" "a release v9.8.7 is there already"
    github; echo '[{"tag_name":"v9.9.0"},{"tag_name":"v9.8.6"}]' | put "repos/o/r/releases?per_page=100"
    run check 9.8.7
    refuses "a version before the latest release" "9.8.7 is not later than the release 9.9.0"
    github; echo '{"workflow_runs":[{"id":44,"event":"push","head_branch":"main","status":"completed","conclusion":"failure","created_at":"2026-12-28T11:00:00Z"}]}' | put "repos/o/r/actions/workflows/ci.yml/runs?head_sha=$head&per_page=50"
    run check 9.8.7
    refuses "a commit CI failed for" "CI did not pass for the commit: its run 44 ended as failure"
    github; echo '{"workflow_runs":[{"id":45,"event":"push","head_branch":"main","status":"in_progress","conclusion":null,"created_at":"2026-12-28T11:00:00Z"}]}' | put "repos/o/r/actions/workflows/ci.yml/runs?head_sha=$head&per_page=50"
    run check 9.8.7
    refuses "a commit CI still runs for" "CI is not over for the commit (run 45)"
    github; echo '{"workflow_runs":[{"id":46,"event":"push","head_branch":"side","status":"completed","conclusion":"success","created_at":"2026-12-28T11:00:00Z"}]}' | put "repos/o/r/actions/workflows/ci.yml/runs?head_sha=$head&per_page=50"
    run check 9.8.7
    refuses "a commit CI ran for on another branch only" "CI has no run for the push of $head to main"
    github; rm "$dir/gh/repos_o_r_environments_release"
    run check 9.8.7
    refuses "a repository without the environment" "the repository has no environment release"
    github; echo '{"deployment_branch_policy":null,"protection_rules":[{"type":"required_reviewers"}]}' | put repos/o/r/environments/release
    run check 9.8.7
    refuses "an environment any branch may use" "the environment release lets any branch deploy"
    github; echo '{"deployment_branch_policy":{"protected_branches":true,"custom_branch_policies":false},"protection_rules":[]}' | put repos/o/r/environments/release
    run check 9.8.7
    if [ "$status" -ne 0 ] || ! grep -q -x 'warning: the environment release asks nobody to approve: .*' "$dir/said"; then fail "an environment without a reviewer: $(cat "$dir/said" "$dir/err")"; fi
    github; git -C "$dir/blood" tag v0.0.26; git -C "$dir/blood" tag v0.0.27-nightly.1
    run check 9.8.7
    if [ "$status" -ne 0 ] || ! grep -q -x "warning: workspace.blood pins Blood 0.0.25, and Blood's newest release is 0.0.26" "$dir/said"; then fail "a newer Blood: $(cat "$dir/said" "$dir/err")"; fi
    git -C "$dir/blood" tag -d v0.0.26 > /dev/null
    echo "ok: a newer Blood, and an environment without a reviewer, are warnings"
    for bad in 9.8 v9.8.7 9.8.7-rc.1 ''; do
        run check "$bad"
        [ "$status" -eq 2 ] || fail "check '$bad': status $status, not 2"
    done
    run check 9.8.7 abc
    [ "$status" -eq 2 ] || fail "check with a commit that is none: status $status, not 2"
    echo "ok: what is no version, or no commit, is usage"

    # ---- rehearse
    dispatch=POST_repos/o/r/actions/workflows/release-crt.yml/dispatches
    runs() { put repos/o/r/actions/runs/70.seq; }
    github; echo '{"workflow_run_id":70}' | put "$dispatch"
    printf '%s\n' '{"status":"queued","conclusion":null,"run_attempt":1,"head_sha":"'"$head"'"}' \
        '{"status":"in_progress","conclusion":null,"run_attempt":1,"head_sha":"'"$head"'"}' \
        '{"status":"completed","conclusion":"success","run_attempt":1,"head_sha":"'"$head"'"}' | runs
    run rehearse "$head"
    [ "$status" -eq 0 ] || fail "a dry run that passes: status $status: $(cat "$dir/said" "$dir/err")"
    grep -q -x -F "api -X POST repos/o/r/actions/workflows/release-crt.yml/dispatches -f ref=main -F return_run_details=true --jq .workflow_run_id // empty" "$dir/asked" || fail "the dry run was not started on the default branch: $(cat "$dir/asked")"
    grep -q -x "rehearsed: the release workflow built and checked $head as a dry run" "$dir/said" || fail "rehearse said: $(cat "$dir/said")"
    echo "ok: rehearse starts the dry run on the default branch, and waits for it"

    # A job got no runner, and the run was started again: failure, then running, then success.
    github; echo '{"workflow_run_id":70}' | put "$dispatch"
    printf '%s\n' '{"status":"completed","conclusion":"failure","run_attempt":1,"head_sha":"'"$head"'"}' \
        '{"status":"completed","conclusion":"failure","run_attempt":1,"head_sha":"'"$head"'"}' \
        '{"status":"queued","conclusion":null,"run_attempt":2,"head_sha":"'"$head"'"}' \
        '{"status":"completed","conclusion":"success","run_attempt":2,"head_sha":"'"$head"'"}' | runs
    run rehearse "$head"
    [ "$status" -eq 0 ] || fail "a dry run that passes at its second attempt: status $status: $(cat "$dir/said" "$dir/err")"
    grep -q -x 'the run 70 was started again: attempt 2' "$dir/said" || fail "the second attempt was not said: $(cat "$dir/said")"
    echo "ok: a dry run that is started again within the grace is waited for"

    github; echo '{"workflow_run_id":70}' | put "$dispatch"
    echo '{"status":"completed","conclusion":"failure","run_attempt":1,"head_sha":"'"$head"'"}' | runs
    run rehearse "$head"
    if [ "$status" -ne 1 ] || ! grep -q -F 'the dry run of the release workflow did not succeed (run 70, failure). Nothing was published' "$dir/err"; then fail "a dry run that fails: status $status: $(cat "$dir/said" "$dir/err")"; fi
    github; echo '{"workflow_run_id":70}' | put "$dispatch"
    echo '{"status":"in_progress","conclusion":null,"run_attempt":1,"head_sha":"'"$head"'"}' | runs
    run rehearse "$head"
    if [ "$status" -ne 1 ] || ! grep -q -F '(run 70, timeout)' "$dir/err"; then fail "a dry run that never ends: status $status: $(cat "$dir/said" "$dir/err")"; fi
    github; echo '{"workflow_run_id":70}' | put "$dispatch"
    echo '{"status":"completed","conclusion":"success","run_attempt":1,"head_sha":"'"$other"'"}' | runs
    run rehearse "$head"
    if [ "$status" -ne 1 ] || ! grep -q -F "the dry run was for $other" "$dir/err"; then fail "a dry run of another commit: status $status: $(cat "$dir/said" "$dir/err")"; fi
    echo "ok: a dry run that fails, never ends, or was for another commit, is a failure"

    # GitHub names no run in its answer: the newest run started by name for the ref.
    github; echo '{}' | put "$dispatch"
    echo '{"workflow_runs":[{"id":70,"head_branch":"main","created_at":"2999-01-01T00:00:00Z"},{"id":69,"head_branch":"main","created_at":"2000-01-01T00:00:00Z"},{"id":71,"head_branch":"side","created_at":"2999-01-02T00:00:00Z"}]}' |
        put "repos/o/r/actions/workflows/release-crt.yml/runs?event=workflow_dispatch&per_page=10"
    echo '{"status":"completed","conclusion":"success","run_attempt":1,"head_sha":"'"$head"'"}' | runs
    run rehearse "$head"
    [ "$status" -eq 0 ] || fail "a start GitHub names no run for: status $status: $(cat "$dir/said" "$dir/err")"
    grep -q -F 'is the run 70:' "$dir/said" || fail "the run was not found among the runs: $(cat "$dir/said")"
    echo "ok: where GitHub names no run, it is found among the runs started by name"
    github
    GH_REFUSES=repos_o_r_actions_workflows_release-crt.yml_dispatches run rehearse "$head"
    if [ "$status" -ne 1 ] || ! grep -q -F 'could not start release-crt.yml for main' "$dir/err"; then fail "a start that is refused: status $status: $(cat "$dir/err")"; fi
    echo "ok: a start that is refused is a failure"

    # ---- publish
    tagged() { echo "{\"sha\":\"$1\"}" | put repos/o/r/commits/v9.8.7; }
    github; tagged "$head"
    echo '{"html_url":"https://github.com/o/r/releases/tag/v9.8.7"}' | put POST_repos/o/r/releases
    echo '{"workflow_run_id":80}' | put "$dispatch"
    run publish 9.8.7 "$head"
    [ "$status" -eq 0 ] || fail "publish: status $status: $(cat "$dir/said" "$dir/err")"
    grep -q -x -F "api -X POST repos/o/r/releases -f tag_name=v9.8.7 -f target_commitish=$head -f name=blood-aws 9.8.7 -F body=@$tree/releases/9.8.7.md -F draft=false -F prerelease=false -f make_latest=true --jq .html_url" "$dir/asked" ||
        fail "the release was not created as it has to be: $(cat "$dir/asked")"
    grep -q -x -F "api -X POST repos/o/r/actions/workflows/release-crt.yml/dispatches -f ref=v9.8.7 -F return_run_details=true --jq .workflow_run_id // empty" "$dir/asked" || fail "the release workflow was not started for the tag"
    [ "$(tail -n 1 "$dir/said")" = run=80 ] || fail "publish did not end with the run: $(cat "$dir/said")"
    [ "$(grep -c -e '-X POST' "$dir/asked")" -eq 2 ] || fail "publish sent more than the release and the start"
    echo "ok: publish creates the release at the commit, with the notes, and starts the release workflow for the tag"

    github; echo '[{"ref":"refs/tags/v9.8.7"}]' | put repos/o/r/git/matching-refs/tags/v9.8.7
    run publish 9.8.7 "$head"
    refuses "publishing over a tag that is there" "A tag is never moved. Nothing was published"
    github
    run publish 9.8.7 "$other"
    refuses "publishing another commit than the checkout" "Nothing was published"
    github
    NOT_READY=1 run publish 9.8.7 "$head"
    refuses "publishing a checkout that is not ready" "is still a draft. Nothing was published"
    github; tagged "$other"; echo '{"html_url":"https://github.com/o/r/releases/tag/v9.8.7"}' | put POST_repos/o/r/releases
    run publish 9.8.7 "$head"
    if [ "$status" -ne 1 ] || ! grep -q -F "its tag names '$other', not $head" "$dir/err"; then fail "a tag somebody else made: status $status: $(cat "$dir/err")"; fi
    if grep -q -F 'dispatches' "$dir/asked"; then fail "the release workflow was started for a tag at another commit"; fi
    github
    GH_REFUSES=repos_o_r_releases run publish 9.8.7 "$head"
    if [ "$status" -ne 1 ] || ! grep -q -F 'GitHub did not create the release v9.8.7' "$dir/err"; then fail "a release GitHub refuses: status $status: $(cat "$dir/err")"; fi
    echo "ok: a tag at another commit, and a release GitHub refuses, start nothing"

    # ---- follow
    verify="repos/o/r/actions/workflows/verify-release.yml/runs?event=workflow_run&per_page=20"
    github; echo '{"status":"completed","conclusion":"success","run_attempt":1,"head_sha":"'"$head"'"}' | put repos/o/r/actions/runs/80
    echo '{"workflow_runs":[{"id":90,"created_at":"2999-01-01T00:00:00Z"},{"id":89,"created_at":"2000-01-01T00:00:00Z"}]}' | put "$verify"
    run follow 9.8.7 80
    [ "$status" -eq 0 ] || fail "follow: status $status: $(cat "$dir/said" "$dir/err")"
    grep -q -F 'the verification of v9.8.7 started by itself, as the run 90' "$dir/said" || fail "follow did not see the verification: $(cat "$dir/said")"
    if wrote; then fail "follow started a second verification"; fi
    echo "ok: follow waits for the release workflow, and sees the verification that started by itself"
    github; echo '{"status":"completed","conclusion":"success","run_attempt":1,"head_sha":"'"$head"'"}' | put repos/o/r/actions/runs/80
    echo '{"workflow_runs":[{"id":89,"created_at":"2000-01-01T00:00:00Z"}]}' | put "$verify"
    echo '{"workflow_run_id":91}' | put POST_repos/o/r/actions/workflows/verify-release.yml/dispatches
    run follow 9.8.7 80
    [ "$status" -eq 0 ] || fail "follow without a verification: status $status: $(cat "$dir/said" "$dir/err")"
    grep -q -x -F "api -X POST repos/o/r/actions/workflows/verify-release.yml/dispatches -f ref=main -F return_run_details=true -f inputs[tag]=v9.8.7 --jq .workflow_run_id // empty" "$dir/asked" || fail "the verification was not started: $(cat "$dir/asked")"
    grep -q -F 'the verification of v9.8.7 was started here, as the run 91' "$dir/said" || fail "follow did not say it started the verification"
    echo "ok: follow starts the verification when none started by itself"
    github; echo '{"status":"completed","conclusion":"failure","run_attempt":1,"head_sha":"'"$head"'"}' | put repos/o/r/actions/runs/80
    echo '{"workflow_runs":[{"id":90,"created_at":"2999-01-01T00:00:00Z"}]}' | put "$verify"
    run follow 9.8.7 80
    if [ "$status" -ne 1 ] || ! grep -q -F 'the release workflow did not attach its files (run 80, failure)' "$dir/err"; then fail "a release workflow that fails: status $status: $(cat "$dir/said" "$dir/err")"; fi
    echo "ok: a release workflow that fails is a failure, and the verification still runs"

    echo "$me --self-test: passed"
}

work=$(mktemp -d "${TMPDIR:-/tmp}/release.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM
case ${1:-} in
    --self-test) [ "$#" -eq 1 ] || usage; rm -rf "$work"; self_test ;;
    check) [ "$#" -eq 2 ] || [ "$#" -eq 3 ] || usage; check "$2" "${3:-}" ;;
    rehearse) [ "$#" -eq 2 ] || usage; rehearse "$2" ;;
    publish) [ "$#" -eq 3 ] || usage; publish "$2" "$3" ;;
    follow) [ "$#" -eq 3 ] || usage; follow "$2" "$3" ;;
    *) usage ;;
esac
