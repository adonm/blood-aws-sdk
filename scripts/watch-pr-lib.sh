# What scripts/watch-blood.sh and scripts/watch-tools.sh share: how one pull request of a job
# is kept, from one branch that is the job's. It is read by those scripts after
# scripts/watch-lib.sh (`. scripts/watch-pr-lib.sh`) and is no command of its own. It is what
# scripts/watch-crt.sh does for the AWS Common Runtime, written once for the others.
#
# The caller sets:
#
#   me, PREFIX      as for scripts/watch-lib.sh
#   BRANCH          the branch, which is the job's and no one else's: deps/blood, deps/tools
#   PR_STARTS       the workflows to start on the branch once it is pushed: `ci.yml website.yml`
#   PR_CURRENT      what the comment says that closes the pull request when nothing is behind
#
# and these functions, which are called in the checkout, in this order:
#
#   pr_check DIR    holds DIR against the checkout and ends the script when it is not what a
#                   run of the caller wrote for this checkout. It sets `title`: the title is
#                   written from what was just held to its shape, never read from DIR.
#   pr_move DIR     makes the move in the checkout. It runs nothing that DIR holds.
#   pr_allowed PATH status 0 when the move may change PATH. Anything else that changed ends
#                   the script before a commit is made.
#   pr_message DIR  prints the lines of the commit message that follow the title.
#
# The pull request (bot_pr DIR HOW; HOW is `run` or `print`). DIR/state says which:
#
#   - `moved`: the move is made in the checkout and committed as github-actions[bot]. The
#     branch is made, or replaced by that one commit when its files are no longer those
#     (another release, or a default branch that went on); no other branch is pushed to.
#     The pull request is opened, or its title and text rewritten. When the branch was
#     pushed, or the pull request is new, the workflows of PR_STARTS are started on the
#     branch (`gh workflow run`), and a comment links their runs: a push made with the token
#     of a workflow starts no workflow by itself.
#   - `current`: an open pull request is closed with a comment, and the branch deleted.
#   - `waiting`: something is newer and nothing could be made of it yet (a release whose
#     files are not there). Nothing is pushed, opened or closed.
#   - A branch that holds a commit of somebody else is left as it is, in every case: a
#     person is at work on it. A pull request of the same title that a person closed
#     without merging is not opened again: the next release changes the title.
#
# shellcheck shell=sh disable=SC2154  # me, PREFIX, BRANCH and the rest are the caller's

BOT_NAME='github-actions[bot]'
BOT_EMAIL='41898282+github-actions[bot]@users.noreply.github.com'

# held_file FILE LIMIT WHAT: FILE is a file and no link, of LIMIT bytes at most.
held_file() {
    if [ -L "$1" ] || [ ! -f "$1" ]; then cannot "$3 is no file, or is a link"; fi
    [ "$(wc -c < "$1" | tr -d ' ')" -le "$2" ] || cannot "$3 is longer than $2 bytes"
}

bot_pr() {
    dir=$1
    how=$2
    base=${WATCH_BASE:-main}
    [ -f "$dir/state" ] || cannot "$dir is not what a run of this script wrote (no state in it)"
    held_file "$dir/state" 20 "$dir/state"
    state=$(cat "$dir/state")
    command -v gh > /dev/null 2>&1 || cannot "--pr needs gh"
    cd "$root" || cannot "no $root"
    would() {
        printf 'would run:'
        for word in "$@"; do
            case $word in
                *[!A-Za-z0-9_./:=+-]* | '') printf " '%s'" "$word" ;;
                *) printf ' %s' "$word" ;;
            esac
        done
        printf '\n'
    }
    act() {
        if [ "$how" = print ]; then would gh "$@"; else gh "$@" || cannot "gh $1 $2 failed"; fi
    }
    if [ "$state" = waiting ]; then
        echo "nothing to do yet: $(head -n 1 "$dir/summary" | cut -c1-300)"
        return 0
    fi
    number=$(gh pr list --head "$BRANCH" --state open --limit 10 --json number --jq 'sort_by(-.number) | .[0].number // empty') ||
        cannot "gh pr list failed"
    case $number in *[!0-9]*) cannot "gh pr list gave '$number' for a number" ;; esac
    remote=$(git ls-remote --heads origin "refs/heads/$BRANCH" | cut -f 1) || cannot "the repository did not say whether it has the branch $BRANCH"
    theirs=no
    if [ -n "$remote" ]; then
        is_commit "$remote" || cannot "the repository gave '$remote' for the branch $BRANCH"
        git fetch -q origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" || cannot "could not fetch the branch $BRANCH"
        # Every commit of the branch that the checkout does not have is the job's own, or
        # the branch is somebody's.
        if git log --format=%ae "HEAD..refs/remotes/origin/$BRANCH" | grep -qvxF "$BOT_EMAIL"; then theirs=yes; fi
    fi
    case $state in
        current)
            if [ -n "$number" ]; then
                act pr close "$number" --comment "$PR_CURRENT: $(head -n 1 "$dir/summary" | cut -c1-300 | tame)"
                echo "closed #$number: nothing is behind"
            fi
            if [ -n "$remote" ] && [ "$theirs" = yes ]; then
                echo "left the branch $BRANCH as it is: it holds a commit that is not this job's"
            elif [ -n "$remote" ]; then
                if [ "$how" = print ]; then would git push origin --delete "$BRANCH"; else
                    git push -q origin --delete "$BRANCH" || cannot "could not delete the branch $BRANCH"
                fi
                echo "deleted the branch $BRANCH"
            elif [ -z "$number" ]; then
                echo "nothing to do: nothing is behind, and there is no pull request and no branch"
            fi
            ;;
        moved)
            held_file "$dir/body.md" 65000 "the text in $dir"
            [ -s "$dir/body.md" ] || cannot "$dir has no text"
            # The text was written by the job that ran what it downloaded.
            tame_file "$dir/body.md"
            title=''
            pr_check "$dir"
            case $title in
                "$PREFIX "*) ;;
                *) cannot "the title does not start with '$PREFIX'" ;;
            esac
            if [ "$theirs" = yes ]; then
                echo "left the branch $BRANCH as it is: it holds a commit that is not this job's. Wanted now: $title"
                return 0
            fi
            if [ -z "$number" ]; then
                declined=$(gh pr list --head "$BRANCH" --state closed --limit 30 --json title,mergedAt \
                    --jq '.[] | select(.mergedAt == null) | .title') || cannot "gh pr list failed"
                if printf '%s\n' "$declined" | grep -qxF -- "$title"; then
                    echo "nothing to do: a pull request \"$title\" was closed without being merged, and is not opened again"
                    return 0
                fi
            fi
            pushed=no
            if [ "$how" = print ]; then
                would git commit --author "$BOT_NAME <$BOT_EMAIL>" -m "$title" -- "the move of $me --apply"
                would git push --force-with-lease="refs/heads/$BRANCH:$remote" origin "HEAD:refs/heads/$BRANCH" -- "unless the branch has those files already"
                head=${remote:-HEAD}
                pushed=yes
            else
                [ -z "$(git status --porcelain)" ] || cannot "the checkout has changes of its own: --pr commits in it"
                git checkout -q --detach || cannot "git checkout --detach failed"
                pr_move "$dir"
                git status --porcelain --untracked-files=all > "$work/changed" || cannot "git status failed"
                [ -s "$work/changed" ] || cannot "the move changed nothing in the checkout"
                # Each line is two letters, a space and a path. A path that git had to quote,
                # a file that is new or gone, a rename: none of them is a move.
                while IFS= read -r line; do
                    path=${line#???}
                    case $line in
                        ' M '*) ;;
                        *) cannot "the move did more to a file than change it: $line" ;;
                    esac
                    pr_allowed "$path" || cannot "the move changed $path, which is not a file it may change"
                    if [ -L "$path" ] || [ ! -f "$path" ]; then cannot "$path is no file, or is a link"; fi
                    git add -- "$path" || cannot "git add failed"
                done < "$work/changed"
                {
                    echo "$title"
                    echo
                    pr_message "$dir"
                } > "$work/message"
                git -c user.name="$BOT_NAME" -c user.email="$BOT_EMAIL" commit -q --author "$BOT_NAME <$BOT_EMAIL>" -F "$work/message" ||
                    cannot "git commit failed"
                head=$(git rev-parse HEAD)
                if [ -n "$remote" ] && [ "$(git rev-parse "HEAD^{tree}")" = "$(git rev-parse "$remote^{tree}")" ]; then
                    head=$remote
                    echo "the branch $BRANCH has those files already"
                else
                    git push -q --force-with-lease="refs/heads/$BRANCH:$remote" origin "HEAD:refs/heads/$BRANCH" ||
                        cannot "could not push the branch $BRANCH"
                    pushed=yes
                    echo "pushed $BRANCH at $head"
                fi
                # What the commit changes, said by the job that made it: the text above it
                # comes from the job that ran the release.
                {
                    echo
                    echo "### Every file this changes"
                    echo
                    echo "Listed by the job that pushed the commit, from the commit itself. The text above was written by the job that downloaded and ran the release, so hold it against this list and against the diff: a file that is replaced as a whole (a lock file, a file \`blood fmt\` rewrote) is not checked line by line by anything but you."
                    echo
                    # shellcheck disable=SC2016  # the backquotes are markdown
                    git diff --name-only HEAD^ HEAD | sed 's/^/- `/; s/$/`/'
                } >> "$dir/body.md"
            fi
            if [ -n "$number" ]; then
                act pr edit "$number" --title "$title" --body-file "$dir/body.md"
                echo "rewrote #$number: $title"
            elif [ "$how" = print ]; then
                would gh pr create --head "$BRANCH" --base "$base" --title "$title" --body-file "$dir/body.md"
                number=NUMBER
            else
                url=$(gh pr create --head "$BRANCH" --base "$base" --title "$title" --body-file "$dir/body.md" 2> "$work/gh.err") || {
                    cat "$work/gh.err" >&2
                    if grep -qi 'not permitted to create' "$work/gh.err"; then
                        cannot "GitHub Actions may not open pull requests in this repository. The branch $BRANCH is pushed. Switch on \"Allow GitHub Actions to create and approve pull requests\" (Settings, Actions, General, Workflow permissions), and run the workflow again"
                    fi
                    cannot "gh pr create failed"
                }
                number=${url##*/}
                case $number in *[!0-9]* | '') cannot "gh pr create gave '$url'" ;; esac
                pushed=yes
                echo "opened #$number: $title"
            fi
            if [ "$pushed" = yes ]; then
                # A push with the token of a workflow starts none: they are started by hand.
                said="Started on \`$(echo "$head" | cut -c1-7)\`, the commit of this branch:"
                for workflow in $PR_STARTS; do
                    act workflow run "$workflow" --ref "$BRANCH"
                    run=''
                    tries=0
                    while [ "$how" = run ] && [ -z "$run" ] && [ "$tries" -lt 8 ]; do
                        sleep "${WATCH_WAIT:-5}"
                        run=$(gh run list --workflow "$workflow" --branch "$BRANCH" --event workflow_dispatch --limit 5 --json url,headSha \
                            --jq "[.[] | select(.headSha == \"$head\")][0].url // empty") || run=''
                        tries=$((tries + 1))
                    done
                    case $run in
                        https://github.com/*/actions/runs/*) ;;
                        *) run="its run is the newest of the branch in the Actions page (\`gh workflow run $workflow --ref $BRANCH\`): no address of it was there to link yet" ;;
                    esac
                    said="$said
- \`$workflow\`: $run"
                done
                act pr comment "$number" --body "$said"
                echo "started $(echo "$PR_STARTS" | sed 's/ /, /g') on $BRANCH"
            fi
            ;;
        *) cannot "$dir/state says '$state'" ;;
    esac
}

# bot_pr_note > the paragraph every such pull request ends its checklist with: whose the
# checks are, and whose the branch is.
bot_pr_note() {
    echo "GitHub starts no workflow for a push or a pull request that a workflow made with its own token, so the checks below this text are those of the runs the job started on the branch (\`workflow_dispatch\`), which a comment links. GitHub also lists runs of the pull request itself that wait for an approval (\"action required\"): they are made for every pull request of a bot, need no approval, and would skip every job, since a pull request's own run is for forks only. A push by a person to this branch starts the workflows as any push does. This branch is the job's: it is replaced as a whole when another release appears or the default branch goes on, unless somebody else has committed to it, and then it is left alone."
}
