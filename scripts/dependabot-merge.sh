#!/bin/sh
# Merges the pull requests of Dependabot that are safe to merge without a person: a patch
# or a minor update of the actions the workflows pin, or of the packages the website is
# built with, once every check of its commit is green. .github/workflows/dependabot.yml
# runs it, in two steps that this script keeps apart.
#
#   scripts/dependabot-merge.sh --verdict NUMBER
#       Says whether the pull request NUMBER is one this script may merge, and makes its
#       label `automerge` say the same: put on, or taken off. Reads what
#       dependabot/fetch-metadata found, from the environment: DEPENDABOT_ECOSYSTEM
#       (`github_actions`, `npm_and_yarn`) and DEPENDABOT_UPDATE_TYPE
#       (`version-update:semver-patch`, `...-minor`, `...-major`; for a group, the highest).
#   scripts/dependabot-merge.sh --merge BRANCH COMMIT
#       For the open pull request of Dependabot from BRANCH, when COMMIT is its head:
#       merges it (squash) if it has the label, is still what the label was given for, and
#       every check of COMMIT is green; then starts ci.yml and website.yml on the default
#       branch, and says so in a comment. Otherwise says why not, and does nothing.
#   scripts/dependabot-merge.sh --merge-all
#       The same for every open pull request of Dependabot, each at its own head.
#   scripts/dependabot-merge.sh --self-test
#       Runs all three on a `gh` it writes itself: no network.
#   With --print before --verdict or --merge, it prints the `gh` commands that write, and
#   runs only those that read.
#
# Needs `gh`, `jq`, GH_TOKEN and GH_REPO. DEPENDABOT_BASE is the default branch (main).
#
# What may be merged, all of it:
#
#   - the pull request is Dependabot's (`dependabot[bot]`), from a branch `dependabot/...`
#     of this repository, to the default branch, and no draft;
#   - every commit of it is Dependabot's, made by GitHub itself (committer `web-flow`) with
#     a signature GitHub verified: a branch that a person pushed to is that person's to
#     merge;
#   - the update is of the ecosystem `github_actions` and changes nothing but workflows and
#     actions under .github/, or of `npm_and_yarn` and changes nothing but
#     docs/package.json and docs/package-lock.json;
#   - it is a patch or a minor update. A major one, and one whose kind is not said, is a
#     person's;
#   - (--merge) the commit has a check "CI" and a check "Build the website" that succeeded,
#     and no check that failed, was cancelled, or has not ended;
#   - (--merge) the first step ended well for that very commit (its check "Is it a patch or
#     a minor update"): the label is of this head, not of one Dependabot has replaced since.
#
# So never a pull request of a job of this repository: `deps/aws-crt`, `deps/aws-models`,
# `deps/blood` and `deps/tools` are not Dependabot's, and each changes what a person reads
# before merging.
#
# Why two steps. The kind of an update is read by dependabot/fetch-metadata, which needs the
# event of the pull request; the checks end an hour later, in other runs. The first step
# leaves the label, the second reads it. A label is put on by the workflow, or by somebody
# who may write to the repository, and by nobody else; and the second step holds the rest
# again itself, so a label alone merges nothing that is not Dependabot's patch or minor
# update of those files.
#
# Why this merges and does not ask GitHub to (`gh pr merge --auto`). Auto-merge needs a
# setting of the repository and, to wait for anything, a rule of the default branch that
# requires checks: without the rule it merges at once. And a merge GitHub makes for the
# token of a workflow starts no workflow, so the commit on the default branch would be
# neither checked nor published. Here the checks are read by the script, and the same job
# that merged starts CI and the website on the default branch (`gh workflow run`, which
# the token of a workflow may do).
#
# What GitHub may refuse. The token of a workflow has no right to change a workflow file,
# and GitHub is known to refuse a push that does. Where it refuses the merge of an update
# of the actions for the same reason, the script says so in a comment on the pull request
# and leaves it, labelled and green, for a person to merge with one click. Whether it does
# refuse could not be tried where this was written.
#
# Status: 0 it could say what it did, also when that is "nothing"; 1 the self-test failed;
# 2 usage, or it could not ask or could not write: `gh` refused.
set -eu

me=dependabot-merge.sh
LABEL=automerge
BOT='dependabot[bot]'
REQUIRED='CI|Build the website'
STARTS='ci.yml website.yml'

usage() {
    {
        echo "usage: scripts/dependabot-merge.sh [--print] --verdict NUMBER"
        echo "       scripts/dependabot-merge.sh [--print] --merge BRANCH COMMIT"
        echo "       scripts/dependabot-merge.sh [--print] --merge-all"
        echo "       scripts/dependabot-merge.sh --self-test"
    } >&2
    exit 2
}

cannot() {
    echo "$me: $*" >&2
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$me: $*"; fi
    exit 2
}

say() {
    echo "$*"
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::notice::$*" >&2; fi
}

is_number() {
    printf '%s\n' "$1" | grep -Eq '^[1-9][0-9]{0,9}$'
}

is_commit() {
    printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{40}$'
}

is_branch() {
    printf '%s\n' "$1" | grep -Eq '^dependabot/[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)*$'
}

# ask PATH: what GitHub answers, every page of it.
ask() {
    gh api --paginate "$1" || cannot "GitHub did not answer $1"
}

# act WORDS...: a `gh` command that writes.
act() {
    if [ "$how" = print ]; then
        printf 'would run: gh'
        for word in "$@"; do
            case $word in
                *[!A-Za-z0-9_./:=+-]* | '') printf " '%s'" "$word" ;;
                *) printf ' %s' "$word" ;;
            esac
        done
        printf '\n'
    else
        gh "$@"
    fi
}

# ---- kept NUMBER: reads the pull request into $work/pull, and says why this script leaves
# it alone, in $why; status 0 when it does not. What it holds is all that does not depend
# on the kind of the update or on the checks. Sets $head, $branch and $ecosystem.
kept() {
    ask "repos/$GH_REPO/pulls/$1" > "$work/pull"
    jq -r '[.user.login, .head.sha, .head.ref, .base.ref, (.draft | tostring), .head.repo.full_name, .state] | @tsv' "$work/pull" > "$work/pull.tsv" ||
        cannot "what GitHub answered for #$1 is no pull request"
    tab=$(printf '\t')
    IFS="$tab" read -r author head branch target draft from state < "$work/pull.tsv" || true
    why=''
    ecosystem=''
    if [ "$state" != open ]; then why="it is not open"; return 1; fi
    if [ "$author" != "$BOT" ]; then why="it is not Dependabot's"; return 1; fi
    if [ "$from" != "$GH_REPO" ] || ! is_branch "$branch"; then why="it does not come from a branch dependabot/... of this repository"; return 1; fi
    is_commit "$head" || cannot "GitHub gave '$head' for the head of #$1"
    if [ "$target" != "$base" ]; then why="it is not for the branch $base"; return 1; fi
    if [ "$draft" != false ]; then why="it is a draft"; return 1; fi
    case $branch in
        dependabot/github_actions/*) ecosystem=github_actions ;;
        dependabot/npm_and_yarn/*) ecosystem=npm_and_yarn ;;
        *)
            why="its branch is of an ecosystem this script does not merge"
            return 1
            ;;
    esac
    # Every commit is Dependabot's own, signed, and none says that it is a major update.
    ask "repos/$GH_REPO/pulls/$1/commits?per_page=100" > "$work/commits"
    jq -r '.[] | [(.author.login // "nobody"), (.committer.login // "nobody"), (.commit.verification.verified | tostring)] | @tsv' "$work/commits" > "$work/commits.tsv" ||
        cannot "what GitHub answered for the commits of #$1 is no list of commits"
    if [ ! -s "$work/commits.tsv" ]; then why="it has no commit"; return 1; fi
    if grep -qvxF "$BOT${tab}web-flow${tab}true" "$work/commits.tsv"; then
        why="it has a commit that is not Dependabot's, or that GitHub could not verify: somebody is at work on it"
        return 1
    fi
    if jq -r '.[].commit.message' "$work/commits" | grep -q 'update-type: *version-update:semver-major'; then
        why="a commit of it says that it is a major update"
        return 1
    fi
    # The files, which have to be those of its ecosystem and no other.
    ask "repos/$GH_REPO/pulls/$1/files?per_page=100" > "$work/files"
    jq -r '.[] | .filename, (.previous_filename // empty)' "$work/files" > "$work/files.txt" ||
        cannot "what GitHub answered for the files of #$1 is no list of files"
    if [ ! -s "$work/files.txt" ]; then why="it changes no file"; return 1; fi
    case $ecosystem in
        github_actions) allowed='^\.github/(workflows/[A-Za-z0-9_.-]+\.ya?ml|actions/[A-Za-z0-9_.-]+/action\.ya?ml)$' ;;
        *) allowed='^docs/package(-lock)?\.json$' ;;
    esac
    other=$(grep -Evc "$allowed" "$work/files.txt" || true)
    if [ "$other" -ne 0 ]; then
        why="it changes $other files that an update of $ecosystem does not change here"
        return 1
    fi
}

labelled() {
    jq -e --arg label "$LABEL" 'any(.labels[]?; .name == $label)' "$work/pull" > /dev/null
}

# ---- verdict NUMBER
verdict() {
    is_number "$1" || cannot "'$1' is no number of a pull request"
    safe=yes
    if ! kept "$1"; then
        safe=no
    elif [ "${DEPENDABOT_ECOSYSTEM:-}" != "$ecosystem" ]; then
        safe=no
        why="its branch says $ecosystem, and Dependabot's own description says '$(printf '%s' "${DEPENDABOT_ECOSYSTEM:-}" | tr -cd 'a-z_' | cut -c1-40)'"
    else
        case ${DEPENDABOT_UPDATE_TYPE:-} in
            version-update:semver-patch | version-update:semver-minor) ;;
            version-update:semver-major)
                safe=no
                why="it is a major update, which a person reads and merges"
                ;;
            *)
                safe=no
                why="Dependabot does not say whether it is a patch, a minor or a major update"
                ;;
        esac
    fi
    if [ "$safe" = yes ]; then
        if labelled; then
            say "#$1 keeps the label $LABEL: a ${DEPENDABOT_UPDATE_TYPE#version-update:semver-} update of $ecosystem, merged when its checks are green"
        else
            act api --silent -X POST "repos/$GH_REPO/issues/$1/labels" -f "labels[]=$LABEL" || cannot "could not put the label $LABEL on #$1"
            say "#$1 has the label $LABEL now: a ${DEPENDABOT_UPDATE_TYPE#version-update:semver-} update of $ecosystem, merged when its checks are green"
        fi
    else
        if labelled; then
            act api --silent -X DELETE "repos/$GH_REPO/issues/$1/labels/$LABEL" || cannot "could not take the label $LABEL off #$1"
            say "#$1 lost the label $LABEL, and is left for a person: $why"
        else
            say "#$1 is left for a person: $why"
        fi
    fi
}

# ---- merge_one NUMBER [COMMIT]: merges it when all of the head of this file holds.
merge_one() {
    is_number "$1" || cannot "'$1' is no number of a pull request"
    if ! kept "$1"; then
        say "#$1 is not merged: $why"
        return 0
    fi
    if [ -n "${2:-}" ] && [ "$2" != "$head" ]; then
        say "#$1 is not merged: the checks that ended are those of $(echo "$2" | cut -c1-7), and its head is $(echo "$head" | cut -c1-7) now"
        return 0
    fi
    if ! labelled; then
        say "#$1 is not merged: it has no label $LABEL, so it is no patch or minor update, or nobody looked yet"
        return 0
    fi
    # The checks of the commit: the latest of each name, from every workflow and app.
    ask "repos/$GH_REPO/commits/$head/check-runs?per_page=100" > "$work/checks"
    jq -r '.check_runs[] | [.name, .status, (.conclusion // "none")] | @tsv' "$work/checks" > "$work/checks.tsv" ||
        cannot "what GitHub answered for the checks of $head is no list of checks"
    tab=$(printf '\t')
    # The verdict is of this commit: without it the label may be one an earlier head was
    # given, or one a person put on.
    if ! awk -F '\t' '$1 == "Is it a patch or a minor update" && $2 == "completed" && $3 == "success" { found = 1 } END { exit !found }' "$work/checks.tsv"; then
        say "#$1 is not merged: nothing looked at $(echo "$head" | cut -c1-7) to say that it is a patch or a minor update (the check \"Is it a patch or a minor update\" did not end well for it)"
        return 0
    fi
    # This workflow's own jobs are no check of the change.
    grep -v -e "^Is it a patch or a minor update${tab}" -e "^Merge when every check is green${tab}" "$work/checks.tsv" > "$work/checks.others" || true
    waiting=$(awk -F '\t' '$2 != "completed" { n++ } END { print n + 0 }' "$work/checks.others")
    red=$(awk -F '\t' '$2 == "completed" && $3 != "success" && $3 != "skipped" && $3 != "neutral" { printf "%s%s (%s)", (n++ ? ", " : ""), $1, $3 }' "$work/checks.others" | tr -cd 'A-Za-z0-9 ,.()_:-' | cut -c1-300)
    if [ -n "$red" ]; then
        say "#$1 is not merged: a check of $(echo "$head" | cut -c1-7) did not succeed: $red"
        return 0
    fi
    if [ "$waiting" -ne 0 ]; then
        say "#$1 is not merged yet: $waiting checks of $(echo "$head" | cut -c1-7) have not ended. The run that ends last merges it"
        return 0
    fi
    old_ifs=$IFS
    IFS='|'
    for name in $REQUIRED; do
        if ! awk -F '\t' -v name="$name" '$1 == name && $2 == "completed" && $3 == "success" { found = 1 } END { exit !found }' "$work/checks.others"; then
            IFS=$old_ifs
            say "#$1 is not merged: $(echo "$head" | cut -c1-7) has no check \"$name\" that succeeded"
            return 0
        fi
    done
    IFS=$old_ifs
    # Squash, and only if the head is still the commit whose checks were read.
    if ! act api --silent -X PUT "repos/$GH_REPO/pulls/$1/merge" -f merge_method=squash -f "sha=$head" 2> "$work/merge.err"; then
        if grep -Eqi 'not mergeable|merge conflict|Head branch was modified|Base branch was modified|HTTP 405|HTTP 409' "$work/merge.err"; then
            say "#$1 is not merged: GitHub says it cannot be merged as it is ($(head -n 1 "$work/merge.err" | tr -cd 'A-Za-z0-9 ,.()_:-' | cut -c1-200)). Dependabot rebases it, and its checks run again"
            return 0
        fi
        # GitHub gives the token of a workflow no right to change a workflow file, by a
        # push or by a merge: where it refuses this merge for that, a person makes it.
        if grep -Eqi 'create or update workflow|workflows. permission' "$work/merge.err"; then
            echo "::warning::$me: GitHub does not let the token of a workflow merge #$1, which changes a workflow file. Every check is green: merge it by hand, squashed" >&2
            act pr comment "$1" --body "Every check of \`$(echo "$head" | cut -c1-7)\` is green, and \`scripts/dependabot-merge.sh\` would have merged this. GitHub refused: the token of a workflow may not change a workflow file, by a push or by a merge. It is a person's to merge, squashed; the push to \`$base\` then starts CI and the website by itself." ||
                echo "::warning::$me: could not comment on #$1" >&2
            echo "#$1 is not merged: GitHub does not let a workflow merge a change to a workflow file. It is a person's to merge"
            return 0
        fi
        cat "$work/merge.err" >&2
        cannot "could not merge #$1"
    fi
    echo "merged #$1 at $(echo "$head" | cut -c1-7), squashed"
    # A merge made with the token of a workflow starts no workflow: the default branch is
    # checked, and the website published, by runs that are started here.
    started=''
    for workflow in $STARTS; do
        if act workflow run "$workflow" --ref "$base"; then started="$started \`$workflow\`"; else
            echo "::warning::$me: could not start $workflow on $base after merging #$1: start it by hand" >&2
            echo "could not start $workflow on $base after merging #$1: start it by hand"
        fi
    done
    act api --silent -X DELETE "repos/$GH_REPO/git/refs/heads/$branch" 2> /dev/null || true
    act pr comment "$1" --body "Merged by \`scripts/dependabot-merge.sh\`: a patch or a minor update of \`$ecosystem\`, with every check of \`$(echo "$head" | cut -c1-7)\` green. GitHub starts no workflow for a merge that a workflow made, so the same job started$started on \`$base\`: the Actions page has their runs." ||
        echo "::warning::$me: could not comment on #$1" >&2
}

# ---- merge BRANCH COMMIT
merge() {
    is_branch "$1" || { say "nothing to do: $(printf '%s' "$1" | tr -cd 'A-Za-z0-9_./-' | cut -c1-80) is no branch of Dependabot"; return 0; }
    is_commit "$2" || cannot "'$2' is no commit"
    ask "repos/$GH_REPO/pulls?state=open&head=${GH_REPO%%/*}:$1&per_page=100" > "$work/pulls"
    numbers=$(jq -r --arg branch "$1" '.[] | select(.head.ref == $branch) | .number' "$work/pulls") || cannot "what GitHub answered is no list of pull requests"
    if [ -z "$numbers" ]; then
        say "nothing to do: no pull request is open from $1"
        return 0
    fi
    for number in $numbers; do
        merge_one "$number" "$2"
    done
}

merge_all() {
    ask "repos/$GH_REPO/pulls?state=open&per_page=100" > "$work/pulls"
    numbers=$(jq -r --arg bot "$BOT" '.[] | select(.user.login == $bot) | .number' "$work/pulls") || cannot "what GitHub answered is no list of pull requests"
    if [ -z "$numbers" ]; then
        say "nothing to do: Dependabot has no pull request open"
        return 0
    fi
    for number in $numbers; do
        merge_one "$number"
    done
}

self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/dependabot-merge.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    failed=0
    self=$0
    # A `gh` that answers `api PATH` from the file of that path, writes down what it was
    # asked, and fails where GH_FAILS names the command.
    mkdir -p "$dir/bin" "$dir/api"
    cat > "$dir/bin/gh" << 'GH'
#!/bin/sh
echo "$*" >> "$GH_LOG"
case "$*" in *"$GH_FAILS"*) echo "${GH_FAILS_WITH:-gh: Pull Request is not mergeable (HTTP 405)}" >&2; exit 1 ;; esac
[ "$1" = api ] || exit 0
method=GET
path=''
shift
while [ "$#" -gt 0 ]; do
    case $1 in
        -X) method=$2; shift 2 ;;
        -f) shift 2 ;;
        --paginate | --silent) shift ;;
        *) path=$1; shift ;;
    esac
done
[ "$method" = GET ] || exit 0
file=$GH_API/$(printf '%s' "${path%%\?*}" | tr '/' '_')
[ -f "$file" ] || { echo "HTTP 404: $path" >&2; exit 1; }
cat "$file"
GH
    chmod 755 "$dir/bin/gh"
    sha=1111111111111111111111111111111111111111
    pull() {
        # pull NUMBER AUTHOR BRANCH LABELS-JSON [BASE] [DRAFT] [REPO]
        printf '{"number":%s,"state":"open","user":{"login":"%s"},"head":{"sha":"%s","ref":"%s","repo":{"full_name":"%s"}},"base":{"ref":"%s"},"draft":%s,"labels":%s}\n' \
            "$1" "$2" "$sha" "$3" "${7:-o/r}" "${5:-main}" "${6:-false}" "$4" > "$dir/api/repos_o_r_pulls_$1"
        for one in "$dir"/api/repos_o_r_pulls_*; do
            case ${one##*_} in *[!0-9]*) ;; *) cat "$one" ;; esac
        done | jq -s '.' > "$dir/api/repos_o_r_pulls"
    }
    commits() {
        # commits NUMBER AUTHOR VERIFIED [MESSAGE]
        printf '[{"author":{"login":"%s"},"committer":{"login":"%s"},"commit":{"message":"%s","verification":{"verified":%s}}}]\n' "$2" "${COMMITTER:-web-flow}" "${4:-Bump the actions group}" "$3" > "$dir/api/repos_o_r_pulls_$1_commits"
    }
    files() {
        # files NUMBER FILE...
        number=$1
        shift
        for file in "$@"; do printf '{"filename":"%s"}\n' "$file"; done | jq -s '.' > "$dir/api/repos_o_r_pulls_${number}_files"
    }
    checks() {
        # checks NAME:STATUS:CONCLUSION...
        for check in "$@"; do
            name=${check%%:*}
            rest=${check#*:}
            printf '{"name":"%s","status":"%s","conclusion":"%s"}\n' "$name" "${rest%%:*}" "${rest##*:}"
        done | jq -s '{check_runs: .}' > "$dir/api/repos_o_r_commits_${sha}_check-runs"
    }
    run() {
        # run WORDS...: the script with those words, and with what $eco, $kind and $fails say
        # of Dependabot's description and of the command `gh` refuses; what it said in
        # $dir/said, what it asked in $dir/asked.
        : > "$dir/asked"
        status=0
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_API="$dir/api" GH_FAILS="$fails" GH_FAILS_WITH="$fails_with" GH_REPO=o/r GH_TOKEN=x GITHUB_ACTIONS='' \
            DEPENDABOT_ECOSYSTEM="$eco" DEPENDABOT_UPDATE_TYPE="$kind" \
            sh "$self" "$@" > "$dir/said" 2>&1 || status=$?
    }
    expect() {
        # expect WHAT SAID [ASKED] [NOT ASKED]
        if [ "$status" -ne 0 ] || ! grep -qF -- "$2" "$dir/said" || { [ -n "${3:-}" ] && ! grep -qF -- "$3" "$dir/asked"; } ||
            { [ -n "${4:-}" ] && grep -qF -- "$4" "$dir/asked"; }; then
            echo "self-test: $1: status $status, wanted \"$2\"${3:+, asked \"$3\"}${4:+, not asked \"$4\"}" >&2
            sed 's/^/    said: /' "$dir/said" >&2
            sed 's/^/    asked: /' "$dir/asked" >&2
            failed=1
        fi
    }
    actions=dependabot/github_actions/actions-0123456789
    npm=dependabot/npm_and_yarn/docs/website-0123456789
    eco=github_actions
    kind=version-update:semver-minor
    fails='no such command'
    fails_with=''
    looked='Is it a patch or a minor update:completed:success'
    green='CI:completed:success CI:completed:skipped Build\ the\ website:completed:success Is\ it\ a\ patch\ or\ a\ minor\ update:completed:success Merge\ when\ every\ check\ is\ green:in_progress:null'

    # The verdict.
    pull 5 "$BOT" "$actions" '[]'
    commits 5 "$BOT" true
    files 5 .github/workflows/ci.yml .github/actions/setup/action.yml
    run --verdict 5
    expect "a minor update of the actions" "has the label automerge now" "api --silent -X POST repos/o/r/issues/5/labels -f labels[]=automerge"
    kind=version-update:semver-patch
    run --print --verdict 5
    kind=version-update:semver-minor
    expect "--print" "would run: gh api --silent -X POST repos/o/r/issues/5/labels" '' "issues/5/labels"
    kind=version-update:semver-major
    run --verdict 5
    kind=version-update:semver-minor
    expect "a major update" "is left for a person: it is a major update" '' "labels"
    kind=''
    run --verdict 5
    kind=version-update:semver-minor
    expect "an update whose kind is not said" "does not say whether" '' "labels"
    eco=npm_and_yarn
    run --verdict 5
    eco=github_actions
    expect "an ecosystem that is not the branch's" "Dependabot's own description says 'npm_and_yarn'" '' "labels"
    pull 5 "$BOT" "$actions" '[{"name":"automerge"}]'
    kind=version-update:semver-major
    run --verdict 5
    kind=version-update:semver-minor
    expect "a major update that had the label" "lost the label automerge" "api --silent -X DELETE repos/o/r/issues/5/labels/automerge"
    run --verdict 5
    expect "an update that has the label" "keeps the label automerge" '' "labels"
    files 5 .github/workflows/ci.yml scripts/build-crt.sh
    run --verdict 5
    expect "an update of the actions that changes a script" "it changes 1 files that an update of github_actions does not change here" "api --silent -X DELETE"
    files 5 .github/workflows/ci.yml
    commits 5 somebody true
    run --verdict 5
    expect "a branch somebody pushed to" "somebody is at work on it" "api --silent -X DELETE"
    commits 5 "$BOT" false
    run --verdict 5
    expect "a commit GitHub could not verify" "could not verify" "api --silent -X DELETE"
    COMMITTER=somebody commits 5 "$BOT" true
    run --verdict 5
    expect "a commit in Dependabot's name that somebody made" "somebody is at work on it" "api --silent -X DELETE"
    commits 5 "$BOT" true
    pull 6 somebody "$actions" '[]'
    run --verdict 6
    expect "a pull request of somebody" "it is not Dependabot's" '' "labels"
    pull 6 "$BOT" deps/aws-crt '[]'
    run --verdict 6
    expect "a branch of a job of this repository" "does not come from a branch dependabot/" '' "labels"
    pull 6 "$BOT" "$actions" '[]' main false fork/r
    run --verdict 6
    expect "a pull request from a fork" "does not come from a branch dependabot/" '' "labels"
    pull 6 "$BOT" "$actions" '[]' release
    run --verdict 6
    expect "a pull request for another branch" "it is not for the branch main" '' "labels"
    pull 6 "$BOT" dependabot/pip/x '[]'
    run --verdict 6
    expect "another ecosystem" "an ecosystem this script does not merge" '' "labels"
    pull 6 "$BOT" "$npm" '[]'
    commits 6 "$BOT" true
    files 6 docs/package.json docs/package-lock.json
    eco=npm_and_yarn
    run --verdict 6
    eco=github_actions
    expect "a minor update of the website's packages" "has the label automerge now" "issues/6/labels"
    files 6 docs/package.json package.json
    eco=npm_and_yarn
    run --verdict 6
    eco=github_actions
    expect "an update of npm outside docs" "it changes 1 files" '' "labels"
    rm "$dir"/api/repos_o_r_pulls_6*
    pull 5 "$BOT" "$actions" '[{"name":"automerge"}]'

    # The merge.
    eval "checks $green"
    run --merge "$actions" "$sha"
    expect "a pull request whose checks are green" "merged #5 at 1111111, squashed" "api --silent -X PUT repos/o/r/pulls/5/merge -f merge_method=squash -f sha=$sha"
    for wanted in "workflow run ci.yml --ref main" "workflow run website.yml --ref main" "pr comment 5 --body Merged by" "api --silent -X DELETE repos/o/r/git/refs/heads/$actions"; do
        grep -qF -- "$wanted" "$dir/asked" || { echo "self-test: after a merge, gh was not asked: $wanted" >&2; failed=1; }
    done
    run --print --merge "$actions" "$sha"
    expect "--print of a merge" "would run: gh api --silent -X PUT repos/o/r/pulls/5/merge" '' "pulls/5/merge"
    run --merge-all
    expect "--merge-all" "merged #5" "pulls/5/merge"
    run --merge "$actions" 2222222222222222222222222222222222222222
    expect "checks of a commit that is no longer the head" "its head is 1111111 now" '' "merge"
    run --merge deps/blood "$sha"
    expect "a branch of a job of this repository" "is no branch of Dependabot" '' "api"
    run --merge dependabot/github_actions/other "$sha"
    expect "a branch with no pull request" "no pull request is open from" '' "merge"
    checks CI:completed:success 'Build the website:in_progress:null' "$looked"
    run --merge "$actions" "$sha"
    expect "a check that has not ended" "1 checks of 1111111 have not ended" '' "merge"
    checks CI:completed:failure 'Build the website:completed:success' "$looked"
    run --merge "$actions" "$sha"
    expect "a check that failed" "did not succeed: CI (failure)" '' "merge"
    checks CI:completed:success 'Build the website:completed:success' 'macOS (arm64):completed:cancelled' "$looked"
    run --merge "$actions" "$sha"
    expect "a check that was cancelled" "did not succeed: macOS (arm64) (cancelled)" '' "merge"
    checks CI:completed:skipped 'Build the website:completed:success' "$looked"
    run --merge "$actions" "$sha"
    expect "a required check that was only skipped" 'has no check "CI" that succeeded' '' "merge"
    checks CI:completed:success "$looked"
    run --merge "$actions" "$sha"
    expect "a required check that is not there" 'has no check "Build the website" that succeeded' '' "merge"
    checks CI:completed:success 'Build the website:completed:success'
    run --merge "$actions" "$sha"
    expect "a head nothing gave a verdict on" "nothing looked at 1111111" '' "merge"
    checks CI:completed:success 'Build the website:completed:success' 'Is it a patch or a minor update:completed:failure'
    run --merge "$actions" "$sha"
    expect "a head whose verdict failed" "nothing looked at 1111111" '' "merge"
    eval "checks $green"
    pull 5 "$BOT" "$actions" '[]'
    run --merge "$actions" "$sha"
    expect "a pull request without the label" "it has no label automerge" '' "merge"
    pull 5 "$BOT" "$actions" '[{"name":"automerge"}]'
    commits 5 "$BOT" true 'Bump x\n\nupdate-type: version-update:semver-major'
    run --merge "$actions" "$sha"
    expect "a label on a major update" "says that it is a major update" '' "merge"
    commits 5 somebody true
    run --merge "$actions" "$sha"
    expect "a label on a branch somebody pushed to" "somebody is at work on it" '' "merge"
    commits 5 "$BOT" true
    files 5 .github/workflows/ci.yml aws/client.blood
    run --merge "$actions" "$sha"
    expect "a label on a change of a source" "it changes 1 files" '' "merge"
    files 5 .github/workflows/ci.yml
    fails='pulls/5/merge'
    run --merge "$actions" "$sha"
    fails='no such command'
    expect "a merge GitHub refuses" "GitHub says it cannot be merged as it is" '' "workflow run"
    fails='pulls/5/merge'
    # The backquotes are GitHub's.
    # shellcheck disable=SC2016
    fails_with='gh: refusing to allow a GitHub App to create or update workflow `.github/workflows/ci.yml` without `workflows` permission (HTTP 403)'
    run --merge "$actions" "$sha"
    fails_with=''
    expect "a merge of a workflow file that GitHub refuses a workflow" "It is a person's to merge" "pr comment 5 --body Every check of" "workflow run"
    fails_with='gh: Resource not accessible by integration (HTTP 403)'
    run --merge "$actions" "$sha"
    fails_with=''
    if [ "$status" -ne 2 ] || grep -q 'workflow run' "$dir/asked"; then
        echo "self-test: a merge GitHub refuses for another reason did not fail, or started a workflow" >&2
        failed=1
    fi
    fails='workflow run ci.yml'
    run --merge "$actions" "$sha"
    fails='no such command'
    expect "a workflow that could not be started" "could not start ci.yml on main" "workflow run website.yml --ref main"

    [ "$failed" -eq 0 ] || exit 1
    echo "ok: dependabot-merge.sh labels and merges a patch or a minor update of Dependabot whose checks are green, and nothing else"
}

how=run
if [ "${1:-}" = --print ]; then
    how=print
    shift
fi
[ "$#" -ge 1 ] || usage
mode=$1
case $mode in
    --self-test)
        if [ "$#" -ne 1 ] || [ "$how" = print ]; then usage; fi
        self_test
        exit 0
        ;;
    --verdict) [ "$#" -eq 2 ] || usage ;;
    --merge) [ "$#" -eq 3 ] || usage ;;
    --merge-all) [ "$#" -eq 1 ] || usage ;;
    *) usage ;;
esac

command -v gh > /dev/null 2>&1 || cannot "gh is not installed"
command -v jq > /dev/null 2>&1 || cannot "jq is not installed"
[ -n "${GH_REPO:-}" ] || cannot "GH_REPO is not set"
printf '%s\n' "$GH_REPO" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || cannot "GH_REPO is no OWNER/REPOSITORY"
base=${DEPENDABOT_BASE:-main}
work=$(mktemp -d "${TMPDIR:-/tmp}/dependabot-merge.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

case $mode in
    --verdict) verdict "$2" ;;
    --merge) merge "$2" "$3" ;;
    --merge-all) merge_all ;;
esac
