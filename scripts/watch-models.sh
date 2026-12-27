#!/bin/sh
# Says whether AWS's Smithy models (https://github.com/aws/api-models-aws) have moved past
# the commit this repository pins (COMMIT in scripts/fetch-models.sh), and what taking the
# newer models would do to the checked-in clients. It changes nothing in the checkout: what
# it finds is a title and a text for one GitHub issue, which it can also open, rewrite and
# close. .github/workflows/models.yml runs it once a day.
#
#   scripts/watch-models.sh [--out DIR]
#       Asks GitHub for the latest commit of the models' default branch. When it is the
#       pinned one, says so and ends. Otherwise fetches the models at both commits (into
#       $MODELS_WATCH_DIR, default ~/.cache/blood-aws/models-watch) and compares them.
#   scripts/watch-models.sh [--out DIR] --local OLD_MODELS NEW_MODELS
#       The same comparison of two `models` directories of this machine, and no network:
#       OLD_MODELS stands for the pinned models, NEW_MODELS for the latest. Prints the title
#       and the text of the issue. MODELS_OLD_COMMIT and MODELS_NEW_COMMIT name the two
#       commits in that text; without them it writes placeholders.
#   scripts/watch-models.sh --issue DIR
#       Makes the issues of the repository say what DIR says (the --out of a run above): see
#       "The issue" below. Needs `gh`, GH_TOKEN and GH_REPO. Run with --print in place of
#       --issue, it prints the `gh` commands and runs only those that read.
#   scripts/watch-models.sh --self-test
#       Runs the parts that need no models and no Blood on models it writes itself (a
#       whole --local run among them, for a checked-in service that went), and --issue
#       against a `gh` it writes itself.
#
# The comparison, and what is whose:
#
#   1. Counts, by reading every model of both directories (python3): the services, the
#      operations of each (its own and its resources', as docs/scripts/coverage.mjs counts
#      them), which services came or went, and which models changed. When no model changed,
#      it ends here: there is nothing to take.
#   2. Copies the files of this checkout into a scratch tree and runs scripts/generate.sh on
#      NEW_MODELS there: the repository's own generator writes the checked-in clients anew
#      and `blood check` type-checks the workspace with them. Needs Blood, as generate.sh.
#   3. scripts/check-models-update.sh --adds CHECKOUT TREE, which is the judge: its status
#      says whether the update only adds (a patch release may carry it) or changes or
#      removes something a program may name (a minor release). This script adds no rule of
#      its own to that.
#
# So "old" is always the clients as they are checked in. CI holds them to what the generator
# writes from the pinned models on every push; OLD_MODELS is read for the counts alone.
#
# DIR (--out; a temporary directory that is removed, without it) then holds:
#
#   state      `current` (the pin is the latest commit, or no model changed since) or `moved`
#   class      for `moved`: `same` (the checked-in clients come out as they are), `adds`,
#              `breaking`, `gone` (a service this repository has a client of is no longer
#              among the models: the text names it, and nothing is generated, since
#              scripts/generate.sh has no model to write that client from), or `failed`
#              (the generator refuses one of the newer models, the clients only gained
#              something and the workspace no longer type-checks, or the comparison
#              cannot read what was generated: the text has the end of the log)
#   title      for `moved`: AWS models moved: <pinned, 7 digits> → <latest, 7 digits>
#   body.md    for `moved`: the text of the issue, with the commands that apply the update
#   summary    one line, for a log
#   checks     for `moved`: `yes`, or `no` when the workspace did not type-check with the
#              newer clients (`breaking` then stands, and the text has the end of the log)
#              or, for `gone`, was not type-checked at all
#   counts.txt, generate.log, update.out    what the text was written from
#
# The issue (--issue). At most one issue is open: the newest open one that has the label
# `models` and a title that starts "AWS models moved:". For `moved` it is rewritten, title
# and text, or opened when there is none; an edit sends no notification, so a pin that
# stays behind for a month is one notification, not thirty. For `current` it is closed
# with a comment. Any older open one of that label and title is closed as replaced. The
# label is made when the repository has none of that name.
#
# What comes from the models (names of services, lines of the comparison, the end of a log)
# is put into the text inside code blocks only, and never into a command: a name in a model
# cannot mention a person, start a link or run anything. Each block is cut to a number of
# lines, and when the text is still more than an issue takes (GitHub: 65,536 characters) the
# longest blocks are cut further until it fits; the text says where, and that it was cut.
#
# Status: 0 it could say what it found, whatever that is (a breaking update, a generator
# that refuses a newer model and a checked-in service that went are findings, and the issue
# says them); 1 the self-test
# failed; 2 usage, or it could not look: no python3, no Blood, GitHub did not answer, a
# directory is no models directory, the checkout pins no commit, the generator did not
# build, crashed or was killed, `gh` refused.
#
# For later: the counting (python3 below) and the issue (`gh`) are the only parts that are
# this script's own, and both are small; the judging is check-models-update.sh's. A version
# in Blood would replace the counting with the generator's own reading of a model.
set -eu

me=watch-models.sh
REPO=https://github.com/aws/api-models-aws
PREFIX='AWS models moved:'
LABEL=models

usage() {
    {
        echo "usage: scripts/watch-models.sh [--out DIR]"
        echo "       scripts/watch-models.sh [--out DIR] --local OLD_MODELS NEW_MODELS"
        echo "       scripts/watch-models.sh --issue DIR | --print DIR"
        echo "       scripts/watch-models.sh --self-test"
    } >&2
    exit 2
}

cannot() {
    echo "$me: $*" >&2
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$me: $*"; fi
    exit 2
}

self=$0
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)

# ---- The counting. count MODELS_DIR > TSV: one line for each service, with the SHA-256 of
# its newest model and the number of its operations. A directory without a model laid out
# as scripts/generate.sh knows them stops it: generate.sh --all stops there too.
count() {
    python3 - "$1" <<'PY'
import hashlib, json, os, sys

LIFECYCLE = ('create', 'put', 'read', 'update', 'delete', 'list')


def newest(models, service):
    """The newest model of a service, as scripts/generate.sh picks it."""
    versions = os.path.join(models, service, 'service')
    found = None
    if os.path.isdir(versions):
        for version in sorted(os.listdir(versions)):
            inside = os.path.join(versions, version)
            if os.path.isdir(inside):
                for name in sorted(os.listdir(inside)):
                    if name.startswith(service + '-') and name.endswith('.json'):
                        found = os.path.join(inside, name)
    return found


def targets(node, key):
    return [e['target'] for e in node.get(key) or [] if isinstance(e, dict) and isinstance(e.get('target'), str)]


def operations(shapes, service):
    """The operations of a service: its own and, through its resources, theirs."""
    seen, owners, stack = set(), set(), [service]
    while stack:
        name = stack.pop()
        if name in owners:
            continue
        owners.add(name)
        owner = shapes.get(name)
        if not isinstance(owner, dict):
            continue
        seen.update(targets(owner, 'operations'))
        seen.update(targets(owner, 'collectionOperations'))
        for step in LIFECYCLE:
            target = (owner.get(step) or {}).get('target') if isinstance(owner.get(step), dict) else None
            if isinstance(target, str):
                seen.add(target)
        stack.extend(targets(owner, 'resources'))
    return len(seen)


models = sys.argv[1]
services = sorted(d for d in os.listdir(models) if os.path.isdir(os.path.join(models, d)))
if not services:
    sys.exit(f'no service under {models}')
for service in services:
    if not all(c.isalnum() or c in '-_.' for c in service):
        sys.exit(f'{models} has a directory whose name is not that of a service')
    path = newest(models, service)
    if path is None:
        sys.exit(f'no model at {models}/{service}/service/<version>/{service}-<version>.json')
    with open(path, 'rb') as f:
        raw = f.read()
    try:
        shapes = json.loads(raw).get('shapes') or {}
        ids = [k for k, v in shapes.items() if isinstance(v, dict) and v.get('type') == 'service']
    except (ValueError, AttributeError):
        ids = []
    # A model that cannot be read is counted with no operations and said: the generator
    # will have more to say about it.
    ops = operations(shapes, ids[0]) if len(ids) == 1 else -1
    print(f'{service}\t{hashlib.sha256(raw).hexdigest()}\t{ops}')
PY
}

# ---- compare OLD.tsv NEW.tsv CHECKED_IN > counts.txt. CHECKED_IN is the list of the
# services scripts/generate.sh generates into this checkout, one on a line.
compare() {
    python3 - "$1" "$2" "$3" <<'PY'
import sys


def read(path):
    out = {}
    with open(path) as f:
        for line in f:
            service, sha, ops = line.rstrip('\n').split('\t')
            out[service] = (sha, int(ops))
    return out


old, new = read(sys.argv[1]), read(sys.argv[2])
with open(sys.argv[3]) as f:
    checked_in = [line.strip() for line in f if line.strip()]
total = lambda m: sum(max(ops, 0) for _, ops in m.values())
came = sorted(set(new) - set(old))
went = sorted(set(old) - set(new))
changed = sorted(s for s in new if s in old and new[s][0] != old[s][0])
print(f'services\t{len(old)}\t{len(new)}')
print(f'operations\t{total(old)}\t{total(new)}')
print(f'models_changed\t{len(changed)}')
for s in came:
    print(f'new\t{s}\t{new[s][1]}')
for s in went:
    print(f'removed\t{s}\t{old[s][1]}')
for s in changed:
    print(f'changed\t{s}\t{old[s][1]}\t{new[s][1]}\t{"checked-in" if s in checked_in else "-"}')
for s in sorted(new):
    if new[s][1] < 0:
        print(f'unreadable\t{s}')
for s in checked_in:
    if s not in new:
        print(f'checked_in_gone\t{s}')
PY
}

# ---- text COUNTS CLASS: the title to $out/title, the text of the issue to $out/body.md.
text() {
    OLD_COMMIT=$old_commit NEW_COMMIT=$new_commit CLASS=$2 OUT=$out REPO=$REPO PREFIX=$PREFIX \
        RUN_URL=${MODELS_WATCH_RUN_URL:-} python3 - "$1" <<'PY'
import datetime, os, re, sys

env = os.environ
old, new, cls, out, repo = env['OLD_COMMIT'], env['NEW_COMMIT'], env['CLASS'], env['OUT'], env['REPO']
real = lambda c: re.fullmatch(r'[0-9a-f]{40}', c) is not None
short = lambda c: c[:7] if real(c) else c
link = lambda c: f'[`{short(c)}`]({repo}/commit/{c})' if real(c) else f'`{short(c)}`'

rows = [line.rstrip('\n').split('\t') for line in open(sys.argv[1])]
one = lambda key: next(r[1:] for r in rows if r[0] == key)
many = lambda key: [r[1:] for r in rows if r[0] == key]
n = lambda text: f'{int(text):,}'
plural = lambda count, word: f'{count} {word}' + ('' if count == 1 else 's')


# The most characters the text may have. GitHub takes 65,536 in an issue.
LIMIT = 60000


class Block(list):
    """The lines of one code block of the text, without its fences."""
    # Which end is kept when the block has to be cut for the text to fit: the end of a log
    # says more than its start, the start of a list as much as its end.
    keep = 'start'
    # How many of its lines were cut for the text to fit.
    cut = 0

    def lines(self):
        note = f'... {plural(self.cut, "line")} cut here for this text to fit in an issue: run the comparison to see all of them'
        inside = list(self) or ['(nothing)']
        if self.cut:
            inside = [note] + inside if self.keep == 'end' else inside + [note]
        return ['```text'] + inside + ['```']

    def size(self):
        return sum(len(line) + 1 for line in self)


def fenced(lines, limit=200, width=400, keep='start'):
    """Lines that came out of the models, as a code block: nothing in it is read as markdown."""
    lines = [line.replace('`', "'")[:width] for line in lines]
    more = len(lines) - limit
    if more > 0:
        lines = lines[:limit] + [f'... and {plural(more, "more line")}: run the comparison to see all of them']
    block = Block(lines)
    block.keep = keep
    return [block]


def rendered(body):
    lines = []
    for part in body:
        lines += part.lines() if isinstance(part, Block) else [part]
    return '\n'.join(lines) + '\n'


def fitted(body, limit):
    """The text of `body`, in at most `limit` characters: while it is longer, the longest
    code block loses lines, down to one, and says how many. Whether anything was cut."""
    text, cut = rendered(body), False
    while len(text) > limit:
        blocks = [part for part in body if isinstance(part, Block) and len(part) > 1]
        if not blocks:
            break
        longest = max(blocks, key=Block.size)
        # The note of the cut is a line of its own: room for it, the first time.
        over = len(text) - limit + (0 if longest.cut else 120)
        while over > 0 and len(longest) > 1:
            line = longest.pop(0) if longest.keep == 'end' else longest.pop()
            over -= len(line) + 1
            longest.cut += 1
        text, cut = rendered(body), True
    if len(text) > limit:
        # Every block is down to a line and it is still too long: the text itself is cut,
        # outside of a code block or with the block closed.
        text = text[:limit - 200]
        text = text[:text.rfind('\n') + 1]
        if sum(1 for line in text.split('\n') if line.startswith('```')) % 2:
            text += '```\n'
        text += '\n**This text was cut here: it was longer than an issue takes.**\n'
        cut = True
    return text, cut


def tail(name, count):
    """The last lines of a file of $out, without the line generate.sh prints for each client."""
    try:
        with open(os.path.join(out, name), errors='replace') as f:
            lines = [line.rstrip('\n') for line in f]
    except OSError:
        return []
    return [line for line in lines if not re.match(r'aws\.[a-z0-9]+: service ', line)][-count:]


services, operations = one('services'), one('operations')
came, went, changed = many('new'), many('removed'), many('changed')
ours = [r for r in changed if r[3] == 'checked-in']
update = tail('update.out', 100000)

verdict = {
    'same': 'The checked-in clients come out as they are: no public declaration of theirs changes.',
    'adds': 'For the checked-in clients **the update only adds**: a patch release may carry it.',
    'breaking': 'For the checked-in clients the update **changes or removes** something a program may name: '
                'it needs a minor release, and its notes list every line under "Changes or removes" below.',
    'gone': '**A service this repository has a client of is no longer among the models**: it is named below. '
            '`scripts/generate.sh` has no model to write that client from, so nothing was generated and nothing is said '
            'here about the other clients. What becomes of that client is to be decided first; taking a client away '
            'removes what a program may name, which needs a minor release.',
    'failed': '**The generator refuses the newer models, or what it writes from them cannot be type-checked or compared.** '
              'Nothing can be said about the clients until that is looked at: the end of the log is below.',
}[cls]

body = [
    f"AWS's API models have moved past the commit this repository pins (`COMMIT` in `scripts/fetch-models.sh`).",
    '',
    '| | Pinned | Latest |',
    '|---|---|---|',
    f'| Commit | {link(old)} | {link(new)} |',
    f'| Services | {n(services[0])} | {n(services[1])} |',
    f'| Operations | {n(operations[0])} | {n(operations[1])} |',
    '',
]
if real(old) and real(new):
    body += [f'What AWS changed: {repo}/compare/{old}...{new}', '']
body += [verdict, '']
body += [f'{plural(len(came), "new service")}, {len(went)} removed, '
         f'{plural(len(changed), "model")} changed, {len(ours)} of them of a checked-in client.', '']
if came or went:
    body += ['The services the generator\'s `add` and `list` know (`codegen/index.blood`) and the numbers the README '
             'and the website state, services and operations, change with this update, whatever it does to the '
             'checked-in clients.', '']
    body += fenced([f'new service: {r[0]} ({plural(int(r[1]), "operation")})' for r in came]
                   + [f'service removed: {r[0]} ({plural(int(r[1]), "operation")})' for r in went]) + ['']
if many('checked_in_gone'):
    body += ['**A service this repository has a client of is no longer among the models:**', '']
    body += fenced([r[0] for r in many('checked_in_gone')]) + ['']
if many('unreadable'):
    body += ['Models this could not read, counted with no operation:', ''] + fenced([r[0] for r in many('unreadable')]) + ['']
checks = (tail('checks', 1) or ['yes'])[0]
if cls == 'failed':
    body += ['### The end of the log', ''] + fenced(tail('generate.log', 40) + tail('update.err', 20), 60, keep='end') + ['']
elif checks == 'no' and cls != 'gone':
    body += ['**With the newer clients this repository no longer type-checks** (`blood check`, the last step of '
             '`scripts/generate.sh`): its own code names something that changed or went. The end of the log:', '']
    body += fenced(tail('generate.log', 40), 40, keep='end') + ['']
if cls in ('adds', 'breaking', 'same'):
    body += ['### What `scripts/check-models-update.sh --adds` says of the checked-in clients', '']
    body += fenced(update) + ['']
if changed:
    body += ['<details><summary>The models that changed, with their operations before and after</summary>', '']
    body += fenced([f'{r[0]}: {r[1]} -> {r[2]}' + ('  (checked in)' if r[3] == 'checked-in' else '') for r in changed], 500)
    body += ['', '</details>', '']

commit = new if real(new) else 'NEW_COMMIT'
body += [
    '### To take the update',
    '',
    'In a clone of this repository, on a branch of its own, with the pinned Blood on the `PATH`'
    + (' (`scripts/generate.sh` stops at the client whose service went, until its line there is dealt with)' if cls == 'gone' else '') + ':',
    '',
    '```sh',
    f"sed -i.bak 's/^COMMIT=.*/COMMIT={commit}/' scripts/fetch-models.sh && rm scripts/fetch-models.sh.bak",
    'git grep -l ' + (old if real(old) else 'OLD_COMMIT') + " -- codegen docs | xargs sed -i.bak 's/"
    + (old if real(old) else 'OLD_COMMIT') + f"/{commit}/g' && find codegen docs -name '*.bak' -delete",
    'models="${TMPDIR:-/tmp}/api-models-aws"',
    'scripts/fetch-models.sh "$models"                 # every model, at the new commit',
    'scripts/index-models.sh "$models/models"          # codegen/index.blood, the catalog of `add` and `list`',
    'scripts/generate.sh "$models/models"              # the checked-in clients, and blood check',
    'blood test && blood lint',
    'scripts/check-add-client.sh "$models/models"',
    '```',
    '',
    'Then, for the kind of the release and for the numbers of the website (every client, not only the checked-in ones):',
    '',
    '```sh',
    'old="${TMPDIR:-/tmp}/api-models-aws-pinned"',
    f'MODELS_COMMIT={old if real(old) else "OLD_COMMIT"} scripts/fetch-models.sh "$old"',
    'scripts/generate.sh --all --no-check "$old/models" "${TMPDIR:-/tmp}/clients-pinned"',
    'scripts/generate.sh --all --no-check "$models/models" "${TMPDIR:-/tmp}/clients-latest"',
    'scripts/check-models-update.sh "${TMPDIR:-/tmp}/clients-pinned" "${TMPDIR:-/tmp}/clients-latest"',
    'node docs/scripts/coverage.mjs "$models/models" "${TMPDIR:-/tmp}/clients-latest/report.tsv"',
    '```',
    '',
    'CI then says the rest: the job "Generate every client" generates and type-checks all of them and '
    'rewrites nothing, so `docs/data/conformance.json` is brought up to date from what that job prints '
    '(`docs/project/website.md`). [Releasing](https://github.com/guizmaii-opensource/blood-aws/blob/main/docs/project/contributing.md#releasing), '
    'step 2, says which kind of release carries the update.',
    '',
    '---',
    '',
    'Written by `scripts/watch-models.sh`' + (f' in [this run]({env["RUN_URL"]})' if env.get('RUN_URL') else '')
    + f' on {datetime.datetime.now(datetime.timezone.utc):%Y-%m-%d}. It rewrites this issue once a day while the pin is '
    'behind, and closes it when the pin is the latest commit. To try the comparison yourself: '
    '`scripts/watch-models.sh`, or `scripts/watch-models.sh --local OLD_MODELS NEW_MODELS`.',
]
# Each block above is bounded in lines, not in characters: many long lines are more than an
# issue takes, and then the longest blocks are cut further.
text, cut = fitted(body, LIMIT - 200)
if cut:
    text += '\nParts of this text were cut for it to fit in an issue, where it says so.\n'
with open(os.path.join(out, 'body.md'), 'w') as f:
    f.write(text)
with open(os.path.join(out, 'title'), 'w') as f:
    f.write(f'{env["PREFIX"]} {short(old)} \u2192 {short(new)}\n')
PY
}

# ---- current WHY: the pin is where the models are.
current() {
    echo current > "$out/state"
    echo "$1" > "$out/summary"
    echo "$1"
}

# ---- analyse OLD_MODELS NEW_MODELS: all of the comparison. Uses $out, $old_commit,
# $new_commit, $work.
analyse() {
    old_models=$1
    new_models=$2
    for dir in "$old_models" "$new_models"; do
        [ -d "$dir" ] || cannot "no models directory at $dir"
    done
    count "$old_models" > "$work/old.tsv" || cannot "could not read the models at $old_models"
    count "$new_models" > "$work/new.tsv" || cannot "could not read the models at $new_models"
    # The services generate.sh writes into the checkout: its `generate SERVICE aws/PACKAGE` lines.
    sed -n 's/^generate \([a-z0-9-][a-z0-9-]*\) aws\/[a-z0-9]*$/\1/p' "$root/scripts/generate.sh" > "$work/checked-in"
    [ -s "$work/checked-in" ] || cannot "scripts/generate.sh names no checked-in client"
    compare "$work/old.tsv" "$work/new.tsv" "$work/checked-in" > "$out/counts.txt"
    services=$(awk -F '\t' '$1 == "services" { print $3 }' "$out/counts.txt")
    operations=$(awk -F '\t' '$1 == "operations" { print $3 }' "$out/counts.txt")
    if cmp -s "$work/old.tsv" "$work/new.tsv"; then
        current "no change: the models at $(short "$new_commit") are those at $(short "$old_commit") ($services services, $operations operations)"
        return 0
    fi

    class=''
    # A checked-in client whose service is no longer among the models: scripts/generate.sh
    # stops at it ("no model for ...") before it has written the clients, so it is not
    # run. That a service went is a finding, and the text says which.
    gone=$(awk -F '\t' '$1 == "checked_in_gone" { n++ } END { print n + 0 }' "$out/counts.txt")
    if [ "$gone" -gt 0 ]; then
        echo "$me: scripts/generate.sh was not run: $gone of the services it writes a checked-in client from are no longer among the models" > "$out/generate.log"
        : > "$out/update.out"
        : > "$out/update.err"
        echo no > "$out/checks"
        echo moved > "$out/state"
        echo gone > "$out/class"
        text "$out/counts.txt" gone
        echo "$(cat "$out/title") (gone; $services services, $operations operations)" > "$out/summary"
        return 0
    fi
    command -v blood > /dev/null 2>&1 || cannot "needs Blood on the PATH, as scripts/generate.sh does"
    blood --version > /dev/null 2>&1 || cannot "the blood on the PATH does not run"
    # The files of the checkout, as they are in the working tree, without what Git ignores
    # (the CRT, the caches).
    tree=$work/tree
    mkdir "$tree"
    (cd "$root" && git ls-files -z --cached --others --exclude-standard > "$work/files") ||
        cannot "$root is no Git checkout"
    (cd "$root" && tar --null -T "$work/files" -cf -) | (cd "$tree" && tar -xf -) ||
        cannot "could not copy the checkout to $tree"
    status=0
    (cd "$tree" && sh scripts/generate.sh "$new_models") > "$out/generate.log" 2>&1 || status=$?
    : > "$out/update.out"
    : > "$out/update.err"
    # generate.sh prints one line for each client it wrote, and type-checks last. When all
    # of them were written, a failure is the type check's: this repository's own code names
    # something the newer clients no longer have, which the comparison can still judge.
    written=$(grep -c '^aws\.[a-z0-9]*: service ' "$out/generate.log" || true)
    wanted=$(wc -l < "$work/checked-in" | tr -d ' ')
    checks=yes
    if [ "$status" -ne 0 ]; then
        checks=no
        echo "$me: scripts/generate.sh ended with status $status on the newer models, with $written of $wanted clients written" >> "$out/generate.log"
        # Two ways of failing are findings about the models: the generator refuses one
        # (its status 3), and the type check fails once every client is written. Anything
        # else is this machine or this repository (no memory, a generator that does not
        # build, one that crashes): nothing is said about the models then.
        if [ "$status" -gt 128 ] || { [ "$status" -ne 3 ] && [ "$written" -ne "$wanted" ]; }; then
            tail -n 20 "$out/generate.log" >&2
            cannot "scripts/generate.sh did not get as far as a finding (status $status, $written of $wanted clients written): the lines above are the end of its log"
        fi
    fi
    if [ "$written" -ne "$wanted" ]; then
        class=failed
    else
        status=0
        sh "$root/scripts/check-models-update.sh" --adds "$root" "$tree" > "$out/update.out" 2> "$out/update.err" || status=$?
        case $status in
            0) if grep -q '^ok: nothing changed' "$out/update.out"; then class=same; else class=adds; fi ;;
            1) class=breaking ;;
            *)
                echo "$me: scripts/check-models-update.sh ended with status $status" >> "$out/update.err"
                class=failed
                ;;
        esac
        # Clients that only gained something and a workspace that no longer type-checks do
        # not go together: that is for a person to look at.
        if [ "$checks" = no ] && [ "$class" != breaking ]; then class=failed; fi
    fi
    echo "$checks" > "$out/checks"
    echo moved > "$out/state"
    echo "$class" > "$out/class"
    text "$out/counts.txt" "$class"
    echo "$(cat "$out/title") ($class; $services services, $operations operations)" > "$out/summary"
}

short() {
    case $1 in
        ????????????????????????????????????????) printf '%s' "$1" | cut -c1-7 ;;
        *) printf '%s' "$1" ;;
    esac
}

# ---- issue DIR HOW: HOW is `run` or `print`.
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
    # The open ones, newest first: the first is kept, the others are closed.
    open=$(gh issue list --state open --label "$LABEL" --limit 100 --json number,title \
        --jq "sort_by(-.number) | .[] | select(.title | startswith(\"$PREFIX\")) | .number") ||
        cannot "gh issue list failed"
    kept=''
    for number in $open; do
        case $number in *[!0-9]* | '') cannot "gh issue list gave '$number' for a number" ;; esac
        if [ -z "$kept" ]; then kept=$number; continue; fi
        act issue close "$number" --reason "not planned" --comment "Replaced by #$kept, which says where the models are now."
    done
    case $state in
        current)
            if [ -n "$kept" ]; then
                act issue close "$kept" --reason completed --comment "The pin is where AWS's models are: $(cat "$dir/summary")"
                echo "closed #$kept: the pin is current"
            else
                echo "nothing to do: the pin is current and no issue is open"
            fi
            ;;
        moved)
            if [ ! -s "$dir/title" ] || [ ! -s "$dir/body.md" ]; then cannot "$dir has no title or no text"; fi
            title=$(cat "$dir/title")
            if [ -n "$kept" ]; then
                act issue edit "$kept" --title "$title" --body-file "$dir/body.md"
                echo "rewrote #$kept: $title"
            else
                found=$(gh label list --search "$LABEL" --json name --jq ".[] | select(.name == \"$LABEL\") | .name") ||
                    cannot "gh label list failed"
                if [ -z "$found" ]; then
                    act label create "$LABEL" --color 5319e7 --description "AWS's API models moved past the pinned commit (scripts/watch-models.sh)"
                fi
                act issue create --title "$title" --label "$LABEL" --body-file "$dir/body.md"
                echo "opened: $title"
            fi
            ;;
        *) cannot "$dir/state says '$state'" ;;
    esac
}

# ---- The self-test: the counting, the text and the issue, on models and a `gh` of its own.
self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/watch-models.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    failed=0
    check() {
        # check WHAT FILE TEXT...: every TEXT is in FILE.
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
    model() {
        # model DIR SERVICE VERSION OPERATION...: a model with those operations, one of them
        # reached through a resource.
        m_file=$1/$2/service/$3/$2-$3.json
        m_version=$3
        mkdir -p "$1/$2/service/$3"
        shift 3
        {
            printf '{"smithy":"2.0","shapes":{"com.x#S":{"type":"service","version":"%s","operations":[' "$m_version"
            sep=''
            shapes=''
            for operation in "$@"; do
                printf '%s{"target":"com.x#%s"}' "$sep" "$operation"
                shapes="$shapes,\"com.x#$operation\":{\"type\":\"operation\"}"
                sep=,
            done
            printf '],"resources":[{"target":"com.x#R"}]},"com.x#R":{"type":"resource","read":{"target":"com.x#Read"},"operations":[{"target":"com.x#%s"}]},"com.x#Read":{"type":"operation"}%s}}\n' "$1" "$shapes"
        } > "$m_file"
    }
    model "$dir/old" sqs 2012-11-05 Send Receive
    model "$dir/old" s3 2006-03-01 Get
    model "$dir/old" gone 2020-01-01 A B C
    model "$dir/new" sqs 2012-11-05 Send Receive Purge
    model "$dir/new" s3 2006-03-01 Get
    model "$dir/new" 'fresh-one' 2026-01-01 A
    # An older version beside the newest is not the one that is read.
    model "$dir/new" s3 2001-01-01 Get Put List
    cp "$dir/old/s3/service/2006-03-01/s3-2006-03-01.json" "$dir/new/s3/service/2006-03-01/s3-2006-03-01.json"

    count "$dir/old" > "$dir/old.tsv"
    count "$dir/new" > "$dir/new.tsv"
    printf 'sqs\ns3\n' > "$dir/checked-in"
    compare "$dir/old.tsv" "$dir/new.tsv" "$dir/checked-in" > "$dir/counts.txt"
    tab=$(printf '\t')
    check "the counting" "$dir/counts.txt" \
        "services${tab}3${tab}3" "operations${tab}9${tab}8" "models_changed${tab}1" \
        "new${tab}fresh-one${tab}2" "removed${tab}gone${tab}4" "changed${tab}sqs${tab}3${tab}4${tab}checked-in"
    if grep -q "^changed${tab}s3" "$dir/counts.txt"; then
        echo "self-test: s3 did not change, and the counting says it did" >&2
        failed=1
    fi
    compare "$dir/old.tsv" "$dir/old.tsv" "$dir/checked-in" > "$dir/same.txt"
    check "the counting of the same models" "$dir/same.txt" "models_changed${tab}0"
    if count "$dir/none" > /dev/null 2>&1; then
        echo "self-test: a directory that is not there was counted" >&2
        failed=1
    fi
    mkdir -p "$dir/bad/x/service"
    if count "$dir/bad" > /dev/null 2>&1; then
        echo "self-test: a service without a model was counted" >&2
        failed=1
    fi

    # The text, for each class, with what check-models-update.sh could have said, and with
    # a name that tries to be more than a name.
    out=$dir/out
    mkdir "$out"
    old_commit=1111111111111111111111111111111111111111
    new_commit=2222222222222222222222222222222222222222
    # The backquotes are text here, not a command.
    # shellcheck disable=SC2016
    printf 'Adds (1):\n  new operation: aws.sqs.Sqs.purge @someone `x` [l](http://e)\nok: the update only adds (1 addition): a patch release may carry it\n' > "$out/update.out"
    text "$dir/counts.txt" adds
    check "the title" "$out/title" "AWS models moved: 1111111 → 2222222"
    check "the text of an update that adds" "$out/body.md" \
        '| Services | 3 | 3 |' '| Operations | 9 | 8 |' 'the update only adds' \
        'new service: fresh-one (2 operations)' 'service removed: gone (4 operations)' \
        'the numbers the README and the website state' \
        'sqs: 3 -> 4  (checked in)' "COMMIT=$new_commit" "compare/$old_commit...$new_commit" \
        "  new operation: aws.sqs.Sqs.purge @someone 'x' [l](http://e)"
    # Everything of the models is inside a code block: outside of one, no line has an @.
    if awk '/^```/ { inside = !inside; next } !inside && /@/ { found = 1 } END { exit !found }' "$out/body.md"; then
        echo "self-test: the text has an @ outside a code block" >&2
        failed=1
    fi
    text "$dir/counts.txt" breaking
    check "the text of an update that breaks" "$out/body.md" 'it needs a minor release'
    echo no > "$out/checks"
    printf 'error: no operation of that name\n' > "$out/generate.log"
    text "$dir/counts.txt" breaking
    check "the text of an update this repository does not build with" "$out/body.md" \
        'it needs a minor release' 'no longer type-checks' 'error: no operation of that name'
    rm "$out/checks"
    text "$dir/counts.txt" same
    check "the text of an update that changes no client" "$out/body.md" 'come out as they are'
    printf 'line one\nthe generator said no\n' > "$out/generate.log"
    text "$dir/counts.txt" failed
    check "the text of a failure" "$out/body.md" 'The generator refuses the newer models' 'the generator said no'
    i=0
    : > "$out/update.out"
    while [ "$i" -lt 5000 ]; do
        echo "  member removed: aws.sqs.A$i.b" >> "$out/update.out"
        i=$((i + 1))
    done
    text "$dir/counts.txt" breaking
    check "a long comparison" "$out/body.md" '... and 4800 more lines'
    if [ "$(wc -c < "$out/body.md")" -ge 60000 ]; then
        echo "self-test: the text of a long comparison is too long for an issue" >&2
        failed=1
    fi
    if grep -q 'cut here' "$out/body.md"; then
        echo "self-test: a text that fits in an issue says it was cut" >&2
        failed=1
    fi
    # Lines that are long as well as many: 200 of them are more than an issue takes, so the
    # blocks are cut further, the longest first, a log from its start, and the text says so.
    long=$(awk 'BEGIN { for (i = 0; i < 38; i++) printf "0123456789"; }')
    i=0
    : > "$out/update.out"
    : > "$out/generate.log"
    while [ "$i" -lt 300 ]; do
        echo "  member removed: aws.sqs.A$i.$long" >> "$out/update.out"
        echo "log line $i $long" >> "$out/generate.log"
        i=$((i + 1))
    done
    echo no > "$out/checks"
    text "$dir/counts.txt" breaking
    rm "$out/checks"
    check "a comparison of long lines" "$out/body.md" \
        'cut here for this text to fit in an issue' 'Parts of this text were cut' \
        '  member removed: aws.sqs.A0.0123456789' 'log line 299 0123456789' \
        'it needs a minor release' '### To take the update' 'It rewrites this issue once a day'
    if [ "$(wc -m < "$out/body.md")" -ge 60000 ] || [ "$(wc -m < "$out/body.md")" -lt 50000 ]; then
        echo "self-test: the text of a comparison of long lines has $(wc -m < "$out/body.md") characters: it was to be cut to just under 60000" >&2
        failed=1
    fi
    if [ $(($(grep -c '^```' "$out/body.md") % 2)) -ne 0 ]; then
        echo "self-test: the text that was cut leaves a code block open" >&2
        failed=1
    fi
    if grep -q 'log line 0 ' "$out/body.md"; then
        echo "self-test: a log that was cut lost its end and kept its start" >&2
        failed=1
    fi
    text "$dir/counts.txt" failed
    check "a failure with a long log" "$out/body.md" 'log line 299 0123456789' 'The generator refuses the newer models'
    printf 'the generator said no\n' > "$out/generate.log"
    : > "$out/update.out"

    # A service a client is checked in for went: a whole run, which needs no Blood since the
    # generator is not run, ends with the status 0 and with the text that names the service.
    # The models are one for each service scripts/generate.sh writes a client from, and
    # the newer ones lack the first of them.
    services=$(sed -n 's/^generate \([a-z0-9-][a-z0-9-]*\) aws\/[a-z0-9]*$/\1/p' "$root/scripts/generate.sh")
    lost=''
    for service in $services; do
        model "$dir/pinned" "$service" 2020-01-01 A B
        if [ -z "$lost" ]; then lost=$service; else model "$dir/latest" "$service" 2020-01-01 A B; fi
    done
    model "$dir/latest" 'another' 2026-01-01 A
    status=0
    MODELS_OLD_COMMIT=$old_commit MODELS_NEW_COMMIT=$new_commit \
        sh "$self" --out "$dir/went" --local "$dir/pinned" "$dir/latest" > "$dir/went.said" 2>&1 || status=$?
    if [ "$status" -ne 0 ] || [ ! -f "$dir/went/class" ]; then
        echo "self-test: a run on models that lack the checked-in service $lost ended with the status $status and no finding" >&2
        sed 's/^/    /' "$dir/went.said" >&2
        failed=1
    else
        check "the class of a checked-in service that went" "$dir/went/class" gone
        check "the state of a checked-in service that went" "$dir/went/state" moved
        check "the summary of a checked-in service that went" "$dir/went/summary" "AWS models moved: 1111111 → 2222222 (gone;"
        check "the text of a checked-in service that went" "$dir/went/body.md" \
            'A service this repository has a client of is no longer among the models:' \
            'nothing was generated' "service removed: $lost (3 operations)" 'new service: another (2 operations)' \
            'stops at the client whose service went'
        # The block under that heading names the service, and it alone.
        if [ "$(awk '/^\*\*A service this repository has a client of is no longer among the models:\*\*$/ { on = 1; next } on && /^```/ { fences++; if (fences == 2) exit; next } on && fences == 1 { print }' "$dir/went/body.md")" != "$lost" ]; then
            echo "self-test: the text of a checked-in service that went does not name $lost, and it alone, under its heading" >&2
            sed 's/^/    /' "$dir/went/body.md" >&2
            failed=1
        fi
        check "what a run on a checked-in service that went prints" "$dir/went.said" 'class: gone'
        check "the log of a checked-in service that went" "$dir/went/generate.log" 'scripts/generate.sh was not run'
        if grep -q 'no longer type-checks' "$dir/went/body.md"; then
            echo "self-test: the text of a checked-in service that went says a type check failed, and none was run" >&2
            failed=1
        fi
    fi

    # The issue, against a gh that answers from files and writes down what it was asked.
    mkdir "$dir/bin"
    cat > "$dir/bin/gh" <<'GH'
#!/bin/sh
echo "$*" >> "$GH_LOG"
case "$1 $2" in
    "issue list") cat "$GH_OPEN" ;;
    "label list") cat "$GH_LABELS" ;;
esac
GH
    chmod 755 "$dir/bin/gh"
    asked() {
        # asked STATE OPEN LABELS: what gh was asked, in $dir/asked.
        echo "$1" > "$out/state"
        echo "the pin is the latest commit" > "$out/summary"
        printf '%s' "$2" > "$dir/open"
        printf '%s' "$3" > "$dir/labels"
        : > "$dir/asked"
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_OPEN="$dir/open" GH_LABELS="$dir/labels" \
            sh "$self" --issue "$out" > "$dir/said" 2>&1 || {
            echo "self-test: --issue failed for $1" >&2
            sed 's/^/    /' "$dir/said" >&2
            failed=1
        }
    }
    lines() {
        if [ "$(wc -l < "$dir/asked" | tr -d ' ')" -ne "$1" ]; then
            echo "self-test: gh was asked $(wc -l < "$dir/asked" | tr -d ' ') things, not $1" >&2
            sed 's/^/    /' "$dir/asked" >&2
            failed=1
        fi
    }
    asked moved '' ''
    check "a first issue" "$dir/asked" 'label create models' \
        "issue create --title AWS models moved: 1111111 → 2222222 --label models --body-file $out/body.md"
    lines 4
    asked moved '' 'models
'
    lines 3
    asked moved '12
7
' 'models
'
    check "an issue that is open" "$dir/asked" 'issue close 7 --reason not planned' \
        "issue edit 12 --title AWS models moved: 1111111 → 2222222 --body-file $out/body.md"
    lines 3
    asked current '12
' ''
    check "a pin that caught up" "$dir/asked" 'issue close 12 --reason completed'
    lines 2
    asked current '' ''
    lines 1

    [ "$failed" -eq 0 ] || exit 1
    echo "ok: watch-models.sh counts, writes the issue and keeps one open"
}

command -v python3 > /dev/null 2>&1 || cannot "needs python3"

out=''
mode=remote
while [ "$#" -gt 0 ]; do
    case $1 in
        --out)
            [ "$#" -ge 2 ] || usage
            out=$2
            shift 2
            ;;
        --local)
            [ "$#" -eq 3 ] || usage
            mode=local
            break
            ;;
        --issue | --print)
            if [ "$#" -ne 2 ] || [ -n "$out" ]; then usage; fi
            if [ "$1" = --issue ]; then issue "$2" run; else issue "$2" print; fi
            exit 0
            ;;
        --self-test)
            if [ "$#" -ne 1 ] || [ -n "$out" ]; then usage; fi
            self_test
            exit 0
            ;;
        *) usage ;;
    esac
done

work=$(mktemp -d "${TMPDIR:-/tmp}/watch-models.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM
if [ -z "$out" ]; then
    out=$work/out
    mkdir "$out"
else
    mkdir -p "$out"
    out=$(CDPATH='' cd -- "$out" && pwd -P)
    rm -f "$out/state" "$out/class" "$out/title" "$out/body.md" "$out/summary" "$out/counts.txt" \
        "$out/checks" "$out/generate.log" "$out/update.out" "$out/update.err"
fi

if [ "$mode" = local ]; then
    old_commit=${MODELS_OLD_COMMIT:-OLD_COMMIT}
    new_commit=${MODELS_NEW_COMMIT:-NEW_COMMIT}
    analyse "$2" "$3"
else
    old_commit=$(sed -n 's/^COMMIT=\([0-9a-f]\{40\}\)$/\1/p' "$root/scripts/fetch-models.sh")
    [ -n "$old_commit" ] || cannot "scripts/fetch-models.sh pins no commit"
    new_commit=$(git ls-remote "$REPO" HEAD | cut -f1) || cannot "GitHub did not say where $REPO is"
    case $new_commit in
        *[!0-9a-f]* | '') cannot "GitHub gave '$new_commit' for the latest commit of $REPO" ;;
    esac
    [ "${#new_commit}" -eq 40 ] || cannot "GitHub gave '$new_commit' for the latest commit of $REPO"
    if [ "$new_commit" = "$old_commit" ]; then
        current "no change: the pin is the latest commit of $REPO, $(short "$old_commit")"
    else
        # Two checkouts, each fetched by scripts/fetch-models.sh, which is asked for the
        # commit: a branch is never followed.
        cache=${MODELS_WATCH_DIR:-$HOME/.cache/blood-aws/models-watch}
        sh "$root/scripts/fetch-models.sh" "$cache/pinned" > /dev/null || cannot "could not fetch the models at $old_commit"
        MODELS_COMMIT=$new_commit sh "$root/scripts/fetch-models.sh" "$cache/latest" > /dev/null ||
            cannot "could not fetch the models at $new_commit"
        analyse "$cache/pinned/models" "$cache/latest/models"
    fi
fi

if [ "$(cat "$out/state")" = moved ]; then
    if [ "$mode" = local ]; then
        echo "title: $(cat "$out/title")"
        echo "class: $(cat "$out/class")"
        echo
        cat "$out/body.md"
    else
        cat "$out/summary"
    fi
fi
