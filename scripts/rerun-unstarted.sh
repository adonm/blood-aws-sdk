#!/bin/sh
# Runs the failed jobs of a workflow run again when the run failed for want of a runner,
# and only then. GitHub's hosted runners for macOS on arm64 are short at times: a job waits
# fifteen minutes, is ended as "cancelled" without having run a step ("The job was not
# acquired by Runner of type hosted even after multiple attempts"), and the run is red
# though nothing of the repository failed. Until 1.7.0 a person then ran the failed jobs
# again by hand. .github/workflows/rerun.yml runs this when a run of one of the workflows
# it lists has ended.
#
#   scripts/rerun-unstarted.sh RUN
#       Reads the run and the jobs of its last attempt, decides (below), and when the
#       decision is to run it again, does: `POST
#       /repos/{owner}/{repo}/actions/runs/RUN/rerun-failed-jobs`, which runs the jobs that
#       failed or were cancelled, and what depends on them. RUN is the number of the run.
#       Needs `gh`, GH_TOKEN (Actions: write) and GH_REPO.
#   scripts/rerun-unstarted.sh --print RUN
#       Decides, says why, and prints the call in place of making it. Reads only.
#   scripts/rerun-unstarted.sh --self-test
#       Runs the above against a `gh` that stands in for GitHub. Asks nobody.
#
# The decision. A run is run again when all of this holds:
#
#   1. it is over, as a failure or as cancelled;
#   2. this was not its last allowed attempt: a run has at most RERUN_MOST attempts, 5
#      unless said otherwise, the first one counted, so it is run again at most 4 times;
#   3. no job ran a step that failed or was cancelled. A job that is not a success is one
#      of three kinds here:
#        not started   it has no step at all;
#        set-up only   its first step, "Set up job", failed, and no other step ran: the
#                      runner was there and could not begin. Run again once, not more;
#        a gate        a job that only reports the others, by its name (GATES below: the
#                      job "CI" of ci.yml), and that failed because one of them did;
#      any other job that failed or was cancelled ran something, and that is for a person;
#   4. nobody cancelled it. GitHub writes on a job why it ended, as an annotation, and a
#      job that was not started is read for these: "The run was canceled by @someone", and
#      "Canceling since a higher priority waiting request for <group> exists", which is a
#      newer push taking the place of the run. One of them on any job, and the run is left;
#   5. there is a sign that a runner was missing: the annotation "The job was not acquired
#      by Runner" on a job that was not started, or a job that failed in "Set up job".
#
# What rule 4 cannot tell. When the annotations cannot be read (GitHub serves them to anybody for a
# public repository; a private one needs "Checks: read"), a job that was not started is
# taken to have had no runner when it was queued and waited 14 minutes or more: GitHub
# gives up after 15. A person who cancels a run at that very moment is then taken for a
# missing runner, and the run is run again: that is the one case this cannot tell.
#
# It reads nothing of the run but what GitHub's API says of it, and runs nothing of it: the
# names of the jobs are printed, with every character that is no letter, digit or plain
# punctuation replaced, and are compared with the names in GATES.
#
# Status: 0 it decided, whichever way, and when it was to run the jobs again, they are
# queued; 2 usage, or it could not look or could not write.
set -eu

me=rerun-unstarted.sh
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

# The jobs that only report the others: the path of the workflow, a bar, the name of the job.
GATES='.github/workflows/ci.yml|CI'
# How long a job that got no runner has waited at least, in seconds, when no annotation says it.
WAITED=840

usage() {
    echo "usage: scripts/rerun-unstarted.sh [--print] RUN | --self-test" >&2
    exit 2
}

# plain < text > the same on one line, with nothing in it that a log or a summary reads.
plain() {
    tr -c 'A-Za-z0-9 .,:()/_=+@-' '?' | cut -c1-120
}

decide() {
    how=$1
    run=$2
    case $run in *[!0-9]* | '') usage ;; esac
    most=${RERUN_MOST:-5}
    case $most in *[!0-9]* | '') cannot "RERUN_MOST is '$most', which is no number" ;; esac
    command -v gh > /dev/null 2>&1 || cannot "needs gh"
    [ -n "${GH_REPO:-}" ] || cannot "GH_REPO is not set (owner/name)"
    work=$(mktemp -d "${TMPDIR:-/tmp}/rerun-unstarted.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM

    gh api "repos/$GH_REPO/actions/runs/$run" \
        --jq '[.status, (.conclusion // "none"), (.run_attempt | tostring), .path, .name] | @tsv' > "$work/run" ||
        cannot "GitHub did not say what the run $run is"
    tab=$(printf '\t')
    IFS=$tab read -r status conclusion attempt path name < "$work/run" || cannot "GitHub said nothing of the run $run"
    case $attempt in *[!0-9]* | '') cannot "GitHub gave '$attempt' for the attempt of the run $run" ;; esac
    name=$(printf '%s' "$name" | plain)
    path=$(printf '%s' "${path%%@*}" | plain)
    echo "run $run, \"$name\" ($path), attempt $attempt: $status, $conclusion"
    leave() {
        echo "left alone: $*"
        echo "decision: leave"
        exit 0
    }
    [ "$status" = completed ] || leave "the run is not over"
    case $conclusion in
        failure | cancelled) ;;
        *) leave "the run did not fail and was not cancelled" ;;
    esac

    # One line a job that is no success: its id, how it ended, its runner (0 when it was
    # queued and got none, `none` when it was never queued), its kind, how long it took
    # from its making to its end, and its name.
    # shellcheck disable=SC2016
    gh api --paginate "repos/$GH_REPO/actions/runs/$run/attempts/$attempt/jobs?per_page=100" --jq '
        .jobs[]
        | select(.conclusion != "success" and .conclusion != "skipped" and .conclusion != "neutral" and .conclusion != null)
        | (.steps // []) as $steps
        | (if ($steps | length) == 0 then "unstarted"
           elif ([$steps[] | select(.number == 1 and .conclusion == "failure")] | length) == 1
                and ([$steps[] | select(.number != 1 and (.conclusion == "success" or .conclusion == "failure"))] | length) == 0
           then "setup"
           else "ran" end) as $kind
        | [(.id | tostring), .conclusion, ((.runner_id // "none") | tostring), $kind,
           ((try ((.completed_at | fromdateiso8601) - (.created_at | fromdateiso8601)) catch 0) | tostring),
           .name]
        | @tsv' > "$work/jobs" || cannot "GitHub did not say which jobs the run $run has"
    [ -s "$work/jobs" ] || leave "no job of it failed or was cancelled"

    real=0 unstarted=0 setup=0 gates=0 queued_long=0
    : > "$work/unstarted"
    while IFS=$tab read -r id how_ended runner kind took job; do
        case $id in *[!0-9]* | '') cannot "GitHub gave '$id' for the id of a job" ;; esac
        case $took in *[!0-9]*) took=0 ;; esac
        shown=$(printf '%s' "$job" | plain)
        case $kind in
            unstarted)
                unstarted=$((unstarted + 1))
                echo "$id" >> "$work/unstarted"
                if [ "$runner" = 0 ] && [ "${took:-0}" -ge "$WAITED" ]; then queued_long=$((queued_long + 1)); fi
                echo "  not started ($how_ended, after ${took:-0} s): $shown"
                ;;
            setup)
                setup=$((setup + 1))
                echo "  failed in its set-up, before any step of the workflow: $shown"
                ;;
            *)
                if printf '%s\n' "$GATES" | grep -q -x -F "$path|$job"; then
                    gates=$((gates + 1))
                    echo "  a gate, which reports the others: $shown"
                else
                    real=$((real + 1))
                    echo "  ran, and ended as $how_ended: $shown"
                fi
                ;;
        esac
    done < "$work/jobs"
    [ "$real" -eq 0 ] || leave "$real of its jobs ran a step and failed or were cancelled: that is for a person to read"
    [ $((unstarted + setup)) -gt 0 ] || leave "the only job that failed is one that reports the others, and none of them is missing"

    # Why each job that was not started ended, in GitHub's words.
    norunner=0 person=0 replaced=0 unread=0
    while read -r id; do
        if ! gh api "repos/$GH_REPO/check-runs/$id/annotations" --jq '.[].message' > "$work/why" 2> /dev/null < /dev/null; then
            unread=$((unread + 1))
            continue
        fi
        if grep -q -i -e 'cancell\{0,1\}ed by @' "$work/why"; then person=$((person + 1)); fi
        if grep -q -F -e 'higher priority waiting request' "$work/why"; then replaced=$((replaced + 1)); fi
        if grep -q -F -e 'was not acquired by Runner' "$work/why"; then norunner=$((norunner + 1)); fi
    done < "$work/unstarted"
    [ "$person" -eq 0 ] || leave "a person cancelled it"
    [ "$replaced" -eq 0 ] || leave "a newer run of the same branch took its place"
    if [ "$norunner" -gt 0 ]; then
        why="$norunner of its jobs got no runner, and no job ran a step that failed"
    elif [ "$setup" -gt 0 ]; then
        # Once only: a set-up that fails twice is more likely an action that cannot be
        # fetched or a workflow that is wrong than a runner that was unwell.
        [ "$attempt" -lt 2 ] || leave "$setup of its jobs failed in the set-up of the runner again, at attempt $attempt: that is run again once, and is for a person now"
        why="$setup of its jobs failed in the set-up of the runner, and no job ran a step that failed"
    elif [ "$unread" -gt 0 ] && [ "$queued_long" -gt 0 ]; then
        why="$queued_long of its jobs waited $WAITED s or more for a runner and ran nothing (GitHub did not say why they ended)"
    else
        leave "its jobs were not started, and nothing says that a runner was missing"
    fi
    if [ "$attempt" -ge "$most" ]; then
        if [ -n "${GITHUB_ACTIONS:-}" ]; then
            echo "::warning title=Not run again::The run $run ($name) failed for want of a runner at its attempt $attempt, the last of the $most this workflow gives a run. Run its failed jobs again by hand: gh run rerun $run --failed --repo $GH_REPO"
        fi
        leave "$why, but this was attempt $attempt of at most $most"
    fi
    echo "run again: $why (attempt $attempt of at most $most)"
    if [ "$how" = print ]; then
        echo "would run: gh api -X POST repos/$GH_REPO/actions/runs/$run/rerun-failed-jobs"
    else
        gh api -X POST "repos/$GH_REPO/actions/runs/$run/rerun-failed-jobs" > /dev/null ||
            cannot "could not run the failed jobs of $run again (does the token have Actions: write?)"
        echo "the failed jobs of the run $run are queued again"
    fi
    echo "decision: rerun"
}

# ---- --self-test: the script against a `gh` that answers from files.
self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/rerun-unstarted-test.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    trap 'exit 1' HUP INT QUIT PIPE TERM
    fail() { echo "$me --self-test: $*" >&2; exit 1; }
    command -v jq > /dev/null 2>&1 || fail "needs jq, which stands in for gh's --jq"

    # A `gh` that knows `api`: a path is answered from the file of that name under GH_DIR,
    # through jq when --jq is given, as gh does; a POST is written down.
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
        *) path=$1; shift ;;
    esac
done
if [ "$method" = POST ]; then
    [ -z "${GH_REFUSES:-}" ] || { echo "HTTP 403" >&2; exit 1; }
    exit 0
fi
file=$GH_DIR/$(printf '%s' "$path" | tr '/?=&' '____')
[ -f "$file" ] || { echo "HTTP 404: $path" >&2; exit 1; }
if [ -n "$filter" ]; then jq -r "$filter" "$file"; else cat "$file"; fi
GH
    chmod 755 "$dir/bin/gh"

    # put PATH < json: what the stand-in answers for PATH.
    put() { cat > "$dir/gh/$(printf '%s' "$1" | tr '/?=&' '____')"; }
    # a_run CONCLUSION ATTEMPT [PATH]: the run 7.
    a_run() {
        rm -rf "$dir/gh"
        mkdir "$dir/gh"
        echo "{\"status\":\"completed\",\"conclusion\":\"$1\",\"run_attempt\":$2,\"path\":\"${3:-.github/workflows/ci.yml}\",\"name\":\"CI\"}" |
            put repos/o/r/actions/runs/7
        attempt=$2
    }
    the_jobs() { put "repos/o/r/actions/runs/7/attempts/$attempt/jobs?per_page=100"; }
    why() { put "repos/o/r/check-runs/$1/annotations"; }
    # The jobs GitHub showed for runs of this repository in December 2026.
    no_runner='{"id":11,"name":"macOS (arm64)","conclusion":"cancelled","runner_id":0,"steps":[],"created_at":"2026-12-28T15:30:52Z","completed_at":"2026-12-28T15:45:53Z"}'
    gate='{"id":12,"name":"CI","conclusion":"failure","runner_id":1000038822,"steps":[{"number":1,"name":"Set up job","conclusion":"success"},{"number":2,"name":"Every job succeeded","conclusion":"failure"},{"number":3,"name":"Complete job","conclusion":"success"}],"created_at":"2026-12-28T15:45:53Z","completed_at":"2026-12-28T15:45:58Z"}'
    passed='{"id":13,"name":"Check, test, lint","conclusion":"success","runner_id":5,"steps":[{"number":1,"name":"Set up job","conclusion":"success"}],"created_at":"2026-12-28T15:30:52Z","completed_at":"2026-12-28T15:40:52Z"}'
    broke='{"id":14,"name":"Examples against AWS Emulator","conclusion":"failure","runner_id":6,"steps":[{"number":1,"name":"Set up job","conclusion":"success"},{"number":11,"name":"A client","conclusion":"failure"}],"created_at":"2026-12-28T15:30:52Z","completed_at":"2026-12-28T15:40:52Z"}'
    never_queued='{"id":15,"name":"Attach","conclusion":"cancelled","runner_id":null,"steps":[],"created_at":"2026-12-27T20:49:37Z","completed_at":"2026-12-27T20:49:37Z"}'
    cut_short='{"id":16,"name":"Install and link","conclusion":"cancelled","runner_id":0,"steps":[],"created_at":"2026-12-27T20:48:39Z","completed_at":"2026-12-27T20:49:36Z"}'
    set_up='{"id":17,"name":"Linux (arm64)","conclusion":"failure","runner_id":9,"steps":[{"number":1,"name":"Set up job","conclusion":"failure"},{"number":2,"name":"Run actions/checkout","conclusion":"skipped"},{"number":9,"name":"Complete job","conclusion":"skipped"}],"created_at":"2026-12-28T15:30:52Z","completed_at":"2026-12-28T15:31:02Z"}'
    not_acquired='[{"annotation_level":"failure","message":"The job was not acquired by Runner of type hosted even after multiple attempts"},{"annotation_level":"notice","message":"Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."}]'

    run() {
        status=0
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_DIR="$dir/gh" GH_REPO=o/r GITHUB_ACTIONS='' \
            "$root/scripts/rerun-unstarted.sh" "$@" > "$dir/said" 2> "$dir/err" || status=$?
    }
    # expect WHAT DECISION WORDS: the last run decided so, said WORDS, and posted or not.
    expect() {
        [ "$status" -eq 0 ] || fail "$1: status $status: $(cat "$dir/said" "$dir/err")"
        grep -q -x "decision: $2" "$dir/said" || fail "$1: not '$2': $(cat "$dir/said")"
        grep -q -F -e "$3" "$dir/said" || fail "$1: did not say '$3': $(cat "$dir/said")"
        if [ "$2" = rerun ]; then
            grep -q -x -F 'api -X POST repos/o/r/actions/runs/7/rerun-failed-jobs' "$dir/asked" || fail "$1: the jobs were not run again"
        elif grep -q -e '-X POST' "$dir/asked"; then
            fail "$1: the jobs were run again"
        fi
        echo "ok: $1: $2"
    }

    a_run failure 1; echo "{\"jobs\":[$no_runner,$gate,$passed]}" | the_jobs; echo "$not_acquired" | why 11
    : > "$dir/asked"; run 7
    expect "a job got no runner, and the gate failed for it" rerun "1 of its jobs got no runner"

    : > "$dir/asked"; run --print 7
    [ "$status" -eq 0 ] || fail "--print: status $status"
    grep -q -x -F 'would run: gh api -X POST repos/o/r/actions/runs/7/rerun-failed-jobs' "$dir/said" || fail "--print did not print the call"
    if grep -q -e '-X POST' "$dir/asked"; then fail "--print made the call"; fi
    echo "ok: --print reads, and writes nothing"

    a_run failure 5; echo "{\"jobs\":[$no_runner,$gate]}" | the_jobs; echo "$not_acquired" | why 11
    : > "$dir/asked"; run 7
    expect "the fifth attempt" leave "this was attempt 5 of at most 5"
    : > "$dir/asked"; RERUN_MOST=6 run 7
    expect "the fifth attempt of six" rerun "attempt 5 of at most 6"

    a_run failure 2; echo "{\"jobs\":[$no_runner,$broke,$gate]}" | the_jobs; echo "$not_acquired" | why 11
    : > "$dir/asked"; run 7
    expect "a job got no runner and another failed in a step" leave "1 of its jobs ran a step and failed"

    a_run failure 1; echo "{\"jobs\":[$gate,$passed]}" | the_jobs
    : > "$dir/asked"; run 7
    expect "the gate alone failed" leave "none of them is missing"

    a_run failure 1 .github/workflows/website.yml; echo "{\"jobs\":[$no_runner,$gate]}" | the_jobs; echo "$not_acquired" | why 11
    : > "$dir/asked"; run 7
    expect "a job named as the gate, in another workflow" leave "1 of its jobs ran a step and failed"

    a_run cancelled 4 .github/workflows/release-crt.yml; echo "{\"jobs\":[$cut_short,$never_queued]}" | the_jobs
    echo '[{"annotation_level":"failure","message":"The run was canceled by @someone."}]' | why 16; echo '[]' | why 15
    : > "$dir/asked"; run 7
    expect "a run a person cancelled while a job waited" leave "a person cancelled it"

    a_run cancelled 1; echo "{\"jobs\":[$no_runner]}" | the_jobs
    echo '[{"annotation_level":"failure","message":"Canceling since a higher priority waiting request for ci-refs/heads/x exists"}]' | why 11
    : > "$dir/asked"; run 7
    expect "a run a newer push replaced" leave "a newer run of the same branch took its place"

    a_run cancelled 1 .github/workflows/release-crt.yml; echo "{\"jobs\":[$no_runner,$never_queued]}" | the_jobs
    echo "$not_acquired" | why 11; echo '[]' | why 15
    : > "$dir/asked"; run 7
    expect "a cancelled run without a gate, whose job got no runner" rerun "1 of its jobs got no runner"

    a_run failure 1; echo "{\"jobs\":[$set_up,$gate]}" | the_jobs
    : > "$dir/asked"; run 7
    expect "a job that failed in Set up job" rerun "failed in the set-up of the runner"
    a_run failure 2; echo "{\"jobs\":[$set_up,$gate]}" | the_jobs
    : > "$dir/asked"; run 7
    expect "a job that failed in Set up job twice" leave "is for a person now"

    # Without annotations: a job that waited its fifteen minutes is run again, one that
    # was cut short after a minute is not.
    a_run failure 1; echo "{\"jobs\":[$no_runner,$gate]}" | the_jobs
    : > "$dir/asked"; run 7
    expect "no annotation can be read, and the job waited 901 s" rerun "waited 840 s or more"
    a_run cancelled 1; echo "{\"jobs\":[$cut_short]}" | the_jobs
    : > "$dir/asked"; run 7
    expect "no annotation can be read, and the job waited 57 s" leave "nothing says that a runner was missing"
    a_run cancelled 1; echo "{\"jobs\":[$cut_short]}" | the_jobs; echo '[]' | why 16
    : > "$dir/asked"; run 7
    expect "a job that was not started, with no word of why" leave "nothing says that a runner was missing"

    a_run success 1
    : > "$dir/asked"; run 7
    expect "a run that passed" leave "did not fail"

    # A name GitHub gives is printed without what a log would read.
    a_run failure 1
    # shellcheck disable=SC2016
    printf '%s\n' '{"jobs":[{"id":11,"name":"x\n::error::`$(id)`","conclusion":"cancelled","runner_id":0,"steps":[],"created_at":"2026-12-28T15:30:52Z","completed_at":"2026-12-28T15:45:53Z"}]}' | the_jobs
    echo "$not_acquired" | why 11
    : > "$dir/asked"; run 7
    expect "a job with a name that is no name" rerun "1 of its jobs got no runner"
    # shellcheck disable=SC2016
    if grep -q -e '^::' -e '`' -e '\$(' "$dir/said"; then fail "the name of a job reached the output as it was: $(cat "$dir/said")"; fi

    a_run failure 1; echo "{\"jobs\":[$no_runner]}" | the_jobs; echo "$not_acquired" | why 11
    : > "$dir/asked"; GH_REFUSES=1 run 7
    [ "$status" -eq 2 ] || fail "a token that may not write: status $status, not 2"
    echo "ok: a refused call is status 2"
    run abc
    [ "$status" -eq 2 ] || fail "a run that is no number: status $status, not 2"
    run 8
    [ "$status" -eq 2 ] || fail "a run GitHub does not know: status $status, not 2"
    echo "ok: a run that is no number, or unknown, is status 2"

    echo "$me --self-test: passed"
}

case ${1:-} in
    --self-test) [ "$#" -eq 1 ] || usage; self_test ;;
    --print) [ "$#" -eq 2 ] || usage; decide print "$2" ;;
    '' | -*) usage ;;
    *) [ "$#" -eq 1 ] || usage; decide run "$1" ;;
esac
