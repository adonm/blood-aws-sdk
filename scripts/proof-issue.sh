#!/bin/sh
# Says how a scheduled run of the proof on AWS ended, in one GitHub issue: "AWS proof
# failed" (label `aws-proof`), which is opened or rewritten when a run failed and closed by
# the next run that passed. The last job of .github/workflows/aws-proof.yml runs it, for
# the runs a schedule started; a run started by hand is watched by whoever started it.
#
#   scripts/proof-issue.sh --jobs FILE [--out DIR]
#       FILE is the jobs of the run as GitHub lists them (`gh api
#       repos/OWNER/REPO/actions/runs/ID/attempts/N/jobs --paginate --jq '.jobs[]'`: one
#       object a job, with `name`, `conclusion` and `html_url`). Says whether the run
#       passed. When it did not, prints the title and the text of the issue.
#   scripts/proof-issue.sh --issue DIR
#       Makes the issues of the repository say what DIR says (the --out of a run above), as
#       scripts/watch-lib.sh keeps one issue. Needs `gh`, GH_TOKEN and GH_REPO. Run with
#       --print in place of --issue, it prints the `gh` commands and runs only those that
#       read.
#   scripts/proof-issue.sh --self-test
#       Runs both on jobs and a `gh` it writes itself: no network, no AWS.
#
# What a run is made of: the job "Which parts", one job a part, named as the part, and the
# job "Nothing is left", which deletes whatever any run left and fails when something is
# still there or when a service could not be asked whether something is. A run passed when
# every one of them succeeded.
#
# The last job is the one that may mean money. When it did not succeed, the issue says so
# before anything else, in capitals: the account is not known to be clean, and what was
# left running costs while it is there. aws-proof/README.md says how to look and delete by
# hand.
#
# PROOF_RUN_URL is linked in the text. DIR (--out) holds `state` (`current`: the run passed;
# `moved`: it did not), `summary`, and for `moved` the `title` and `body.md`. What comes
# from the list of jobs is in the text as the names of parts, which are held against the
# list below, as conclusions, which are held against GitHub's, and as addresses of jobs,
# which are held to their shape.
#
# Status: 0 it could say how the run ended, whatever that is; 1 the self-test failed;
# 2 usage, or it could not say: FILE is not a list of jobs, `gh` refused.
set -eu

me=proof-issue.sh
PREFIX='AWS proof failed'
LABEL=aws-proof
LABEL_COLOR=ff9900
LABEL_SAYS="A scheduled run of the proof on AWS failed (scripts/proof-issue.sh)"
ISSUE_CURRENT='The scheduled proof on AWS passed again'
PARTS='lambda events signing examples telemetry app credentials streams cloudfront elasticache rds transfer load services memorydb mrap refresh'
PLAN='Which parts'
SWEEP='Nothing is left'
OURS=https://github.com/guizmaii-opensource/blood-aws/blob/main

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
self=$0
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

usage() {
    {
        echo "usage: scripts/proof-issue.sh --jobs FILE [--out DIR]"
        echo "       scripts/proof-issue.sh --issue DIR | --print DIR"
        echo "       scripts/proof-issue.sh --self-test"
    } >&2
    exit 2
}

# ---- found FILE: fills $out from the jobs of FILE.
found() {
    command -v jq > /dev/null 2>&1 || cannot "jq is not installed"
    # NAME, a tab, CONCLUSION, a tab, ADDRESS: of the jobs that have a name and nothing else.
    jq -r 'select(type == "object" and (.name | type) == "string") | [.name, (.conclusion // "none"), (.html_url // "")] | @tsv' "$1" > "$work/jobs" 2> /dev/null ||
        cannot "$1 is not the jobs of a run, one object a job"
    tab=$(printf '\t')
    : > "$work/failed"
    plan=none
    sweep=none
    sweep_url=''
    parts=0
    while IFS="$tab" read -r name conclusion url; do
        case $conclusion in
            success | failure | cancelled | skipped | timed_out | neutral | action_required | stale | none) ;;
            *) conclusion=unknown ;;
        esac
        printf '%s\n' "$url" | grep -Eq '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/actions/runs/[0-9]+/job/[0-9]+$' || url=''
        case $name in
            "$PLAN") plan=$conclusion ;;
            "$SWEEP")
                sweep=$conclusion
                sweep_url=$url
                ;;
            *)
                # The name of a part, and no other job: this script's own is not a part.
                for part in $PARTS; do
                    if [ "$name" = "$part" ]; then
                        parts=$((parts + 1))
                        if [ "$conclusion" != success ]; then echo "$part|$conclusion|$url" >> "$work/failed"; fi
                    fi
                done
                ;;
        esac
    done < "$work/jobs"
    [ "$plan" != none ] || cannot "$1 has no job \"$PLAN\": it is not a run of the proof"
    if [ "$plan" = success ] && [ "$sweep" = success ] && [ ! -s "$work/failed" ] && [ "$parts" -gt 0 ]; then
        echo current > "$out/state"
        echo "$parts parts passed, and nothing is left in the account${PROOF_RUN_URL:+: $PROOF_RUN_URL}" > "$out/summary"
        return 0
    fi
    echo moved > "$out/state"
    echo "$PREFIX" > "$out/title"
    linked() {
        # linked WORDS ADDRESS
        if [ -n "$2" ]; then echo "[$1]($2)"; else echo "$1"; fi
    }
    {
        if [ "$sweep" != success ]; then
            echo "> [!CAUTION]"
            echo "> **THE AWS ACCOUNT IS NOT KNOWN TO BE CLEAN, AND WHAT IS LEFT IN IT MAY COST MONEY.**"
            case $sweep in
                failure) echo "> The last job of the run, $(linked "\"$SWEEP\"" "$sweep_url"), failed: something the proof made is still there, or a service could not be asked whether something is. Its log names each." ;;
                none | skipped) echo "> The last job of the run, \"$SWEEP\", did not run, so nothing looked for what the parts left." ;;
                *) echo "> The last job of the run, $(linked "\"$SWEEP\"" "$sweep_url"), did not run to its end (\`$sweep\`), so nothing says that what the parts made is gone." ;;
            esac
            echo "> **Look now**: \`aws-proof/teardown.sh --all\` with credentials of the account deletes what is left and lists what it could not ask about, and [the README of the proof]($OURS/aws-proof/README.md) says where to look by hand. The budget of the account writes when something costs, and that can be a day late."
            echo
        fi
        echo "The proof on AWS that a schedule starts every week (\`parts=quick\`, in us-east-1) did not pass${PROOF_RUN_URL:+: [the run]($PROOF_RUN_URL)}."
        echo
        if [ "$plan" != success ]; then
            echo "- **The run did not start its parts**: the job \"$PLAN\" ended as \`$plan\`. The variable \`AWS_PROOF_ROLE_ARN\` of the repository is not the ARN of an IAM role, or the workflow itself is broken."
        fi
        while IFS='|' read -r part conclusion url; do
            echo "- **$(linked "$part" "$url")** ended as \`$conclusion\`."
        done < "$work/failed"
        if [ "$plan" = success ] && [ ! -s "$work/failed" ] && [ "$parts" -gt 0 ]; then
            echo "- Every part passed: $parts of them. The run is red for its last job alone."
        fi
        if [ "$plan" = success ] && [ "$parts" -eq 0 ]; then
            echo "- **No part ran.**"
        fi
        if [ "$sweep" = success ]; then
            echo
            echo "The account is clean: the last job, $(linked "\"$SWEEP\"" "$sweep_url"), looked through every region a run works in and found nothing left."
        fi
        echo
        echo "A part that failed says nothing about the others, and may say something about AWS that day rather than about the library: the log of its job has the check that failed, and the artifact \`aws-proof-<part>\` the results, with the id of the account replaced. \`gh workflow run aws-proof.yml -f role-arn=... -f region=us-east-1 -f parts=<part>\` runs one part again. [The proof on AWS]($OURS/docs/project/aws-proof.md) says what each part shows."
        echo
        echo '---'
        echo
        echo "Written by \`scripts/proof-issue.sh\` on $(today). The next scheduled run rewrites this issue if it fails too, and closes it if it passes."
    } > "$out/body.md"
    {
        printf 'the scheduled proof on AWS failed'
        if [ -s "$work/failed" ]; then printf ': %s' "$(cut -d '|' -f 1 "$work/failed" | tr '\n' ' ' | sed 's/ $//')"; fi
        if [ "$sweep" != success ]; then printf '; THE ACCOUNT IS NOT KNOWN TO BE CLEAN'; fi
        echo
    } > "$out/summary"
}

self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/proof-issue.XXXXXX")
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
    job() { printf '{"name":"%s","conclusion":"%s","html_url":"%s"}\n' "$1" "$2" "${3:-https://github.com/o/r/actions/runs/5/job/$4}"; }
    said() {
        # said FILE: what --jobs FILE writes into $dir/out.
        rm -rf "$dir/out"
        PROOF_RUN_URL=https://github.com/o/r/actions/runs/5 sh "$self" --jobs "$1" --out "$dir/out" > "$dir/printed" 2>&1 || {
            echo "self-test: --jobs failed for $1" >&2
            sed 's/^/    /' "$dir/printed" >&2
            failed=1
        }
    }
    {
        job "$PLAN" success '' 1
        job lambda success '' 2
        job events success '' 3
        job "$SWEEP" success '' 4
        job "One issue says how a scheduled run ended" null '' 9
    } > "$dir/green"
    said "$dir/green"
    check "the state of a run that passed" "$dir/out/state" current
    check "the summary of a run that passed" "$dir/out/summary" '2 parts passed'

    # A part failed, one was cancelled, and the account is clean.
    {
        job "$PLAN" success '' 1
        job lambda failure '' 2
        job events success '' 3
        job telemetry cancelled 'javascript:alert(1)' 0
        job 'x](http://e) @someone' failure '' 7
        job "$SWEEP" success '' 4
    } > "$dir/red"
    said "$dir/red"
    check "the state of a run that failed" "$dir/out/state" moved
    check "the title" "$dir/out/title" 'AWS proof failed'
    # shellcheck disable=SC2016
    check "the text of a run that failed" "$dir/out/body.md" '- **[lambda](https://github.com/o/r/actions/runs/5/job/2)** ended as `failure`.' \
        '- **telemetry** ended as `cancelled`.' 'The account is clean' '[the run](https://github.com/o/r/actions/runs/5)'
    if grep -q -e 'NOT KNOWN TO BE CLEAN' -e 'javascript' -e 'someone' -e 'events' "$dir/out/body.md"; then
        echo "self-test: the text of a run whose last job passed shouts, or has what is no part and no address of a job" >&2
        sed 's/^/    /' "$dir/out/body.md" >&2
        failed=1
    fi

    # The last job failed: that is said first, whatever the parts did.
    {
        job "$PLAN" success '' 1
        job lambda success '' 2
        job "$SWEEP" failure '' 4
    } > "$dir/dirty"
    said "$dir/dirty"
    if [ "$(sed -n 2p "$dir/out/body.md")" != '> **THE AWS ACCOUNT IS NOT KNOWN TO BE CLEAN, AND WHAT IS LEFT IN IT MAY COST MONEY.**' ]; then
        echo "self-test: a last job that failed is not what the text starts with" >&2
        sed 's/^/    /' "$dir/out/body.md" >&2
        failed=1
    fi
    check "the text of a last job that failed" "$dir/out/body.md" '["Nothing is left"](https://github.com/o/r/actions/runs/5/job/4), failed' \
        'Every part passed: 1 of them' 'aws-proof/teardown.sh --all'
    check "the summary of a last job that failed" "$dir/out/summary" 'THE ACCOUNT IS NOT KNOWN TO BE CLEAN'
    # It did not run at all, or was cancelled.
    {
        job "$PLAN" success '' 1
        job lambda timed_out '' 2
        job "$SWEEP" cancelled '' 4
    } > "$dir/cut"
    said "$dir/cut"
    # shellcheck disable=SC2016
    check "the text of a last job that was cancelled" "$dir/out/body.md" 'NOT KNOWN TO BE CLEAN' 'did not run to its end (`cancelled`)' 'ended as `timed_out`'
    {
        job "$PLAN" failure '' 1
    } > "$dir/unplanned"
    said "$dir/unplanned"
    check "the text of a run that started no part" "$dir/out/body.md" 'did not start its parts' 'AWS_PROOF_ROLE_ARN' '"Nothing is left", did not run'
    # What is no list of jobs is refused.
    echo 'not json' > "$dir/bad"
    if sh "$self" --jobs "$dir/bad" --out "$dir/out" > /dev/null 2>&1; then
        echo "self-test: a file that is no list of jobs was taken" >&2
        failed=1
    fi
    job lambda failure '' 2 > "$dir/other"
    if sh "$self" --jobs "$dir/other" --out "$dir/out" > /dev/null 2>&1; then
        echo "self-test: the jobs of a run that is not the proof's were taken" >&2
        failed=1
    fi

    said "$dir/dirty"
    fake_gh "$dir"
    asked() {
        echo "$1" > "$dir/out/state"
        printf '%s' "$2" > "$dir/open"
        printf '%s' "$3" > "$dir/labels"
        : > "$dir/asked"
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_OPEN="$dir/open" GH_LABELS="$dir/labels" \
            sh "$self" --issue "$dir/out" > "$dir/said" 2>&1 || {
            echo "self-test: --issue failed for $1" >&2
            sed 's/^/    /' "$dir/said" >&2
            failed=1
        }
    }
    asked moved '' ''
    check "a first issue" "$dir/asked" 'label create aws-proof' "issue create --title AWS proof failed --label aws-proof --body-file $dir/out/body.md"
    asked moved '12
7
' 'aws-proof
'
    check "an issue that is open" "$dir/asked" 'issue close 7 --reason not planned' "issue edit 12 --title AWS proof failed --body-file $dir/out/body.md"
    if grep -q 'label create' "$dir/asked"; then
        echo "self-test: a label that is there was made again" >&2
        failed=1
    fi
    said "$dir/green"
    asked current '12
' ''
    check "a run that passed again" "$dir/asked" 'issue close 12 --reason completed --comment The scheduled proof on AWS passed again: 2 parts passed'
    asked current '' ''
    if grep -q 'issue close\|issue create\|issue edit' "$dir/asked"; then
        echo "self-test: a run that passed with no issue open wrote an issue" >&2
        failed=1
    fi

    [ "$failed" -eq 0 ] || exit 1
    echo "ok: proof-issue.sh says how a run ended, shouts when the account is not known to be clean, and keeps one issue"
}

out=''
jobs=''
while [ "$#" -gt 0 ]; do
    case $1 in
        --out)
            [ "$#" -ge 2 ] || usage
            out=$2
            shift 2
            ;;
        --jobs)
            [ "$#" -ge 2 ] || usage
            jobs=$2
            shift 2
            ;;
        --issue | --print)
            if [ "$#" -ne 2 ] || [ -n "$out" ] || [ -n "$jobs" ]; then usage; fi
            if [ "$1" = --issue ]; then issue "$2" run; else issue "$2" print; fi
            exit 0
            ;;
        --self-test)
            if [ "$#" -ne 1 ] || [ -n "$out" ] || [ -n "$jobs" ]; then usage; fi
            self_test
            exit 0
            ;;
        *) usage ;;
    esac
done
[ -n "$jobs" ] || usage
[ -f "$jobs" ] || cannot "there is no file $jobs"

work=$(mktemp -d "${TMPDIR:-/tmp}/proof-issue.XXXXXX")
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
found "$jobs"
if [ "$(cat "$out/state")" = moved ]; then
    echo "title: $(cat "$out/title")"
    echo
    cat "$out/body.md"
else
    cat "$out/summary"
fi
