# What scripts/watch-blood.sh, scripts/watch-crt.sh, scripts/watch-models.sh and
# scripts/watch-tools.sh share: how the release tags of a repository are read, and how one
# issue is opened, rewritten and closed. It is read by those scripts
# (`. scripts/watch-lib.sh`) and is no command of its own. Each of them sets `me` first, and
# for `issue` also LABEL, PREFIX, LABEL_COLOR and LABEL_SAYS.
#
# A release tag is `v`, then two to four numbers with dots between them: v1.38, v1.7.16. Any
# other tag is not looked at, so a pre-release (v1.2.0-rc.1, v0.168.0-nightly.202612280211)
# is never "the latest", and a name that is more than a version reaches no file, no command
# and no text: what these scripts take from a repository they do not own is digits and dots,
# and commits of forty hexadecimal digits.
#
# shellcheck shell=sh disable=SC2154  # me, LABEL, PREFIX and the rest are the caller's

cannot() {
    echo "$me: $*" >&2
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$me: $*"; fi
    exit 2
}

# is_tag TEXT, is_commit TEXT: the two shapes above.
is_tag() {
    printf '%s\n' "$1" | grep -Eq '^v[0-9]{1,9}(\.[0-9]{1,9}){1,3}$'
}

is_commit() {
    printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{40}$'
}

# release_tags < what `git ls-remote --tags` printed > "KEY TAG COMMIT", oldest first. KEY is
# what the lines are sorted by: each number of the tag, eight digits wide. COMMIT is what
# the tag names: for an annotated tag, the commit of its `^{}` line.
release_tags() {
    awk '
        {
            sha = $1; name = $2
            if (sha !~ /^[0-9a-f]+$/ || length(sha) != 40) next
            if (sub(/^refs\/tags\//, "", name) != 1) next
            peeled = sub(/\^\{\}$/, "", name)
            if (name !~ /^v[0-9]+(\.[0-9]+)+$/) next
            n = split(substr(name, 2), part, ".")
            if (n < 2 || n > 4) next
            key = ""
            for (i = 1; i <= 4; i++) {
                if (i <= n && length(part[i]) > 9) next
                key = key sprintf("%09d", i <= n ? part[i] : 0) "."
            }
            if (peeled || !(name in commit)) commit[name] = sha
            keys[name] = key
        }
        END { for (name in keys) print keys[name], name, commit[name] }
    ' | LC_ALL=C sort
}

# remote_tags REPOSITORY > the same, asked of the repository. It ends the script when the
# repository does not answer, or has no release tag: both are "could not look".
remote_tags() {
    rt_raw=$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags "$1" 2> /dev/null) || cannot "$1 did not say which tags it has"
    rt_tags=$(printf '%s\n' "$rt_raw" | release_tags)
    [ -n "$rt_tags" ] || cannot "$1 has no release tag (v1.2.3)"
    printf '%s\n' "$rt_tags"
}

# after TAG < release_tags > the lines of the tags that are newer than TAG.
after() {
    awk -v tag="$1" '
        BEGIN {
            n = split(substr(tag, 2), part, ".")
            for (i = 1; i <= 4; i++) key = key sprintf("%09d", i <= n ? part[i] : 0) "."
        }
        $1 > key
    '
}

# today > the date, in UTC.
today() {
    date -u +%Y-%m-%d
}

# tame: what it reads, as text that does nothing but be read once GitHub shows it. The job
# that writes a pull request takes its text from a job that ran what it downloaded, so the
# text may say anything: no `@name` in it calls a person, and no "fixes #12" closes an issue
# when the pull request is merged. A character of no width is put after the `@` and inside
# the words GitHub reads as closing ones; nothing a reader sees changes.
tame() {
    gap=$(printf '\342\200\213')
    # A closing word at the start of a line or after a character no word has; `prefix` and
    # a path are left as they are.
    before='[^A-Za-z0-9_/.-]'
    sed -e "s/@\\([A-Za-z0-9]\\)/@$gap\\1/g" \
        -e "s/^\\([Cc]\\)\\([Ll][Oo][Ss][Ee]\\)/\\1$gap\\2/" \
        -e "s/^\\([Ff]\\)\\([Ii][Xx]\\)/\\1$gap\\2/" \
        -e "s/^\\([Rr]\\)\\([Ee][Ss][Oo][Ll][Vv][Ee]\\)/\\1$gap\\2/" \
        -e "s/\\(${before}[Cc]\\)\\([Ll][Oo][Ss][Ee]\\)/\\1$gap\\2/g" \
        -e "s/\\(${before}[Ff]\\)\\([Ii][Xx]\\)/\\1$gap\\2/g" \
        -e "s/\\(${before}[Rr]\\)\\([Ee][Ss][Oo][Ll][Vv][Ee]\\)/\\1$gap\\2/g"
}

# tame_file FILE: the same, of a file, in its place.
tame_file() {
    tame < "$1" > "$1.tamed" || cannot "could not read $1"
    cat "$1.tamed" > "$1" || cannot "could not write $1"
    rm -f "$1.tamed"
}

# fenced LIMIT < lines > a code block of at most LIMIT of them, the last ones: nothing in it
# is read as markdown, and a backquote in it cannot end it.
fenced() {
    echo '```text'
    sed -e 's/`/'"'"'/g' -e 's/[[:cntrl:]]//g' | cut -c1-300 | tail -n "$1"
    echo '```'
}

# ---- issue DIR HOW: makes the issues of the repository say what DIR says. HOW is `run` or
# `print`. At most one issue is open: the newest open one that has the label LABEL and a
# title that starts with PREFIX. For the state `moved` it is rewritten, title and text, or
# opened when there is none; an edit sends no notification. For `current` it is closed with
# a comment. Any older open one of that label and title is closed as replaced. The label is
# made when the repository has none of that name. scripts/watch-models.sh keeps its issue
# this way too, for the days when it cannot make a pull request. ISSUE_CURRENT, when the
# caller sets it, is what the closing comment says in place of "Nothing is newer than what is
# pinned"; a title may be PREFIX alone.
issue() {
    dir=$1
    how=$2
    [ -f "$dir/state" ] || cannot "$dir is not what a run of this script wrote (no state in it)"
    state=$(cat "$dir/state")
    command -v gh > /dev/null 2>&1 || cannot "--issue needs gh"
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
    open=$(gh issue list --state open --label "$LABEL" --limit 100 --json number,title \
        --jq "sort_by(-.number) | .[] | select(.title | startswith(\"$PREFIX\")) | .number") ||
        cannot "gh issue list failed"
    kept=''
    for number in $open; do
        case $number in *[!0-9]* | '') cannot "gh issue list gave '$number' for a number" ;; esac
        if [ -z "$kept" ]; then kept=$number; continue; fi
        act issue close "$number" --reason "not planned" --comment "Replaced by #$kept, which says where things are now."
    done
    case $state in
        current)
            if [ -n "$kept" ]; then
                act issue close "$kept" --reason completed --comment "${ISSUE_CURRENT:-Nothing is newer than what is pinned}: $(head -n 1 "$dir/summary" | cut -c1-300)"
                echo "closed #$kept: ${ISSUE_CURRENT:-the pin is current}"
            else
                echo "nothing to do: the pin is current and no issue is open"
            fi
            ;;
        moved)
            if [ ! -s "$dir/title" ] || [ ! -s "$dir/body.md" ]; then cannot "$dir has no title or no text"; fi
            title=$(head -n 1 "$dir/title")
            # The title was written by the job that looked. It is taken when it is what
            # that job writes: the prefix, then versions and the names of what is pinned.
            case $title in
                "$PREFIX" | "$PREFIX "*) ;;
                *) cannot "the title in $dir does not start with '$PREFIX'" ;;
            esac
            printf '%s\n' "${title#"$PREFIX"}" | grep -Eq '^[A-Za-z0-9 .,→-]{0,200}$' ||
                cannot "the title in $dir has more in it than names and versions"
            [ "$(wc -c < "$dir/body.md")" -le 65000 ] || cannot "the text in $dir is longer than an issue takes"
            if [ -n "$kept" ]; then
                act issue edit "$kept" --title "$title" --body-file "$dir/body.md"
                echo "rewrote #$kept: $title"
            else
                found=$(gh label list --search "$LABEL" --json name --jq ".[] | select(.name == \"$LABEL\") | .name") ||
                    cannot "gh label list failed"
                if [ -z "$found" ]; then
                    act label create "$LABEL" --color "$LABEL_COLOR" --description "$LABEL_SAYS"
                fi
                act issue create --title "$title" --label "$LABEL" --body-file "$dir/body.md"
                echo "opened: $title"
            fi
            ;;
        *) cannot "$dir/state says '$state'" ;;
    esac
}

# ---- fake_gh DIR: for a self-test, a `gh` in DIR/bin that answers `issue list`, `label list`
# and `pr list` from the files GH_OPEN, GH_LABELS and GH_PRS name, and writes down what it
# was asked in the file GH_LOG names.
fake_gh() {
    mkdir -p "$1/bin"
    cat > "$1/bin/gh" << 'GH'
#!/bin/sh
echo "$*" >> "$GH_LOG"
case "$1 $2" in
    "issue list") cat "$GH_OPEN" ;;
    "label list") cat "$GH_LABELS" ;;
    "pr list")
        case "$*" in
            *"--state open"*) cat "$GH_PRS" ;;
            *) cat "${GH_CLOSED:-/dev/null}" ;;
        esac
        ;;
    "pr create") echo "https://github.com/o/r/pull/7" ;;
    "run list") echo "https://github.com/o/r/actions/runs/1" ;;
esac
GH
    chmod 755 "$1/bin/gh"
}
