#!/bin/sh
# Keeps the scheduled workflows of this repository switched on. GitHub's words
# (docs/actions, "Events that trigger workflows", `schedule`): "In a public repository,
# scheduled workflows are automatically disabled when no repository activity has occurred
# in 60 days." A repository in upkeep has such stretches, and its schedules are what looks
# after it: the watches of the models, of Blood, of the CRT and of the pinned tools, the
# weekly fuzzing, proof on AWS and look at the website's links. No list of them is kept
# here: a workflow is one of them when its file has a `schedule:` (`--list` names them).
# .github/workflows/schedules.yml runs this once a week, and
# .github/workflows/schedules-guard.yml whenever something happens on the default branch.
#
#   scripts/keep-schedules.sh
#       Asks GitHub for the state of every workflow, and enables
#       (`PUT /repos/{owner}/{repo}/actions/workflows/{id}/enable`) each one that the
#       checkout gives a `schedule:`, and each one GitHub says it switched off for
#       inactivity, whatever the checkout says of it. Then asks again, and every one of
#       them has to be `active`. Needs `gh`, GH_TOKEN (Actions: write) and GH_REPO.
#   scripts/keep-schedules.sh --print
#       The same, but the calls that write are printed and not made, and nothing is asked
#       a second time.
#   scripts/keep-schedules.sh --list
#       The workflows of the checkout that have a schedule, one path a line. Asks nobody.
#   scripts/keep-schedules.sh --self-test
#       Runs the above against a `gh` that stands in for GitHub. Asks nobody.
#
# What is enabled, and what is left alone, by the `state` GitHub gives a workflow:
#
#   active                enabled again all the same: the call is what counts as the sign
#                         of life (see below)
#   disabled_inactivity   enabled, and said: this is the case the script is for
#   disabled_manually     left alone, and said as a warning: a person switched it off
#   anything else         left alone, and the run fails: `disabled_fork` is no state of
#                         this repository, and a state this script does not know is one
#                         for a person to read
#   not known to GitHub   said, and no failure: a workflow that is in the checkout and not
#                         yet on the default branch
#
# What is known, and what is assumed. Known, from GitHub's documentation: the sentence
# above; that the call sets the state to `active`; that a token with "Actions: write" may
# make it, the token of a job among them. Assumed: that enabling a workflow that is active
# starts its sixty days anew. GitHub does not write down what "repository activity" is, nor
# that this call is some. It is what the keep-alive actions people use do, and it costs
# nothing when it is wrong: then the schedules are switched off after sixty quiet days as
# without it, the next run of this script finds them `disabled_inactivity`, and switches
# them on again. A scheduled run of this script cannot be that next run, since its own
# schedule is off by then: that is what the guard is for, which has no schedule and so is
# never switched off, and runs this at every push to the default branch, at every release,
# and by hand.
#
# Status: 0 every scheduled workflow is active, or was left off by a person; 1 one of them
# is not active after this ran; 2 usage, or it could not look or could not write.
set -eu

me=keep-schedules.sh
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

usage() {
    echo "usage: scripts/keep-schedules.sh [--print | --list | --self-test]" >&2
    exit 2
}

# ---- scheduled DIR > the workflows under DIR/.github/workflows whose `on:` has a
# `schedule:`, as GitHub names them: .github/workflows/NAME.yml.
scheduled() {
    for file in "$1"/.github/workflows/*.yml "$1"/.github/workflows/*.yaml; do
        [ -f "$file" ] || continue
        if awk '
            /^on:[[:space:]]*$/ { on = 1; next }
            on && /^[^[:space:]#]/ { on = 0 }
            on && /^  schedule:[[:space:]]*(#.*)?$/ { found = 1 }
            END { exit found ? 0 : 1 }
        ' "$file"; then
            echo ".github/workflows/${file##*/}"
        fi
    done
}

# ---- states > "PATH STATE ID" for every workflow GitHub knows of the repository.
states() {
    gh api --paginate "repos/$GH_REPO/actions/workflows?per_page=100" \
        --jq '.workflows[] | "\(.path) \(.state) \(.id)"' || cannot "GitHub did not say which workflows $GH_REPO has"
}

keep() {
    how=$1
    command -v gh > /dev/null 2>&1 || cannot "needs gh"
    [ -n "${GH_REPO:-}" ] || cannot "GH_REPO is not set (owner/name)"
    work=$(mktemp -d "${TMPDIR:-/tmp}/keep-schedules.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM
    scheduled "$root" > "$work/scheduled"
    states > "$work/states"
    [ -s "$work/states" ] || cannot "GitHub named no workflow of $GH_REPO"
    # What is looked after: what the checkout schedules, and what GitHub switched off.
    {
        cat "$work/scheduled"
        awk '$2 == "disabled_inactivity" { print $1 }' "$work/states"
    } | LC_ALL=C sort -u > "$work/ours"
    : > "$work/enabled"
    bad=0
    while read -r path; do
        line=$(awk -v path="$path" '$1 == path' "$work/states" | head -n 1)
        if [ -z "$line" ]; then
            echo "$path: GitHub does not know it yet (it is not on the default branch); nothing to do"
            continue
        fi
        state=$(echo "$line" | cut -d ' ' -f 2)
        id=$(echo "$line" | cut -d ' ' -f 3)
        case $id in *[!0-9]* | '') cannot "GitHub gave '$id' for the id of $path" ;; esac
        case $state in
            active | disabled_inactivity)
                if [ "$how" = print ]; then
                    echo "would run: gh api -X PUT repos/$GH_REPO/actions/workflows/$id/enable"
                else
                    gh api -X PUT "repos/$GH_REPO/actions/workflows/$id/enable" > /dev/null ||
                        cannot "could not enable $path (does the token have Actions: write?)"
                fi
                echo "$path" >> "$work/enabled"
                if [ "$state" = active ]; then
                    echo "$path: active, and enabled again"
                else
                    echo "$path: GitHub had switched it off for inactivity; it is on again"
                    if [ -n "${GITHUB_ACTIONS:-}" ]; then
                        echo "::warning title=A schedule was off::GitHub had switched $path off for inactivity. It is enabled again; what it would have said meanwhile, it says at its next run."
                    fi
                fi
                ;;
            disabled_manually)
                echo "$path: switched off by a person; left alone"
                if [ -n "${GITHUB_ACTIONS:-}" ]; then
                    echo "::warning title=A schedule is off::$path was switched off by hand, and is left off. Actions, the workflow, \"Enable workflow\" switches it on."
                fi
                ;;
            *)
                echo "$path: in the state '$(printf '%s' "$state" | tr -c 'a-z_' '?')', which this script does not enable"
                bad=1
                ;;
        esac
    done < "$work/ours"
    if [ "$how" = run ] && [ -s "$work/enabled" ]; then
        states > "$work/after"
        while read -r path; do
            state=$(awk -v path="$path" '$1 == path { print $2; exit }' "$work/after")
            if [ "$state" != active ]; then
                echo "$path: enabled, and GitHub still says '$(printf '%s' "$state" | tr -c 'a-z_' '?')'"
                bad=1
            fi
        done < "$work/enabled"
    fi
    count=$(wc -l < "$work/enabled" | tr -d ' ')
    if [ "$bad" -ne 0 ]; then
        echo "$me: not every scheduled workflow of $GH_REPO is active" >&2
        if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$me: not every scheduled workflow of $GH_REPO is active (see the lines above)"; fi
        return 1
    fi
    if [ "$how" = print ]; then
        echo "$count scheduled workflows would be enabled"
    else
        echo "$count scheduled workflows enabled, and active"
    fi
}

# ---- --self-test: the script against a `gh` that answers from files.
self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/keep-schedules-test.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM
    fail() { echo "$me --self-test: $*" >&2; exit 1; }

    # A `gh` that knows `api`: the list of workflows, from the file GH_STATES names, and the
    # call that enables one, which it writes down and, unless GH_STUCK is set, carries out.
    mkdir "$dir/bin"
    cat > "$dir/bin/gh" << 'GH'
#!/bin/sh
echo "$*" >> "$GH_LOG"
case "$*" in
    "api --paginate repos/o/r/actions/workflows?per_page=100 "*) cat "$GH_STATES" ;;
    "api -X PUT repos/o/r/actions/workflows/"*"/enable")
        [ -z "${GH_REFUSES:-}" ] || { echo "HTTP 403: Resource not accessible by integration" >&2; exit 1; }
        id=${4#repos/o/r/actions/workflows/}
        id=${id%/enable}
        if [ -z "${GH_STUCK:-}" ]; then
            awk -v id="$id" '$3 == id { $2 = "active" } { print }' "$GH_STATES" > "$GH_STATES.new"
            mv "$GH_STATES.new" "$GH_STATES"
        fi
        ;;
    *) echo "gh: not what the stand-in knows: $*" >&2; exit 1 ;;
esac
GH
    chmod 755 "$dir/bin/gh"

    # What has a schedule, read from a tree written here: a schedule under `on:`, one that
    # is only named in a comment or in a step, and a file with no `on:` block of that shape.
    tree=$dir/tree
    mkdir -p "$tree/.github/workflows"
    printf 'name: A\non:\n  schedule:\n    - cron: "1 2 * * *"\n  workflow_dispatch:\njobs: {}\n' > "$tree/.github/workflows/a.yml"
    printf 'name: B\n# schedule: none\non:\n  push:\njobs:\n  schedule:\n    steps: []\n' > "$tree/.github/workflows/b.yml"
    printf 'name: C\non:\n  workflow_dispatch:\n  schedule: # weekly\n    - cron: "1 2 * * 0"\n' > "$tree/.github/workflows/c.yaml"
    printf 'name: D\non: [push]\n' > "$tree/.github/workflows/d.yml"
    got=$(scheduled "$tree" | tr '\n' ' ')
    [ "$got" = ".github/workflows/a.yml .github/workflows/c.yaml " ] || fail "the scheduled workflows of the tree: '$got'"
    # And of this checkout: each one this repository is known to schedule.
    scheduled "$root" > "$dir/ours"
    for name in models.yml blood.yml crt.yml tools.yml fuzz.yml schedules.yml; do
        grep -q -x -F ".github/workflows/$name" "$dir/ours" || fail "--list does not name $name, which has a schedule"
    done
    for name in ci.yml release-crt.yml schedules-guard.yml; do
        if grep -q -x -F ".github/workflows/$name" "$dir/ours"; then fail "--list names $name, which has no schedule"; fi
    done
    echo "ok: the scheduled workflows are read from the checkout ($(wc -l < "$dir/ours" | tr -d ' ') of them)"

    # The states GitHub gives: every scheduled workflow of the checkout active but one,
    # which is off for inactivity; one off by hand; one GitHub switched off that the
    # checkout does not have; one that is not scheduled at all.
    seed() {
        id=100
        {
            while read -r path; do
                id=$((id + 1))
                case $path in
                    */fuzz.yml) echo "$path disabled_inactivity $id" ;;
                    */tools.yml) echo "$path ${1:-disabled_manually} $id" ;;
                    */schedules.yml) ;;
                    *) echo "$path active $id" ;;
                esac
            done < "$dir/ours"
            echo ".github/workflows/old.yml disabled_inactivity 900"
            echo ".github/workflows/ci.yml active 901"
        } > "$dir/states"
        : > "$dir/asked"
    }
    run() {
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_STATES="$dir/states" GH_REPO=o/r GITHUB_ACTIONS='' \
            "$root/scripts/keep-schedules.sh" "$@" > "$dir/said" 2> "$dir/err"
    }

    seed
    run || fail "a run with one schedule off for inactivity ended with $?: $(cat "$dir/said" "$dir/err")"
    grep -q -F 'fuzz.yml: GitHub had switched it off for inactivity; it is on again' "$dir/said" || fail "fuzz.yml was not said to be on again"
    grep -q -F 'old.yml: GitHub had switched it off for inactivity; it is on again' "$dir/said" || fail "a workflow GitHub switched off, and the checkout lacks, was left off"
    grep -q -F 'tools.yml: switched off by a person; left alone' "$dir/said" || fail "a workflow switched off by hand was not left alone"
    grep -q -F 'schedules.yml: GitHub does not know it yet' "$dir/said" || fail "a workflow GitHub does not know was not said"
    grep -q -F 'models.yml: active, and enabled again' "$dir/said" || fail "an active workflow was not enabled again"
    if grep -q -e '/901/enable' -e "/$(awk '$1 ~ /tools.yml$/ { print $3 }' "$dir/states")/enable" "$dir/asked"; then
        fail "a workflow with no schedule, or one switched off by hand, was enabled"
    fi
    if grep -q 'disabled_inactivity' "$dir/states"; then fail "a workflow is still off for inactivity"; fi
    grep -q 'disabled_manually' "$dir/states" || fail "the workflow switched off by hand was switched on"
    echo "ok: active and inactive schedules are enabled, one switched off by hand is left alone"

    seed
    cp "$dir/states" "$dir/before"
    run --print || fail "--print ended with $?"
    cmp -s "$dir/states" "$dir/before" || fail "--print changed a state"
    if grep -q -e '-X PUT' "$dir/asked"; then fail "--print made a call that writes"; fi
    grep -q -F 'would run: gh api -X PUT repos/o/r/actions/workflows/900/enable' "$dir/said" || fail "--print did not print the call"
    echo "ok: --print writes nothing"

    seed
    status=0
    GH_STUCK=1 run || status=$?
    [ "$status" -eq 1 ] || fail "a workflow that stays off: status $status, not 1"
    grep -q -F "fuzz.yml: enabled, and GitHub still says 'disabled_inactivity'" "$dir/said" || fail "a workflow that stays off was not named"
    echo "ok: a workflow that is still off after the call fails the run"

    seed disabled_fork
    status=0
    run || status=$?
    [ "$status" -eq 1 ] || fail "a state the script does not know: status $status, not 1"
    grep -q -F "tools.yml: in the state 'disabled_fork', which this script does not enable" "$dir/said" || fail "an unknown state was not named"
    echo "ok: a state the script does not know fails the run"

    seed
    status=0
    GH_REFUSES=1 run || status=$?
    [ "$status" -eq 2 ] || fail "a token that may not write: status $status, not 2"
    grep -q -F 'could not enable' "$dir/err" || fail "a refused call was not said"
    echo "ok: a token that may not enable is said, with status 2"

    echo "$me --self-test: passed"
}

case ${1:-} in
    '') [ "$#" -eq 0 ] || usage; keep run ;;
    --print) [ "$#" -eq 1 ] || usage; keep print ;;
    --list) [ "$#" -eq 1 ] || usage; scheduled "$root" ;;
    --self-test) [ "$#" -eq 1 ] || usage; self_test ;;
    *) usage ;;
esac
