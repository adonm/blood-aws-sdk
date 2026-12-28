#!/bin/sh
# Says whether AWS's Smithy models (https://github.com/aws/api-models-aws) have moved past
# the commit this repository pins (COMMIT in scripts/fetch-models.sh), makes the update, and
# keeps one pull request that carries it. .github/workflows/models.yml runs it once a day.
#
#   scripts/watch-models.sh [--out DIR]
#       Asks GitHub for the latest commit of the models' default branch. When it is the
#       pinned one, says so and ends. Otherwise fetches the models at both commits (into
#       $MODELS_WATCH_DIR, default ~/.cache/blood-aws/models-watch), makes the update in a
#       scratch copy of the checkout, and prints the title and the text of the pull request.
#       It changes nothing in the checkout. See "The update" below.
#   scripts/watch-models.sh [--out DIR] --local OLD_MODELS NEW_MODELS
#       The same for two `models` directories of this machine, and no network: OLD_MODELS
#       stands for the pinned models, NEW_MODELS for the latest. MODELS_OLD_COMMIT and
#       MODELS_NEW_COMMIT name the two commits; without them the text has placeholders and
#       no update is made, only the comparison. An update is made when NEW_MODELS is a
#       whole Git checkout at MODELS_NEW_COMMIT, which scripts/index-models.sh asks for.
#   scripts/watch-models.sh --apply [DIR]
#       Takes the update in this checkout: what DIR holds (the --out of a run above), or,
#       without DIR, what it finds now. It commits nothing.
#   scripts/watch-models.sh --pr DIR
#       Makes the pull requests and the issues of the repository say what DIR says: see
#       "The pull request" below. Needs `gh`, GH_TOKEN, GH_REPO, and a checkout that may
#       push. Run with --print in place of --pr, it prints what it would push and the `gh`
#       commands that write, runs only those that read, and leaves the checkout as it is.
#   scripts/watch-models.sh --verdict [BASE]
#       For CI: whether this checkout pins other models than the Git revision BASE (default
#       origin/main), and if so whether the update changes or removes something a program
#       may name. See "The verdict" below.
#   scripts/watch-models.sh --accept [BASE]
#       Writes the lines --verdict fails on into api/models-accepted.txt.
#   scripts/watch-models.sh --self-test
#       Runs the parts that need no models and no Blood on files it writes itself: the
#       counting, the texts, a whole --local run for a checked-in service that went, the
#       archive of an update and what is refused of one, the verdict, and --pr against a
#       repository and a `gh` of its own.
#
# The update. Everything that taking newer models takes and a program can write, in a
# scratch copy of the checkout:
#
#   1. Counts, by reading every model of both directories (python3): the services, the
#      operations of each (its own and its resources', as docs/scripts/coverage.mjs counts
#      them), which services came or went, and which models changed. When no model changed,
#      it ends here: there is nothing to take.
#   2. What this script edits itself, from two commits, a date and a number, each held to
#      its shape: COMMIT in scripts/fetch-models.sh; the commit where the generator's tests
#      and the pages quote it (the files under codegen/ and docs/ that have it); the date of
#      the models in docs/data/facts.json; the number of services codegen/catalog_tests.blood
#      asserts; and api/models-accepted.txt, which goes back to its head.
#   3. What the repository's own programs write from the newer models:
#      scripts/index-models.sh writes codegen/index.blood; scripts/generate.sh writes the
#      checked-in clients and type-checks the workspace; `scripts/generate.sh --all` writes
#      every client, from which docs/scripts/coverage.mjs writes docs/data/coverage.json and
#      aws.conformance.main with docs/scripts/conformance.mjs docs/data/conformance.json.
#      Those two need `node`; without it they are left, and that is said.
#   4. The judge, scripts/check-models-update.sh, twice: on the checked-in clients (this
#      checkout against the scratch copy) and on every client (`generate.sh --all --test`
#      of both model sets, by the generator of the scratch copy). Its status says whether
#      the update only adds or changes or removes something a program may name. This script
#      adds no rule of its own to that. scripts/check-surface.sh is run on the copy too.
#
# api/surface.txt is not written: it holds the hand-written packages, which no model changes.
# What is left to a person is in the text of the pull request: the numbers the README and
# the research page state in prose, the picture of the link preview, the notes of the
# release.
#
# DIR (--out; a temporary directory that is removed, without it) then holds:
#
#   state      `current` (the pin is the latest commit, or no model changed since) or `moved`
#   class      for `moved`, what the update does to the checked-in clients: `same`, `adds`,
#              `breaking`, `gone` (a service this repository has a client of is no longer
#              among the models: nothing is generated, since scripts/generate.sh has no
#              model to write that client from), or `failed` (the generator refuses the
#              newer model of a checked-in client, the catalog cannot be written, the
#              clients only gained something and the workspace no longer type-checks, or
#              the comparison cannot read what was generated)
#   how        for `moved`: `pr` (an update was made: update.tar), `issue` (`gone` or
#              `failed`: there is no tree to commit, and an issue says why) or `text` (a
#              --local run without commits: the comparison alone)
#   every      for `pr`: what the update does to every client: `same`, `adds`, `breaking`,
#              or `unknown` when that comparison could not be made
#   old, new   for `pr`: the two commits. date: the day of the newer one, in UTC
#   update.tar for `pr`: the files of step 3 that changed, and nothing else. deleted: those
#              of the checked-in clients that went
#   title      for `moved`: "AWS models: <pinned, 7 digits> → <latest, 7 digits>", or for
#              `issue` "AWS models moved: ..."
#   body.md    for `moved`: the text of the pull request, or of the issue
#   summary    one line, for a log
#   checks     `yes`, or `no` when the workspace did not type-check with the newer clients
#   counts.txt, generate.log, update.out, every.out, stat, refused, numbers, card, notes, ...
#              what the text was written from
#
# Taking it (--apply, and --pr). Step 2 is done again, in the checkout, from old, new, date
# and the number of services, each held to its shape first; the pin of the checkout has to
# be `old`. Then update.tar is unpacked, by this script and not by `tar`: every entry has to
# be a plain file (no link, no directory, no device), without an executable bit, of UTF-8
# text without control characters, at most 32 MiB, and its path one of
#
#   codegen/index.blood
#   aws/<package>/<name>.blood, aws/<package>test/<name>.blood    <package> one of the
#                                       `generate` lines of scripts/generate.sh of the checkout
#   docs/data/coverage.json, docs/data/conformance.json
#
# written once, into a directory that is one. Anything else refuses the whole archive, and
# nothing is written. A file keeps the mode it has; a new one is not executable. So what
# --pr commits is generated Blood and two files of numbers, into the directories of the
# generated clients, and five edits it made itself: no script, no workflow, no manifest
# outside those directories.
#
# The pull request (--pr). There is one, from the branch `deps/aws-models` to the default
# branch (MODELS_WATCH_BASE, default main). Its title and its text are written again here,
# from the lists of DIR (the counts, what the comparison printed, the names of the files),
# each inside a code block: the title and body.md that DIR came with are not used, so
# whatever wrote DIR chose no sentence of what is said on GitHub.
#
#   - `moved`, how `pr`: the update is taken in the checkout and committed as
#     github-actions[bot]. The branch is made, or replaced by that one commit when its files
#     are no longer those (newer models, or a default branch that went on); no other branch
#     is pushed to. The pull request is opened, or its title and text rewritten. When the
#     branch was pushed, or the pull request is new, CI and the build of the website are
#     started on the branch (`gh workflow run`), and a comment links the run: a push made
#     with the token of a workflow starts none by itself. An open issue "AWS models moved"
#     is closed, with the number of the pull request.
#   - `moved`, how `issue`: the issue "AWS models moved: <pinned> → <latest>" (label
#     `models`) is opened, or rewritten, as scripts/watch-lib.sh keeps one. A pull request
#     that is open stays as it is.
#   - `current`: an open pull request is closed with a comment, the branch deleted, and an
#     open issue closed.
#   - A branch that holds a commit of somebody else is left as it is, in every case: a
#     person is at work on it. A pull request of the same title that a person closed
#     without merging is not opened again: the next commit of the models changes the title.
#
# The verdict (--verdict). CI runs it on every branch but the default one (the job "Check,
# test, lint"). When the checkout pins the models BASE pins, there is nothing to judge.
# Otherwise it fetches both, writes every client from each with the generator of the
# checkout, and asks scripts/check-models-update.sh. It fails, naming each line, when the
# update changes or removes something a program may name and api/models-accepted.txt does
# not have that line, and when that file has a line the update does not change. So a pull
# request that breaks is red until a person has read what it breaks and accepted it:
# `scripts/watch-models.sh --accept`, and a commit on the branch. The release that carries
# it is then a minor one, whose notes list those lines.
#
# What comes from the models (names of services, lines of the comparison, the end of a log)
# is put into the text inside code blocks only, and never into a command: a name in a model
# cannot mention a person, start a link or run anything. Each block is cut to a number of
# lines, and when the text is still more than GitHub takes (65,536 characters) the longest
# blocks are cut further until it fits; the text says where, and that it was cut.
#
# Status: 0 it could say what it found, whatever that is (a breaking update, a generator
# that refuses a newer model and a checked-in service that went are findings, and the text
# says them); 1 the self-test failed, or --verdict found a line that is not accepted; 2
# usage, or it could not look or could not write: no python3, no Blood, GitHub did not
# answer, a directory is no models directory, the checkout pins no commit, the generator
# did not build, crashed or was killed, DIR is not what the checkout was looked at for or
# holds something that is refused, `git` or `gh` refused.
set -eu

me=watch-models.sh
REPO=https://github.com/aws/api-models-aws
PR_PREFIX='AWS models:'
BRANCH=deps/aws-models
BOT_NAME='github-actions[bot]'
BOT_EMAIL='41898282+github-actions[bot]@users.noreply.github.com'
ACCEPTED=api/models-accepted.txt
# The step of CI that runs --verdict, as the text of the pull request names it.
STEP='An update of AWS'"'"'s models changes or removes nothing a program may name'
# For the issue, which scripts/watch-lib.sh keeps.
PREFIX='AWS models moved:'
LABEL=models
LABEL_COLOR=5319e7
LABEL_SAYS="AWS's API models moved past the pinned commit (scripts/watch-models.sh)"

self=$0
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# shellcheck source=scripts/watch-lib.sh
. "$root/scripts/watch-lib.sh"

usage() {
    {
        echo "usage: scripts/watch-models.sh [--out DIR]"
        echo "       scripts/watch-models.sh [--out DIR] --local OLD_MODELS NEW_MODELS"
        echo "       scripts/watch-models.sh --apply [DIR]"
        echo "       scripts/watch-models.sh --pr DIR | --print DIR"
        echo "       scripts/watch-models.sh --verdict [BASE] | --accept [BASE]"
        echo "       scripts/watch-models.sh --self-test"
    } >&2
    exit 2
}

short() {
    if is_commit "$1"; then printf '%s' "$1" | cut -c1-7; else printf '%s' "$1"; fi
}

# ---- pin_of ROOT > the commit scripts/fetch-models.sh of ROOT pins.
pin_of() {
    sed -n 's/^COMMIT=\([0-9a-f]\{40\}\)$/\1/p' "$1/scripts/fetch-models.sh"
}

# ---- services_of ROOT, packages_of ROOT > what the `generate SERVICE aws/PACKAGE` lines of
# scripts/generate.sh of ROOT name: the directories of the models, and those of the clients.
services_of() {
    sed -n 's/^generate \([a-z0-9-][a-z0-9-]*\) aws\/[a-z0-9]*$/\1/p' "$1/scripts/generate.sh"
}

packages_of() {
    sed -n 's/^generate [a-z0-9-][a-z0-9-]* aws\/\([a-z0-9][a-z0-9]*\)$/\1/p' "$1/scripts/generate.sh"
}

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
services = sorted(d for d in os.listdir(models) if os.path.isdir(os.path.join(models, d)) and d != '.git')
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

# ---- breaks OUT > the lines scripts/check-models-update.sh printed under "Changes or
# removes", without their indent, sorted. accepted FILE > the lines of api/models-accepted.txt.
breaks() {
    awk '
        /^Changes or removes \([0-9]+\):$/ { on = 1; next }
        on && /^  / { print substr($0, 3); next }
        { on = 0 }
    ' "$1" | LC_ALL=C sort -u
}

accepted() {
    if [ -f "$1" ]; then
        sed -e '/^[[:space:]]*#/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$1" | LC_ALL=C sort -u
    fi
}

# ---- judge OUT FILE OLD NEW: what --verdict says of OUT, the output of the comparison of
# every client, and of FILE, the accepted lines. Returns 1 when a line is not accepted, or
# accepted and not there.
judge() {
    breaks "$1" > "$work/breaks"
    accepted "$2" > "$work/accepted"
    LC_ALL=C comm -23 "$work/breaks" "$work/accepted" > "$work/open"
    LC_ALL=C comm -13 "$work/breaks" "$work/accepted" > "$work/stale"
    all=$(wc -l < "$work/breaks" | tr -d ' ')
    open=$(wc -l < "$work/open" | tr -d ' ')
    stale=$(wc -l < "$work/stale" | tr -d ' ')
    if [ "$open" -eq 0 ] && [ "$stale" -eq 0 ]; then
        if [ "$all" -eq 0 ]; then
            echo "ok: the models at $(short "$4") change or remove nothing a program may name that those at $(short "$3") have"
        else
            echo "ok: the models at $(short "$4") change or remove $all declarations of those at $(short "$3"), and $ACCEPTED accepts each of them: the release that carries this is a minor one, and its notes list them"
        fi
        return 0
    fi
    if [ "$open" -gt 0 ]; then
        echo "The update of AWS's models from $(short "$3") to $(short "$4") changes or removes $all declarations a program may name."
        echo "$ACCEPTED accepts $((all - open)) of them. Not accepted ($open):"
        echo
        sed 's/^/  /' "$work/open"
        echo
        echo "A program that names one of these stops compiling, or means something else, when it"
        echo "moves to a release with these models. If that is what AWS did and the release is to"
        echo "carry it, accept the lines and commit the file to this branch:"
        echo
        echo "    scripts/watch-models.sh --accept && git add $ACCEPTED"
        echo
        echo "The release is then a minor one, and its notes list every line of that file"
        echo "(docs/project/compatibility.md). If it is a mistake of the generator, fix the generator."
        if [ -n "${GITHUB_ACTIONS:-}" ]; then
            echo "::error title=AWS models $(short "$3") to $(short "$4")::The update changes or removes $all declarations a program may name, and $open of them are not accepted in $ACCEPTED. The log of this step names each."
        fi
    fi
    if [ "$stale" -gt 0 ]; then
        echo "$ACCEPTED accepts $stale line(s) that the update from $(short "$3") to $(short "$4") does not change or remove:"
        echo
        sed 's/^/  /' "$work/stale"
        echo
        echo "They are of an earlier update, or no longer true. Write the file anew: scripts/watch-models.sh --accept"
        if [ -n "${GITHUB_ACTIONS:-}" ]; then
            echo "::error title=$ACCEPTED::$stale accepted lines are not of this update of the models. The log of this step names each."
        fi
    fi
    return 1
}

# ---- every OLD_MODELS NEW_MODELS ROOT OUT_FILE: every client, with its test layer, written
# from each model set by the generator of ROOT, and the two compared. The status is that of
# scripts/check-models-update.sh; a generator that does not get through stops the script.
every() {
    for side in old new; do
        if [ "$side" = old ]; then models=$1; else models=$2; fi
        sh "$3/scripts/generate.sh" --all --test --no-check "$models" "$work/every-$side" > "$work/every-$side.log" 2>&1 || {
            tail -n 20 "$work/every-$side.log" >&2
            cannot "scripts/generate.sh --all did not get through the models at $models: the lines above are the end of its log"
        }
    done
    e_status=0
    sh "$3/scripts/check-models-update.sh" --adds "$work/every-old" "$work/every-new" > "$4" 2> "$work/every.err" || e_status=$?
    return "$e_status"
}

# ---- archive: the files of an update, packed and unpacked by this script.
#   archive pack TAR ROOT NAMES    the files of ROOT that the file NAMES lists, into TAR
#   archive check TAR ROOT DELETED PACKAGE...   whether TAR and the list DELETED may be taken
#   archive unpack TAR ROOT DELETED PACKAGE...  the same, and then takes them
archive() {
    python3 - "$@" <<'PY'
import io, os, re, stat, sys, tarfile

MOST_FILES = 400
MOST_BYTES = 32 * 1024 * 1024
MOST_IN_ALL = 128 * 1024 * 1024


def refuse(why):
    sys.exit(f'watch-models.sh: the update is refused: {why}')


def pack(tar_path, root, names_path):
    with open(names_path) as f:
        names = sorted(line.rstrip('\n') for line in f if line.strip())
    with tarfile.open(tar_path, 'w', format=tarfile.PAX_FORMAT) as tar:
        for name in names:
            with open(os.path.join(root, name), 'rb') as f:
                data = f.read()
            info = tarfile.TarInfo(name)
            info.size, info.mode, info.mtime = len(data), 0o644, 0
            tar.addfile(info, io.BytesIO(data))


def allowed(packages):
    one = '|'.join(re.escape(p) for p in packages)
    client = re.compile(rf'aws/(?:{one})(?:test)?/[a-z][a-z0-9_]{{0,40}}\.blood') if packages else None
    other = re.compile(r'codegen/index\.blood|docs/data/(?:coverage|conformance)\.json')
    return client, other


def plain_directory(root, relative):
    """Whether every directory on the way to `relative` is one, and no link."""
    at = root
    for part in relative.split('/')[:-1]:
        at = os.path.join(at, part)
        try:
            mode = os.lstat(at).st_mode
        except FileNotFoundError:
            return 'missing'
        if not stat.S_ISDIR(mode):
            return 'no directory'
    return 'directory'


def take(tar_path, root, deleted_path, packages, write):
    client, other = allowed(packages)
    if os.path.islink(tar_path) or not os.path.isfile(tar_path):
        refuse('it has no update.tar that is a file')
    if os.path.getsize(tar_path) > MOST_IN_ALL + 1024 * 1024:
        refuse('update.tar is larger than an update is')
    files, in_all = [], 0
    try:
        with tarfile.open(tar_path, 'r:') as tar:
            for member in tar:
                name = member.name
                if len(files) >= MOST_FILES:
                    refuse(f'more than {MOST_FILES} files')
                if not member.isreg():
                    refuse(f'{name!r} is no plain file (a link, a directory or a device)')
                if not (client and client.fullmatch(name)) and not other.fullmatch(name):
                    refuse(f'{name!r} is not a file an update of the models writes')
                if member.mode & 0o111:
                    refuse(f'{name!r} is executable')
                if member.size > MOST_BYTES:
                    refuse(f'{name!r} is larger than {MOST_BYTES} bytes')
                if name in [n for n, _ in files]:
                    refuse(f'{name!r} is there twice')
                in_all += member.size
                if in_all > MOST_IN_ALL:
                    refuse('the files are larger in all than an update is')
                data = tar.extractfile(member).read(MOST_BYTES + 1)
                if len(data) != member.size:
                    refuse(f'{name!r} is not as long as it says')
                try:
                    text = data.decode('utf-8')
                except UnicodeDecodeError:
                    refuse(f'{name!r} is not UTF-8 text')
                if any(ord(c) < 32 and c not in '\n\t' or ord(c) == 127 for c in text):
                    refuse(f'{name!r} has control characters')
                where = plain_directory(root, name)
                if where == 'no directory' or (where == 'missing' and other.fullmatch(name)):
                    refuse(f'{name!r} would not be written into a directory of the checkout')
                target = os.path.join(root, name)
                if os.path.lexists(target) and not stat.S_ISREG(os.lstat(target).st_mode):
                    refuse(f'{name!r} is no plain file in the checkout')
                files.append((name, data))
    except (tarfile.TarError, OSError, EOFError) as e:
        refuse(f'update.tar cannot be read ({type(e).__name__})')
    deleted = []
    if os.path.lexists(deleted_path):
        if os.path.islink(deleted_path) or os.path.getsize(deleted_path) > 100000:
            refuse('its list of deleted files is no list')
        with open(deleted_path, encoding='utf-8', errors='replace') as f:
            deleted = [line.rstrip('\n') for line in f if line.strip()]
    for name in deleted:
        if not (client and client.fullmatch(name)):
            refuse(f'{name!r} is not a file of a checked-in client, and it is to be deleted')
        target = os.path.join(root, name)
        if plain_directory(root, name) != 'directory' or not os.path.lexists(target) or not stat.S_ISREG(os.lstat(target).st_mode):
            refuse(f'{name!r} is to be deleted, and is no plain file of the checkout')
        if name in [n for n, _ in files]:
            refuse(f'{name!r} is both written and deleted')
    if not write:
        print(f'{len(files)} files to write, {len(deleted)} to delete')
        return
    for name, data in files:
        target = os.path.join(root, name)
        if plain_directory(root, name) == 'missing':
            # The package of a test layer that is new: one directory, beside its client.
            os.mkdir(os.path.dirname(target))
        if os.path.lexists(target):
            # Written in place: the file keeps its mode.
            with open(target, 'r+b') as f:
                f.truncate(0)
                f.write(data)
        else:
            fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, 'O_NOFOLLOW', 0), 0o644)
            with os.fdopen(fd, 'wb') as f:
                f.write(data)
    for name in deleted:
        os.unlink(os.path.join(root, name))
    print(f'wrote {len(files)} files, deleted {len(deleted)}')


what = sys.argv[1]
if what == 'pack':
    pack(sys.argv[2], sys.argv[3], sys.argv[4])
else:
    take(sys.argv[2], os.path.realpath(sys.argv[3]), sys.argv[4], sys.argv[5:], what == 'unpack')
PY
}

# ---- ours PATH: whether an update may change PATH at all: what `archive` takes, and what
# `edits` writes.
ours() {
    case $1 in
        scripts/fetch-models.sh | "$ACCEPTED" | docs/data/facts.json | docs/data/coverage.json | docs/data/conformance.json) return 0 ;;
        codegen/index.blood | codegen/*_tests.blood) return 0 ;;
        docs/*.md) return 0 ;;
    esac
    for package in $2; do
        case $1 in
            "aws/$package"/*/* | "aws/${package}test"/*/*) return 1 ;;
            "aws/$package"/*.blood | "aws/${package}test"/*.blood) return 0 ;;
        esac
    done
    return 1
}

# ---- edits ROOT OLD NEW DATE SERVICES: step 2 of the update, in ROOT. OLD and NEW are
# commits, DATE a day or nothing, SERVICES a number or nothing: the callers hold them to
# that. Each file is written in place, and keeps its mode.
edits() {
    e_root=$1
    [ "$(pin_of "$e_root")" = "$2" ] || cannot "scripts/fetch-models.sh of $e_root does not pin $2"
    rewrite() {
        # rewrite FILE SED_EXPRESSION
        sed -e "$2" "$e_root/$1" > "$work/edit" || cannot "could not read $1"
        cat "$work/edit" > "$e_root/$1"
    }
    rewrite scripts/fetch-models.sh "s/^COMMIT=$2\$/COMMIT=$3/"
    [ "$(pin_of "$e_root")" = "$3" ] || cannot "could not write the pin into scripts/fetch-models.sh"
    # Where the generator's tests and the pages quote the commit: the tracked files of
    # codegen/ and docs/ that have it.
    (
        cd "$e_root" || exit 1
        git ls-files -z -- codegen docs | xargs -0 grep -lF -- "$2" 2> /dev/null || true
    ) > "$work/quoting"
    while IFS= read -r file; do
        case $file in
            codegen/*.blood | docs/*.md) rewrite "$file" "s/$2/$3/g" ;;
            *) cannot "$file quotes the pinned commit, and is no file this script edits" ;;
        esac
    done < "$work/quoting"
    if [ -n "$4" ] && [ -f "$e_root/docs/data/facts.json" ]; then
        [ "$(grep -c '^    "date": "[0-9-]*"$' "$e_root/docs/data/facts.json")" -eq 1 ] ||
            cannot "docs/data/facts.json does not have the date of the models on one line of its own"
        rewrite docs/data/facts.json "s/^    \"date\": \"[0-9-]*\"\$/    \"date\": \"$4\"/"
    fi
    if [ -n "$5" ] && [ -f "$e_root/codegen/catalog_tests.blood" ]; then
        rewrite codegen/catalog_tests.blood "s/^\\(    assert entries\\.len() == \\)[0-9][0-9]*\$/\\1$5/"
    fi
    if [ -f "$e_root/$ACCEPTED" ]; then
        # Back to its head: what an earlier update had accepted is not accepted of this one.
        grep '^#' "$e_root/$ACCEPTED" > "$work/edit" || true
        cat "$work/edit" > "$e_root/$ACCEPTED"
    fi
}

# ---- held DIR: reads old, new, date and the number of services of DIR into $old_commit,
# $new_commit, $day and $services_new, each held to its shape, and refuses a DIR that was
# not written for the pin of the checkout or whose archive may not be taken.
held() {
    if [ ! -f "$1/state" ] || [ "$(cat "$1/state")" != moved ]; then cannot "$1 says of no update that it is there"; fi
    if [ ! -f "$1/how" ] || [ "$(cat "$1/how")" != pr ]; then
        cannot "$1 holds no update to take: it has the comparison alone (a --local run without commits), or the reason why none could be made"
    fi
    for file in old new counts.txt update.tar; do
        if [ ! -f "$1/$file" ] || [ -L "$1/$file" ]; then cannot "$1 has no $file"; fi
    done
    old_commit=$(head -n 1 "$1/old")
    new_commit=$(head -n 1 "$1/new")
    if ! is_commit "$old_commit" || ! is_commit "$new_commit"; then cannot "$1 names something that is no commit"; fi
    [ "$old_commit" != "$new_commit" ] || cannot "$1 moves the pin to where it is"
    [ "$(pin_of "$root")" = "$old_commit" ] ||
        cannot "$1 was written for the pin $(short "$old_commit"), and scripts/fetch-models.sh pins $(short "$(pin_of "$root")")"
    day=''
    if [ -f "$1/date" ]; then
        day=$(head -n 1 "$1/date")
        printf '%s\n' "$day" | grep -Eq '^20[0-9]{2}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$' || cannot "$1 has '$day' for a date"
    fi
    services_new=$(awk -F '\t' '$1 == "services" { print $3 }' "$1/counts.txt" | head -n 1)
    printf '%s\n' "$services_new" | grep -Eq '^[1-9][0-9]{0,4}$' || cannot "$1 has '$services_new' for the number of services"
    packages=$(packages_of "$root")
    [ -n "$packages" ] || cannot "scripts/generate.sh names no checked-in client"
    # $packages is a list of names, split on purpose.
    # shellcheck disable=SC2086
    archive check "$1/update.tar" "$root" "$1/deleted" $packages > /dev/null || cannot "$1 holds an update that may not be taken: the line above says why. Nothing was written"
}

# ---- apply DIR: takes the update DIR holds in the checkout. Says what it wrote.
apply() {
    held "$1"
    edits "$root" "$old_commit" "$new_commit" "$day" "$services_new"
    # shellcheck disable=SC2086
    archive unpack "$1/update.tar" "$root" "$1/deleted" $packages || cannot "the update of $1 could not be written"
    echo "the pin is $(short "$new_commit"): scripts/fetch-models.sh, codegen/index.blood, the checked-in clients, and what quotes or counts the models"
}

# ---- text COUNTS CLASS HOW: the title and the text of the pull request or of the issue,
# written from the files of $out into $text_to/title and $text_to/body.md ($out without it).
text() {
    OLD_COMMIT=$old_commit NEW_COMMIT=$new_commit CLASS=$2 HOW=$3 OUT=$out REPO=$REPO PREFIX=$PREFIX PR_PREFIX=$PR_PREFIX \
        ACCEPTED=$ACCEPTED STEP=$STEP BRANCH=$BRANCH PACKAGES=$(packages_of "$root" | tr '\n' ' ') WRITE_TO=${text_to:-$out} \
        RUN_URL=${MODELS_WATCH_RUN_URL:-} python3 - "$1" <<'PY'
import datetime, os, re, sys

env = os.environ
old, new, cls, how, out, repo = env['OLD_COMMIT'], env['NEW_COMMIT'], env['CLASS'], env['HOW'], env['OUT'], env['REPO']
accepted_file, step = env['ACCEPTED'], env['STEP']
packages = env['PACKAGES'].split()
real = lambda c: re.fullmatch(r'[0-9a-f]{40}', c) is not None
short = lambda c: c[:7] if real(c) else c
link = lambda c: f'[`{short(c)}`]({repo}/commit/{c})' if real(c) else f'`{short(c)}`'

rows = [line.rstrip('\n').split('\t') for line in open(sys.argv[1])]
one = lambda key: next(r[1:] for r in rows if r[0] == key)
many = lambda key: [r[1:] for r in rows if r[0] == key]
n = lambda text: f'{int(text):,}'
plural = lambda count, word: f'{count:,} {word}' + ('' if count == 1 else 's')


# The most characters the text may have. GitHub takes 65,536 in an issue or a pull request.
LIMIT = 60000


class Block(list):
    """The lines of one code block of the text, without its fences."""
    # Which end is kept when the block has to be cut for the text to fit: the end of a log
    # says more than its start, the start of a list as much as its end.
    keep = 'start'
    # How many of its lines were cut for the text to fit.
    cut = 0

    def lines(self):
        note = f'... {plural(self.cut, "line")} cut here for this text to fit: run the comparison to see all of them'
        inside = list(self) or ['(nothing)']
        if self.cut:
            inside = [note] + inside if self.keep == 'end' else inside + [note]
        return ['```text'] + inside + ['```']

    def size(self):
        return sum(len(line) + 1 for line in self)


def fenced(lines, limit=200, width=400, keep='start'):
    """Lines that came out of the models, as a code block: nothing in it is read as markdown."""
    lines = [''.join(c for c in line.replace('`', "'") if ord(c) >= 32 or c == '\t')[:width] for line in lines]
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
        text += '\n**This text was cut here: it was longer than GitHub takes.**\n'
        cut = True
    return text, cut


def lines_of(name):
    try:
        with open(os.path.join(out, name), errors='replace') as f:
            return [line.rstrip('\n') for line in f]
    except OSError:
        return []


def tail(name, count):
    """The last lines of a file of $out, without the line generate.sh prints for each client."""
    return [line for line in lines_of(name) if not re.match(r'aws\.[a-z0-9]+: service ', line)][-count:]


def under(lines, heading):
    """The lines scripts/check-models-update.sh printed under `heading`, without their indent."""
    found, on = [], False
    for line in lines:
        if re.fullmatch(re.escape(heading) + r' \(\d+\):', line):
            on = True
        elif on and line.startswith('  '):
            found.append(line[2:])
        else:
            on = False
    return found


def checked_in(line):
    """Whether a line of the comparison is about a checked-in client or its test layer."""
    m = re.search(r'\baws\.([a-z0-9_]+)\b', line)
    return m is not None and (m.group(1) in packages or (m.group(1).endswith('test') and m.group(1)[:-4] in packages))


services, operations = one('services'), one('operations')
came, went, changed = many('new'), many('removed'), many('changed')
ours = [r for r in changed if r[3] == 'checked-in']
update = tail('update.out', 100000)
first = lambda name, otherwise: (lines_of(name) or [otherwise])[0]
checks = first('checks', 'yes')
table = [
    '| | Pinned | Latest |',
    '|---|---|---|',
    f'| Commit | {link(old)} | {link(new)} |',
    f'| Services | {n(services[0])} | {n(services[1])} |',
    f'| Operations | {n(operations[0])} | {n(operations[1])} |',
    '',
]
if real(old) and real(new):
    table += [f'What AWS changed: {repo}/compare/{old}...{new}', '']
moved = [f'{plural(len(came), "new service")}, {len(went)} removed, '
         f'{plural(len(changed), "model")} changed, {len(ours)} of them of a checked-in client.', '']
if came or went:
    moved += fenced([f'new service: {r[0]} ({plural(int(r[1]), "operation")})' for r in came]
                    + [f'service removed: {r[0]} ({plural(int(r[1]), "operation")})' for r in went]) + ['']
if many('unreadable'):
    moved += ['Models this could not read, counted with no operation:', ''] + fenced([r[0] for r in many('unreadable')]) + ['']
details = []
if changed:
    details += ['<details><summary>The models that changed, with their operations before and after</summary>', '']
    details += fenced([f'{r[0]}: {r[1]} -> {r[2]}' + ('  (checked in)' if r[3] == 'checked-in' else '') for r in changed], 500)
    details += ['', '</details>', '']
today = f'{datetime.datetime.now(datetime.timezone.utc):%Y-%m-%d}'
where = f' in [this run]({env["RUN_URL"]})' if env.get('RUN_URL') else ''
commit = new if real(new) else 'NEW_COMMIT'
before = old if real(old) else 'OLD_COMMIT'

if how == 'issue':
    verdict = {
        'gone': '**A service this repository has a client of is no longer among the models**: it is named below. '
                '`scripts/generate.sh` has no model to write that client from, so nothing was generated, no pull request '
                'could be made, and nothing is said here about the other clients. What becomes of that client is to be '
                'decided first; taking a client away removes what a program may name, which needs a minor release.',
        'failed': '**The generator refuses the newer models, or what it writes from them cannot be type-checked or compared.** '
                  'No pull request could be made, and nothing can be said about the clients until that is looked at: '
                  'the end of the log is below.',
    }[cls]
    body = [f"AWS's API models have moved past the commit this repository pins (`COMMIT` in `scripts/fetch-models.sh`), "
            'and the update could not be made into a pull request.', ''] + table + [verdict, ''] + moved
    if many('checked_in_gone'):
        body += ['**A service this repository has a client of is no longer among the models:**', '']
        body += fenced([r[0] for r in many('checked_in_gone')]) + ['']
    if cls == 'failed':
        body += ['### The end of the log', ''] + fenced(tail('generate.log', 40) + tail('update.err', 20), 60, keep='end') + ['']
    body += details
    body += [
        '### To take the update',
        '',
        'Once the generator writes every checked-in client from the newer models'
        + (' (`scripts/generate.sh` stops at the client whose service went, until its line there is dealt with)' if cls == 'gone' else '')
        + ', the daily run makes the pull request by itself, and this issue is closed. On a clone, with the pinned Blood on '
        'the `PATH`, `scripts/watch-models.sh --apply` takes the same update. Step by step it is:',
        '',
        '```sh',
        f"sed -i.bak 's/^COMMIT=.*/COMMIT={commit}/' scripts/fetch-models.sh && rm scripts/fetch-models.sh.bak",
        f"git grep -l {before} -- codegen docs | xargs sed -i.bak 's/{before}/{commit}/g' && find codegen docs -name '*.bak' -delete",
        'models="${TMPDIR:-/tmp}/api-models-aws"',
        'scripts/fetch-models.sh "$models"                 # every model, at the new commit',
        'scripts/index-models.sh "$models/models"          # codegen/index.blood, the catalog of `add` and `list`',
        'scripts/generate.sh "$models/models"              # the checked-in clients, and blood check',
        'blood test && blood lint',
        'scripts/check-add-client.sh "$models/models"',
        'scripts/watch-models.sh --verdict                 # what the update changes or removes, over every client',
        '```',
        '',
        '[Contributing](https://github.com/guizmaii-opensource/blood-aws/blob/main/docs/project/contributing.md#models-move) '
        'has the rest: the numbers of the website, and which kind of release carries the update.',
        '',
        '---',
        '',
        f'Written by `scripts/watch-models.sh`{where} on {today}. It rewrites this issue once a day while no pull request '
        'can be made, and closes it when one is, or when the pin is the latest commit. To try the comparison yourself: '
        '`scripts/watch-models.sh`, or `scripts/watch-models.sh --local OLD_MODELS NEW_MODELS`.',
    ]
    title = f'{env["PREFIX"]} {short(old)} \u2192 {short(new)}'
else:
    every_class = first('every', 'unknown')
    every = lines_of('every.out')
    broken, added = under(every, 'Changes or removes'), under(every, 'Adds')
    if every_class == 'unknown':
        # The comparison of every client was not made: what is known is the checked-in clients.
        broken, added = under(update, 'Changes or removes'), under(update, 'Adds')
    of_ours = lambda lines: sum(1 for line in lines if checked_in(line))
    scope = 'every client the generator writes' if every_class != 'unknown' else 'the checked-in clients'
    red = []
    body = []
    if broken:
        red.append('breaking')
        body += [
            f'**This update changes or removes {plural(len(broken), "declaration")} a program may name, '
            f'{of_ours(broken)} of them in the checked-in clients. CI is red on this pull request, and is meant to be**: '
            f'the step "{step}" of the job "Check, test, lint" fails until a person has accepted each line below.',
            '',
        ]
        body += fenced(broken, 150) + ['']
        body += [
            'A program that names one of these stops compiling, or means something else, when it moves to a release with '
            'these models. To accept them, on this branch:',
            '',
            '```sh',
            f'git fetch origin && git switch {env["BRANCH"]}' if env.get('BRANCH') else 'git switch THE_BRANCH',
            f'scripts/watch-models.sh --accept && git add {accepted_file} && git commit -m "Accept what the models of {short(new)} change or remove" && git push',
            '```',
            '',
            f'`{accepted_file}` then holds those lines, the step compares them with what it finds, and the review sees them '
            'in the diff. The release that carries this is a minor one, and its notes list every line of that file '
            '([Compatibility](https://github.com/guizmaii-opensource/blood-aws/blob/main/docs/project/compatibility.md)). '
            'From your commit on, the daily job leaves this branch alone.',
            '',
        ]
    elif every_class == 'unknown':
        body += ['**What the update does to every client could not be compared** (the end of this text says why). '
                 f'For the checked-in clients it {"only adds" if added else "changes no public declaration"}. '
                 f'The step "{step}" of CI makes the comparison again.', '']
    elif added:
        body += [f'**The update only adds**: {plural(len(added), "new declaration")} over {scope}, {of_ours(added)} of them in the '
                 'checked-in clients, and nothing a program may name changes or goes. A patch release may carry it.', '']
    else:
        body += [f'**No public declaration changes**, in {scope}: the models moved in what a program does not name '
                 '(documentation, endpoint rules, what goes on the wire).', '']
    refused = lines_of('refused')
    if refused:
        red.append('refused')
        body += [f'**The generator refuses {plural(len(refused), "newer model")}**, which it wrote a client from before. CI is red '
                 'for that too (the step "No model is refused" of the job "Generate every client"), until the generator '
                 'reads them:', '']
        body += fenced(refused, 60) + ['']
    if checks == 'no':
        red.append('checks')
        body += ['**With the newer clients this repository no longer type-checks** (`blood check`, the last step of '
                 '`scripts/generate.sh`): its own code names something that changed or went, and CI is red for that too. '
                 'The end of the log:', '']
        body += fenced(tail('generate.log', 40), 40, keep='end') + ['']
    if first('conformance', 'yes') == 'no':
        red.append('conformance')
        body += ['**The endpoint tests the newer models carry do not all pass** (`aws.conformance.main`), so '
                 '`docs/data/conformance.json` was left as it is. The job "Generate every client" runs them. The end of what '
                 'the program said:', '']
        body += fenced(tail('conformance.out', 30), 30, keep='end') + ['']
    if first('surface', 'yes') == 'no':
        red.append('surface')
        body += ['**`scripts/check-surface.sh` fails with the newer clients**: a hand-written package names a generated '
                 'type that changed or went. What it said:', '']
        body += fenced(tail('surface.out', 40), 40) + ['']
    body += [f"AWS's API models have moved past the commit this repository pins (`COMMIT` in `scripts/fetch-models.sh`). "
             'This moves the pin to the latest commit, with everything a program can write for that.', '']
    body += table + moved
    body += [
        '### What this pull request changes',
        '',
        'One commit, written by `scripts/watch-models.sh`, which writes the same on a clone (`--apply`):',
        '',
        '- `scripts/fetch-models.sh`: the pin. The same commit where the tests of the generator and two pages quote it.',
        '- `codegen/index.blood`: the catalog `baws add` and `baws list` read, written by `scripts/index-models.sh`; and the '
        'number of services `codegen/catalog_tests.blood` asserts.',
        '- The checked-in clients under `aws/`, written anew by `scripts/generate.sh`.',
        '- `docs/data/coverage.json` and `docs/data/conformance.json`, the numbers of the website, written from every '
        'client and from the endpoint tests of the newer models; the date of the models in `docs/data/facts.json`.',
        f'- `{accepted_file}` goes back to its head: nothing of this update is accepted yet.',
        '',
    ]
    body += fenced(lines_of('stat'), 80, keep='end') + ['']
    notes = lines_of('notes')
    if notes:
        body += ['Not written, and why:', ''] + fenced(notes, 20) + ['']
    body += ['### Before this is merged', '']
    body += [
        '- [ ] **CI is green on this branch.** A comment below links the run the job started. '
        + ('It is red as long as the lines at the top are not accepted' + (', and for the other reasons given there.' if len(red) > 1 else '.')
           if 'breaking' in red else ('It is red for the reasons at the top.' if red else
           'It regenerates the checked-in clients from the new pin and holds them against this commit, generates and '
           'type-checks every client, runs the endpoint tests, the unit tests and the examples against AWS Emulator.')),
        f'- [ ] **What AWS changed is read** (the link above), at least for the {len(ours)} checked-in '
        f'client{"" if len(ours) == 1 else "s"} that moved. The diff of this pull request is generated code: see "What you '
        'are trusting" below.',
    ]
    numbers = lines_of('numbers')
    if numbers:
        body += ['- [ ] **The numbers that prose states are brought up to date**: the README and the research page say how many '
                 'services and operations there are, per protocol too, and no program writes those sentences. These lines '
                 'still have the numbers of the pinned models; the pages of the releases (`docs/guide/upgrading.md`, '
                 '`docs/project/roadmap.md`) are left out, they say what was:', '']
        body += fenced(numbers, 70) + ['']
        body += ['  `pattern_wrong` in `docs/data/facts.json` quotes them too.']
    card = lines_of('card')
    if card:
        body += ['- [ ] **The picture of the link preview is drawn again, on this branch**: `docs/public/social.png` shows how '
                 'many services, operations and protocols are generated, and those numbers moved. Until it is drawn from the '
                 'new ones, "Build the website" fails on this branch, in `docs/scripts/pages.mjs`, with the sentence below, '
                 'and no site is built. The job that wrote this pull request has no browser to draw with and carries '
                 'text only, so a person draws it: on a checkout of this branch, `npm ci` in `docs/`, Playwright with its '
                 'Chromium (`npm install --global playwright && npx playwright install chromium`), then '
                 '`node docs/scripts/card.mjs`, and the picture is committed and pushed to this branch. A branch a person '
                 'pushed to is left alone by the daily job from then on, as the end of this text says.', '']
        body += fenced(card, 5) + ['']
    body += [
        '- [ ] **The notes of the release that carries this say so**: the pin, the services that came or went, and, for an '
        'update that changes or removes, every such line (`docs/guide/upgrading.md`, as for 1.4.0). '
        + ('This one needs a minor release.' if broken else 'A patch release may carry this one.'),
        '',
        '### What you are trusting',
        '',
        'Nobody has read the newer models. A job without any right to write ran this repository\'s generator on them and '
        'kept what it wrote; the job that pushed ran nothing of that. It took the files only as text, only into the '
        'directories of the generated clients, `codegen/index.blood` and the two files of numbers, refused links, '
        'executable files and any other path, and made the other edits itself from two commit ids, a date and a number. '
        'So no script, no workflow and no hand-written source is changed by this pull request, and the diff says so.',
        '',
        'What a green run then tells you is that the generated code compiles and passes the tests: CI **runs** it, with '
        'the token of a run that may only read. What it cannot tell you is that a model says what the service does. '
        'Merging trusts AWS\'s models at that commit as every release has, and trusts the generator not to write from a '
        'hostile model anything that does harm when a program calls it: `codegen/hostile_tests.blood` holds it to that '
        'for the cases it knows. Read the summary above and the diff of a client you use before you merge.',
        '',
    ]
    if every and every_class != 'unknown':
        body += [f'<details><summary>What <code>scripts/check-models-update.sh --adds</code> says of every client</summary>', '']
        body += fenced(every, 300) + ['', '</details>', '']
    elif update:
        body += [f'<details><summary>What <code>scripts/check-models-update.sh --adds</code> says of the checked-in clients</summary>', '']
        body += fenced(update, 300) + ['', '</details>', '']
    if every_class == 'unknown':
        body += ['Why every client could not be compared:', ''] + fenced(tail('every.err', 20), 20, keep='end') + ['']
    body += details
    body += [
        'GitHub starts no workflow for a push or a pull request that a workflow made with its own token, so the checks '
        'below this text are those of the runs the job started on the branch (`workflow_dispatch`), which a comment links. '
        'GitHub also lists runs of the pull request itself that wait for an approval ("action required"): they are made '
        'for every pull request of a bot, need no approval, and would skip every job, since a pull request\'s own run is '
        'for forks only. A push by a person to this branch starts the workflows as any push does. This branch is the '
        'job\'s: it is replaced as a whole when the models move again or the default branch goes on, unless somebody else '
        'has committed to it, and then it is left alone.',
        '',
        '---',
        '',
        f'Written by `scripts/watch-models.sh`{where} on {today}. It looks once a day, rewrites this text while the pin is '
        'behind, and closes the pull request when it is not. To see the same on a clone: `scripts/watch-models.sh`, and '
        '`scripts/watch-models.sh --apply` for the update.',
    ]
    title = f'{env["PR_PREFIX"]} {short(old)} \u2192 {short(new)}'
# Each block above is bounded in lines, not in characters: many long lines are more than
# GitHub takes, and then the longest blocks are cut further.
text, cut = fitted(body, LIMIT - 200)
if cut:
    text += '\nParts of this text were cut for it to fit, where it says so.\n'
with open(os.path.join(env['WRITE_TO'], 'body.md'), 'w') as f:
    f.write(text)
with open(os.path.join(env['WRITE_TO'], 'title'), 'w') as f:
    f.write(title + '\n')
PY
}

# ---- current WHY: the pin is where the models are.
current() {
    echo current > "$out/state"
    echo "$1" > "$out/summary"
}

# ---- finding CLASS HOW: writes what a run found into $out, and its text.
finding() {
    echo moved > "$out/state"
    echo "$1" > "$out/class"
    echo "$2" > "$out/how"
    text "$out/counts.txt" "$1" "$2"
    services=$(awk -F '\t' '$1 == "services" { print $3 }' "$out/counts.txt")
    operations=$(awk -F '\t' '$1 == "operations" { print $3 }' "$out/counts.txt")
    if [ -f "$out/every" ]; then over=", every client: $(cat "$out/every")"; else over=''; fi
    echo "$(cat "$out/title") (checked-in clients: $1$over; $services services, $operations operations)" > "$out/summary"
}

# ---- analyse OLD_MODELS NEW_MODELS: all of the update. Uses $out, $old_commit,
# $new_commit, $day, $work.
analyse() {
    old_models=$1
    new_models=$2
    for dir in "$old_models" "$new_models"; do
        [ -d "$dir" ] || cannot "no models directory at $dir"
    done
    count "$old_models" > "$work/old.tsv" || cannot "could not read the models at $old_models"
    count "$new_models" > "$work/new.tsv" || cannot "could not read the models at $new_models"
    services_of "$root" > "$work/checked-in"
    [ -s "$work/checked-in" ] || cannot "scripts/generate.sh names no checked-in client"
    compare "$work/old.tsv" "$work/new.tsv" "$work/checked-in" > "$out/counts.txt"
    services=$(awk -F '\t' '$1 == "services" { print $3 }' "$out/counts.txt")
    operations=$(awk -F '\t' '$1 == "operations" { print $3 }' "$out/counts.txt")
    if cmp -s "$work/old.tsv" "$work/new.tsv"; then
        current "no change: the models at $(short "$new_commit") are those at $(short "$old_commit") ($services services, $operations operations)"
        return 0
    fi
    : > "$out/update.out"
    : > "$out/update.err"
    if is_commit "$old_commit" && is_commit "$new_commit"; then
        echo "$old_commit" > "$out/old"
        echo "$new_commit" > "$out/new"
    fi

    # A checked-in client whose service is no longer among the models: scripts/generate.sh
    # stops at it ("no model for ...") before it has written the clients, so it is not
    # run. That a service went is a finding, and the text says which.
    gone=$(awk -F '\t' '$1 == "checked_in_gone" { n++ } END { print n + 0 }' "$out/counts.txt")
    if [ "$gone" -gt 0 ]; then
        echo "$me: scripts/generate.sh was not run: $gone of the services it writes a checked-in client from are no longer among the models" > "$out/generate.log"
        echo no > "$out/checks"
        finding gone issue
        return 0
    fi
    command -v blood > /dev/null 2>&1 || cannot "needs Blood on the PATH, as scripts/generate.sh does"
    blood --version > /dev/null 2>&1 || cannot "the blood on the PATH does not run"

    # An update is made when both commits are commits and, for scripts/index-models.sh,
    # the newer models are a checkout at theirs.
    how=text
    if is_commit "$old_commit" && is_commit "$new_commit" &&
        [ "$(git -C "$new_models" rev-parse -q --verify HEAD 2> /dev/null || true)" = "$new_commit" ]; then
        how='pr'
        [ "$(pin_of "$root")" = "$old_commit" ] || cannot "the checkout pins $(short "$(pin_of "$root")"), and the models compared are those of $(short "$old_commit")"
        if [ -n "$day" ]; then echo "$day" > "$out/date"; fi
    fi

    # The files of the checkout, as they are in the working tree, without what Git ignores
    # (the CRT, the caches), as a repository of its own: Git then says what the update changed.
    tree=$work/tree
    mkdir "$tree"
    (cd "$root" && git ls-files -z --cached --others --exclude-standard > "$work/files") ||
        cannot "$root is no Git checkout"
    (cd "$root" && tar --null -T "$work/files" -cf -) | (cd "$tree" && tar -xf -) ||
        cannot "could not copy the checkout to $tree"
    (cd "$tree" && git init -q . && git add -A . &&
        git -c user.name=watch -c user.email=watch@example.com commit -q -m "the checkout" > /dev/null) ||
        cannot "could not make a repository of the copy of the checkout"
    : > "$out/generate.log"
    : > "$out/notes"
    if [ "$how" = pr ]; then
        edits "$tree" "$old_commit" "$new_commit" "$day" "$services"
        status=0
        (cd "$tree" && sh scripts/index-models.sh "$new_models") >> "$out/generate.log" 2>&1 || status=$?
        if [ "$status" -ne 0 ]; then
            echo "$me: scripts/index-models.sh ended with status $status on the newer models: the catalog could not be written" >> "$out/generate.log"
            echo no > "$out/checks"
            finding failed issue
            return 0
        fi
    fi
    status=0
    (cd "$tree" && sh scripts/generate.sh "$new_models") >> "$out/generate.log" 2>&1 || status=$?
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
    echo "$checks" > "$out/checks"
    if [ "$written" -ne "$wanted" ]; then
        finding failed issue
        return 0
    fi
    status=0
    sh "$root/scripts/check-models-update.sh" --adds "$root" "$tree" > "$out/update.out" 2> "$out/update.err" || status=$?
    case $status in
        0) if grep -q '^ok: nothing changed' "$out/update.out"; then class=same; else class=adds; fi ;;
        1) class=breaking ;;
        *)
            echo "$me: scripts/check-models-update.sh ended with status $status" >> "$out/update.err"
            finding failed issue
            return 0
            ;;
    esac
    # Clients that only gained something and a workspace that no longer type-checks do
    # not go together: that is for a person to look at.
    if [ "$checks" = no ] && [ "$class" != breaking ]; then
        finding failed issue
        return 0
    fi
    if [ "$how" = text ]; then
        finding "$class" text
        return 0
    fi

    # Every client, for the numbers of the website and for the endpoint tests.
    sh "$tree/scripts/generate.sh" --all --no-check "$new_models" "$work/all" > "$work/all.log" 2>&1 || {
        tail -n 20 "$work/all.log" >&2
        cannot "scripts/generate.sh --all did not get through the newer models: the lines above are the end of its log"
    }
    awk -F '\t' '$1 == "refused" { print $2 ": " $3 }' "$work/all/report.tsv" > "$out/refused"
    if [ ! -f "$tree/docs/scripts/coverage.mjs" ] || ! command -v node > /dev/null 2>&1; then
        echo "docs/data/coverage.json and docs/data/conformance.json: there was no node to run docs/scripts/coverage.mjs and conformance.mjs with" >> "$out/notes"
    else
        (cd "$tree" && node docs/scripts/coverage.mjs "$new_models" "$work/all/report.tsv") > "$work/coverage.log" 2>&1 || {
            tail -n 20 "$work/coverage.log" >&2
            cannot "docs/scripts/coverage.mjs failed on the newer models: the lines above are the end of what it said"
        }
        (cd "$tree" && blood build aws.conformance.main --release -o "$work/conformance") > "$work/conformance.log" 2>&1 || {
            tail -n 20 "$work/conformance.log" >&2
            cannot "aws.conformance.main did not build with the newer clients: the lines above are the end of the log"
        }
        if "$work/conformance" "$new_models" "$work/all" > "$out/conformance.out" 2>&1 &&
            (cd "$tree" && node docs/scripts/conformance.mjs "$out/conformance.out") > "$work/conformance.log" 2>&1; then
            echo yes > "$out/conformance"
        else
            (cd "$tree" && git checkout -q -- docs/data/conformance.json)
            echo no > "$out/conformance"
            echo "docs/data/conformance.json: the endpoint tests of the newer models do not all pass, or what the program said could not be read" >> "$out/notes"
        fi
    fi

    # Every client of both model sets, by the generator of the copy: the judge of --verdict.
    status=0
    every "$old_models" "$new_models" "$tree" "$out/every.out" || status=$?
    cp "$work/every.err" "$out/every.err"
    case $status in
        0) if grep -q '^ok: nothing changed' "$out/every.out"; then echo same > "$out/every"; else echo adds > "$out/every"; fi ;;
        1) echo breaking > "$out/every" ;;
        *) echo unknown > "$out/every" ;;
    esac

    status=0
    (cd "$tree" && sh scripts/check-surface.sh) > "$out/surface.out" 2>&1 || status=$?
    if [ "$status" -eq 0 ]; then echo yes > "$out/surface"; else echo no > "$out/surface"; fi

    # What changed in the copy: each file is one the update may change, and those of step 3
    # are packed.
    packages=$(packages_of "$root" | tr '\n' ' ')
    (cd "$tree" && git add -A . && git diff --cached --no-renames --name-status > "$work/changed" &&
        git diff --cached --no-renames --stat=100 > "$out/stat") || cannot "could not read what the update changed"
    : > "$work/packed"
    : > "$out/deleted"
    tab=$(printf '\t')
    while IFS=$tab read -r kind path; do
        ours "$path" "$packages" || cannot "the update changed $path, which is no file of an update"
        case $kind:$path in
            [AM]:scripts/fetch-models.sh | [AM]:"$ACCEPTED" | [AM]:docs/data/facts.json | [AM]:codegen/*_tests.blood | [AM]:docs/*.md) ;;
            [AM]:*) echo "$path" >> "$work/packed" ;;
            D:aws/*) echo "$path" >> "$out/deleted" ;;
            *) cannot "the update did to $path what an update does not do ($kind)" ;;
        esac
    done < "$work/changed"
    [ -s "$out/deleted" ] || rm -f "$out/deleted"
    archive pack "$out/update.tar" "$tree" "$work/packed" || cannot "could not pack the update"

    # The lines that still state the numbers of the pinned models, for a person.
    : > "$out/numbers"
    old_services=$(awk -F '\t' '$1 == "services" { print $2 }' "$out/counts.txt")
    old_operations=$(awk -F '\t' '$1 == "operations" { print $2 }' "$out/counts.txt")
    if [ "$old_services" != "$services" ] || [ "$old_operations" != "$operations" ]; then
        set -- -e "$(python3 -c 'import sys; print(f"{int(sys.argv[1]):,}")' "$old_operations")"
        if [ "$old_services" != "$services" ]; then set -- "$@" -e "$old_services"; fi
        (cd "$tree" && git grep -n -w -F "$@" -- README.md 'docs/*.md' 'scripts/*.sh' \
            ':!docs/guide/upgrading.md' ':!docs/project/roadmap.md' | cut -c1-160 > "$out/numbers") || true
    fi
    # The picture of the link preview, which shows three numbers of docs/data/coverage.json
    # and which no job draws (it takes a browser): the sentence docs/scripts/pages.mjs would
    # stop the build of the website with, when the numbers written above are no longer the
    # picture's. Nothing, when the picture still holds or nothing can say.
    : > "$out/card"
    if [ -f "$tree/docs/scripts/card.mjs" ] && [ -f "$tree/docs/public/social.png" ] && command -v node > /dev/null 2>&1; then
        (cd "$tree" && node --input-type=module -e '
            const { cardProblem } = await import("./docs/scripts/card.mjs")
            const problem = cardProblem()
            if (problem) console.log(problem)
        ' | cut -c1-400 > "$out/card") 2> /dev/null || : > "$out/card"
    fi
    finding "$class" pr
}

# ---- verdict BASE HOW: HOW is `check` or `accept`.
verdict() {
    base=$1
    new_commit=$(pin_of "$root")
    [ -n "$new_commit" ] || cannot "scripts/fetch-models.sh pins no commit"
    old_commit=$(git -C "$root" show "$base:scripts/fetch-models.sh" 2> /dev/null | sed -n 's/^COMMIT=\([0-9a-f]\{40\}\)$/\1/p') || old_commit=''
    [ -n "$old_commit" ] || cannot "cannot read the pin of $base: is it fetched? (git fetch origin)"
    if [ "$old_commit" = "$new_commit" ]; then
        echo "ok: this checkout pins the models $base pins ($(short "$new_commit")): there is no update of the models to judge"
        return 0
    fi
    command -v blood > /dev/null 2>&1 || cannot "needs Blood on the PATH, as scripts/generate.sh does"
    cache=${MODELS_WATCH_DIR:-$HOME/.cache/blood-aws/models-watch}
    MODELS_COMMIT=$old_commit sh "$root/scripts/fetch-models.sh" "$cache/pinned" > /dev/null || cannot "could not fetch the models at $old_commit"
    MODELS_COMMIT=$new_commit sh "$root/scripts/fetch-models.sh" "$cache/latest" > /dev/null || cannot "could not fetch the models at $new_commit"
    status=0
    every "$cache/pinned/models" "$cache/latest/models" "$root" "$work/every.out" || status=$?
    if [ "$status" -gt 1 ]; then
        cat "$work/every.err" >&2
        cannot "scripts/check-models-update.sh could not compare the clients of the two model sets (status $status)"
    fi
    cat "$work/every.out"
    echo
    if [ "$2" = accept ]; then
        breaks "$work/every.out" > "$work/breaks"
        {
            if [ -f "$root/$ACCEPTED" ] && grep -q '^#' "$root/$ACCEPTED"; then grep '^#' "$root/$ACCEPTED"; fi
            cat "$work/breaks"
        } > "$work/edit"
        cat "$work/edit" > "$root/$ACCEPTED"
        echo "$ACCEPTED now accepts the $(wc -l < "$work/breaks" | tr -d ' ') lines above under \"Changes or removes\", of the update from $(short "$old_commit") to $(short "$new_commit"). Commit it, and name the lines in the notes of the release."
        return 0
    fi
    judge "$work/every.out" "$root/$ACCEPTED" "$old_commit" "$new_commit"
}

# ---- pr DIR HOW: HOW is `run` or `print`.
pr() {
    dir=$1
    how=$2
    base=${MODELS_WATCH_BASE:-main}
    [ -f "$dir/state" ] || cannot "$dir is not what a run of this script wrote (no state in it)"
    state=$(cat "$dir/state")
    command -v gh > /dev/null 2>&1 || cannot "--pr needs gh"
    cd "$root"
    # What is said on GitHub is written here, by this script, from the lists of DIR: the
    # title and the text DIR came with are not used.
    said=$work/said
    mkdir -p "$said"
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
                act pr close "$number" --comment "The pin is where AWS's models are: nothing is newer than the commit scripts/fetch-models.sh pins."
                echo "closed #$number: the pin is current"
            fi
            if [ -n "$remote" ] && [ "$theirs" = yes ]; then
                echo "left the branch $BRANCH as it is: it holds a commit that is not this job's"
            elif [ -n "$remote" ]; then
                if [ "$how" = print ]; then would git push origin --delete "$BRANCH"; else
                    git push -q origin --delete "$BRANCH" || cannot "could not delete the branch $BRANCH"
                fi
                echo "deleted the branch $BRANCH"
            elif [ -z "$number" ]; then
                echo "nothing to do: the pin is current, and there is no pull request and no branch"
            fi
            # An issue that says no pull request could be made has nothing left to say.
            echo current > "$said/state"
            echo "nothing is newer than the commit scripts/fetch-models.sh pins" > "$said/summary"
            issue "$said" "$how"
            ;;
        moved)
            if [ ! -f "$dir/how" ] || [ ! -f "$dir/class" ] || [ ! -f "$dir/counts.txt" ]; then cannot "$dir has no way, no class or no counts"; fi
            class=$(head -n 1 "$dir/class")
            out=$dir
            text_to=$said
            case $(head -n 1 "$dir/how"):$class in
                issue:gone | issue:failed)
                    # No tree could be written: the issue says why, as it did before there
                    # were pull requests.
                    old_commit=$(head -n 1 "$dir/old" 2> /dev/null || true)
                    new_commit=$(head -n 1 "$dir/new" 2> /dev/null || true)
                    if ! is_commit "$old_commit" || ! is_commit "$new_commit"; then cannot "$dir names something that is no commit"; fi
                    text "$dir/counts.txt" "$class" issue || cannot "the text of the issue could not be written from $dir"
                    if [ -n "$number" ]; then echo "left #$number as it is: it carries models the generator could write the clients from"; fi
                    echo moved > "$said/state"
                    issue "$said" "$how"
                    return 0
                    ;;
                pr:same | pr:adds | pr:breaking) ;;
                *) cannot "$dir holds no update to take: it has the comparison alone, or says something this script does not write" ;;
            esac
            held "$dir"
            text "$dir/counts.txt" "$class" pr || cannot "the text of the pull request could not be written from $dir"
            [ "$(wc -c < "$said/body.md")" -le 65000 ] || cannot "the text written from $dir is longer than GitHub takes"
            # The title is written here, from the commits that were just held to their shape.
            title="$PR_PREFIX $(short "$old_commit") → $(short "$new_commit")"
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
                would git commit --author "$BOT_NAME <$BOT_EMAIL>" -m "$title" -- "the update of scripts/watch-models.sh --apply"
                would git push --force-with-lease="refs/heads/$BRANCH:$remote" origin "HEAD:refs/heads/$BRANCH" -- "unless the branch has those files already"
                head=${remote:-HEAD}
                pushed=yes
            else
                [ -z "$(git status --porcelain)" ] || cannot "the checkout has changes of its own: --pr commits in it"
                git checkout -q --detach || cannot "git checkout --detach failed"
                apply "$dir"
                git add -A . || cannot "git add failed"
                # Every file that changed is one an update changes, and nothing else.
                git diff --cached --no-renames --name-only > "$work/staged" || cannot "git diff failed"
                [ -s "$work/staged" ] || cannot "the update changed nothing"
                while IFS= read -r path; do
                    ours "$path" "$packages" || cannot "the update changed $path, which is no file of an update"
                done < "$work/staged"
                if git diff --cached --summary | grep -Eq 'mode change|create mode 100755|create mode 120000'; then
                    cannot "the update changed the mode of a file, or made a link or an executable one"
                fi
                {
                    echo "$title"
                    echo
                    echo "aws/api-models-aws: $old_commit -> $new_commit"
                    echo "The checked-in clients: $class."
                    echo
                    echo "Written by scripts/watch-models.sh --apply."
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
            fi
            if [ -n "$number" ]; then
                act pr edit "$number" --title "$title" --body-file "$said/body.md"
                echo "rewrote #$number: $title"
            elif [ "$how" = print ]; then
                would gh pr create --head "$BRANCH" --base "$base" --title "$title" --body-file "$said/body.md"
                number=NUMBER
            else
                url=$(gh pr create --head "$BRANCH" --base "$base" --title "$title" --body-file "$said/body.md" 2> "$work/gh.err") || {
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
                # A push with the token of a workflow starts none: CI and the build of the
                # website, which reads docs/data, are started by hand.
                act workflow run ci.yml --ref "$BRANCH"
                act workflow run website.yml --ref "$BRANCH"
                run=''
                tries=0
                while [ "$how" = run ] && [ -z "$run" ] && [ "$tries" -lt 8 ]; do
                    sleep "${MODELS_WATCH_WAIT:-5}"
                    run=$(gh run list --workflow ci.yml --branch "$BRANCH" --event workflow_dispatch --limit 5 --json url,headSha \
                        --jq "[.[] | select(.headSha == \"$head\")][0].url // empty") || run=''
                    tries=$((tries + 1))
                done
                case $run in
                    https://github.com/*/actions/runs/*) note="CI was started on \`$(echo "$head" | cut -c1-7)\`, the commit of this branch: $run" ;;
                    *) note="CI was started on this branch (\`gh workflow run ci.yml --ref $BRANCH\`). Its run is the newest of the branch in the Actions page: no address of it was there to link yet." ;;
                esac
                case $(head -n 1 "$dir/every" 2> /dev/null || echo unknown) in
                    breaking) note="$note

It is expected to be red: the update changes or removes what a program may name, and the step \"$STEP\" fails until those lines are accepted. The text above has them." ;;
                esac
                note="$note

The runs of the pull request itself that GitHub lists as waiting for an approval (\"action required\") need none: for a branch of this repository they skip every job."
                act pr comment "$number" --body "$note"
                echo "started CI on $BRANCH"
            fi
            # An issue of the days when no pull request could be made is closed, with where to look.
            open=$(gh issue list --state open --label "$LABEL" --limit 100 --json number,title \
                --jq "sort_by(-.number) | .[] | select(.title | startswith(\"$PREFIX\")) | .number") || cannot "gh issue list failed"
            for issue_number in $open; do
                case $issue_number in *[!0-9]* | '') cannot "gh issue list gave '$issue_number' for a number" ;; esac
                act issue close "$issue_number" --reason completed --comment "The update is a pull request now: #$number, \"$title\"."
                echo "closed the issue #$issue_number: #$number carries the update"
            done
            ;;
        *) cannot "$dir/state says '$state'" ;;
    esac
}

# ---- The self-test: the counting, the texts, the archive, the verdict and the pull
# request, on models, a repository and a `gh` of its own.
self_test() {
    dir=$(mktemp -d "${TMPDIR:-/tmp}/watch-models.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    work=$dir/work
    mkdir "$work"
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
    quiet() { "$@" > /dev/null 2>&1; }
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

    # The text of the pull request, for each thing an update can do, with what
    # check-models-update.sh could have said, and with a name that tries to be more than a name.
    out=$dir/out
    mkdir "$out"
    old_commit=1111111111111111111111111111111111111111
    new_commit=2222222222222222222222222222222222222222
    # The backquotes are text here, not a command.
    # shellcheck disable=SC2016
    printf 'Adds (2):\n  new operation: aws.sqs.Sqs.purge @someone `x` [l](http://e)\n  new package: aws.freshone\nok: the update only adds (2 additions): a patch release may carry it\n' > "$out/every.out"
    echo adds > "$out/every"
    printf ' aws/sqs/service.blood | 4 ++++\n 1 file changed\n' > "$out/stat"
    printf 'README.md:27:  All 3 services\n' > "$out/numbers"
    text "$dir/counts.txt" adds pr
    check "the title" "$out/title" "AWS models: 1111111 → 2222222"
    check "the text of an update that adds" "$out/body.md" \
        '| Services | 3 | 3 |' '| Operations | 9 | 8 |' '**The update only adds**: 2 new declarations over every client' \
        '1 of them in the' 'new service: fresh-one (2 operations)' 'service removed: gone (4 operations)' \
        'sqs: 3 -> 4  (checked in)' "compare/$old_commit...$new_commit" \
        "  new operation: aws.sqs.Sqs.purge @someone 'x' [l](http://e)" \
        'aws/sqs/service.blood | 4 ++++' 'README.md:27:  All 3 services' '### What you are trusting' \
        'A patch release may carry this one.' 'wait for an approval ("action required")'
    if grep -q 'CI is red' "$out/body.md"; then
        echo "self-test: the text of an update that adds says CI is red" >&2
        failed=1
    fi
    # The picture of the link preview: asked for when its numbers moved, and only then.
    if grep -q 'picture of the link preview is drawn again' "$out/body.md"; then
        echo "self-test: the text asks for a picture whose numbers did not move" >&2
        failed=1
    fi
    # shellcheck disable=SC2016
    printf 'docs/public/social.png shows services=3, and docs/data/coverage.json now says services=4 @someone `x`\n' > "$out/card"
    text "$dir/counts.txt" adds pr
    # shellcheck disable=SC2016
    check "the text of an update that moves the numbers of the picture" "$out/body.md" \
        '**The picture of the link preview is drawn again, on this branch**' '"Build the website" fails on this branch' \
        '`node docs/scripts/card.mjs`' "now says services=4 @someone 'x'"
    rm "$out/card"
    # Everything of the models is inside a code block: outside of one, no line has an @.
    if awk '/^```/ { inside = !inside; next } !inside && /@/ { found = 1 } END { exit !found }' "$out/body.md"; then
        echo "self-test: the text has an @ outside a code block" >&2
        failed=1
    fi
    printf 'Adds (1):\n  new package: aws.freshone\nChanges or removes (2):\n  operation removed: aws.sqs.Sqs.send\n  package removed: aws.gone\nThe update changes or removes 2 declarations: it needs a minor release, and its notes list them.\n' > "$out/every.out"
    echo breaking > "$out/every"
    text "$dir/counts.txt" breaking pr
    check "the text of an update that breaks" "$out/body.md" \
        '**This update changes or removes 2 declarations a program may name, 1 of them in the checked-in clients. CI is red' \
        "the step \"$STEP\"" 'operation removed: aws.sqs.Sqs.send' 'package removed: aws.gone' \
        "scripts/watch-models.sh --accept && git add $ACCEPTED" "git switch $BRANCH" 'This one needs a minor release.'
    # The lines that break are the first thing the text says.
    if [ "$(sed -n 1p "$out/body.md" | cut -c1-30)" != '**This update changes or remov' ] ||
        [ "$(grep -n 'operation removed' "$out/body.md" | head -n 1 | cut -d : -f 1)" -gt 6 ]; then
        echo "self-test: the text of an update that breaks does not start with what it breaks" >&2
        failed=1
    fi
    echo no > "$out/checks"
    printf 'error: no operation of that name\n' > "$out/generate.log"
    # shellcheck disable=SC2016
    printf 'neptune: service `x` has a shape this generator does not read\n' > "$out/refused"
    text "$dir/counts.txt" breaking pr
    check "the text of an update this repository does not build with" "$out/body.md" \
        'CI is red' 'no longer type-checks' 'error: no operation of that name' \
        '**The generator refuses 1 newer model**' "neptune: service 'x' has a shape"
    rm "$out/checks" "$out/refused"
    printf 'ok: nothing changed\n' > "$out/every.out"
    echo same > "$out/every"
    text "$dir/counts.txt" same pr
    check "the text of an update that changes no client" "$out/body.md" '**No public declaration changes**'
    # The text of the issue, when no pull request can be made.
    printf 'line one\nthe generator said no\n' > "$out/generate.log"
    text "$dir/counts.txt" failed issue
    check "the title of the issue" "$out/title" "AWS models moved: 1111111 → 2222222"
    check "the text of a failure" "$out/body.md" 'The generator refuses the newer models' 'the generator said no' \
        'could not be made into a pull request' "COMMIT=$new_commit" 'scripts/watch-models.sh --apply'
    i=0
    printf 'Changes or removes (5000):\n' > "$out/every.out"
    while [ "$i" -lt 5000 ]; do
        echo "  member removed: aws.sqs.A$i.b" >> "$out/every.out"
        i=$((i + 1))
    done
    echo breaking > "$out/every"
    text "$dir/counts.txt" breaking pr
    check "a long comparison" "$out/body.md" '... and 4,850 more lines' 'changes or removes 5,000 declarations'
    if [ "$(wc -c < "$out/body.md")" -ge 60000 ]; then
        echo "self-test: the text of a long comparison is too long for GitHub" >&2
        failed=1
    fi
    if grep -q 'cut here' "$out/body.md"; then
        echo "self-test: a text that fits says it was cut" >&2
        failed=1
    fi
    # Lines that are long as well as many: they are more than GitHub takes, so the blocks
    # are cut further, the longest first, a log from its start, and the text says so.
    long=$(awk 'BEGIN { for (i = 0; i < 38; i++) printf "0123456789"; }')
    i=0
    printf 'Changes or removes (300):\n' > "$out/every.out"
    : > "$out/generate.log"
    while [ "$i" -lt 300 ]; do
        echo "  member removed: aws.sqs.A$i.$long" >> "$out/every.out"
        echo "log line $i $long" >> "$out/generate.log"
        i=$((i + 1))
    done
    echo no > "$out/checks"
    text "$dir/counts.txt" breaking pr
    rm "$out/checks"
    check "a comparison of long lines" "$out/body.md" \
        'cut here for this text to fit' 'Parts of this text were cut' \
        'member removed: aws.sqs.A0.0123456789' 'log line 299 0123456789' \
        'CI is red' '### Before this is merged' 'It looks once a day'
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
    text "$dir/counts.txt" failed issue
    check "a failure with a long log" "$out/body.md" 'log line 299 0123456789' 'The generator refuses the newer models'

    # The verdict, on what the comparison could have said and on a file of accepted lines.
    printf 'Adds (1):\n  new package: aws.freshone\nChanges or removes (2):\n  operation removed: aws.sqs.Sqs.send\n  package removed: aws.gone\nThe update changes or removes 2 declarations.\n' > "$dir/every.out"
    printf '# What is accepted.\n' > "$dir/accepted"
    status=0
    judge "$dir/every.out" "$dir/accepted" "$old_commit" "$new_commit" > "$dir/said" 2>&1 || status=$?
    check "a verdict on lines nobody accepted" "$dir/said" 'changes or removes 2 declarations' 'Not accepted (2):' \
        '  operation removed: aws.sqs.Sqs.send' '  package removed: aws.gone' 'scripts/watch-models.sh --accept'
    [ "$status" -eq 1 ] || { echo "self-test: lines nobody accepted passed the verdict" >&2; failed=1; }
    printf '# What is accepted.\npackage removed: aws.gone\n' > "$dir/accepted"
    status=0
    judge "$dir/every.out" "$dir/accepted" "$old_commit" "$new_commit" > "$dir/said" 2>&1 || status=$?
    check "a verdict on lines accepted in part" "$dir/said" 'accepts 1 of them. Not accepted (1):' '  operation removed: aws.sqs.Sqs.send'
    if [ "$status" -ne 1 ] || grep -q '^  package removed' "$dir/said"; then
        echo "self-test: the verdict on lines accepted in part passed, or named the accepted one" >&2
        failed=1
    fi
    printf '# What is accepted.\n  package removed: aws.gone  \noperation removed: aws.sqs.Sqs.send\n' > "$dir/accepted"
    status=0
    judge "$dir/every.out" "$dir/accepted" "$old_commit" "$new_commit" > "$dir/said" 2>&1 || status=$?
    check "a verdict on accepted lines" "$dir/said" "ok: the models at 2222222 change or remove 2 declarations" 'accepts each of them'
    [ "$status" -eq 0 ] || { echo "self-test: accepted lines failed the verdict" >&2; failed=1; }
    echo 'member removed: aws.sqs.Of.yesterday' >> "$dir/accepted"
    status=0
    judge "$dir/every.out" "$dir/accepted" "$old_commit" "$new_commit" > "$dir/said" 2>&1 || status=$?
    check "a verdict on a line of an earlier update" "$dir/said" 'accepts 1 line(s) that the update' '  member removed: aws.sqs.Of.yesterday'
    [ "$status" -eq 1 ] || { echo "self-test: a line of an earlier update passed the verdict" >&2; failed=1; }
    printf 'Adds (1):\n  new package: aws.freshone\nok: the update only adds\n' > "$dir/every.out"
    printf '# What is accepted.\n' > "$dir/accepted"
    status=0
    judge "$dir/every.out" "$dir/accepted" "$old_commit" "$new_commit" > "$dir/said" 2>&1 || status=$?
    check "a verdict on an update that adds" "$dir/said" 'ok: the models at 2222222 change or remove nothing'
    [ "$status" -eq 0 ] || { echo "self-test: an update that adds failed the verdict" >&2; failed=1; }

    # A service a client is checked in for went: a whole run, which needs no Blood since the
    # generator is not run, ends with the status 0 and with the text that names the service.
    # The models are one for each service scripts/generate.sh writes a client from, and
    # the newer ones lack the first of them.
    lost=''
    for service in $(services_of "$root"); do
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
        check "the way of a checked-in service that went" "$dir/went/how" issue
        check "the state of a checked-in service that went" "$dir/went/state" moved
        check "the summary of a checked-in service that went" "$dir/went/summary" "AWS models moved: 1111111 → 2222222 (checked-in clients: gone;"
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
        check "what a run on a checked-in service that went prints" "$dir/went.said" 'title: AWS models moved:'
        check "the log of a checked-in service that went" "$dir/went/generate.log" 'scripts/generate.sh was not run'
        if grep -q 'no longer type-checks' "$dir/went/body.md"; then
            echo "self-test: the text of a checked-in service that went says a type check failed, and none was run" >&2
            failed=1
        fi
    fi

    # A repository with what an update reads and writes, and where it is pushed from.
    tree=$dir/tree
    first=$(packages_of "$root" | sed -n 1p)
    quiet git init --bare -b main "$dir/origin.git"
    quiet git init -b main "$tree"
    mkdir -p "$tree/scripts" "$tree/codegen" "$tree/aws/$first" "$tree/aws/${first}test" "$tree/aws/crt" "$tree/docs/data" "$tree/docs/guide" "$tree/api"
    cp "$root/scripts/watch-models.sh" "$root/scripts/watch-lib.sh" "$root/scripts/generate.sh" "$tree/scripts/"
    printf '#!/bin/sh\nCOMMIT=%s\n' "$old_commit" > "$tree/scripts/fetch-models.sh"
    chmod 755 "$tree/scripts/fetch-models.sh"
    printf 'priv const MODELS_COMMIT: str = "%s"\n' "$old_commit" > "$tree/codegen/index.blood"
    printf 'test "t" {\n    assert is_commit_id("%s")\n    assert entries.len() == 3\n}\n' "$old_commit" > "$tree/codegen/catalog_tests.blood"
    printf '// Models: at %s.\npub service S {}\n' "$old_commit" > "$tree/aws/$first/service.blood"
    echo 'pub struct Old {}' > "$tree/aws/$first/waiters.blood"
    echo 'hand-written' > "$tree/aws/crt/crt.blood"
    printf '{\n  "models": {\n    "date": "2026-01-01"\n  }\n}\n' > "$tree/docs/data/facts.json"
    echo '{"totals": 3}' > "$tree/docs/data/coverage.json"
    printf 'The models at commit %s.\n' "$old_commit" > "$tree/docs/guide/generating.md"
    printf '# What is accepted.\nmember removed: aws.sqs.Of.yesterday\n' > "$tree/$ACCEPTED"
    (cd "$tree" && git add . && git -c user.name=somebody -c user.email=somebody@example.com commit -q -m first &&
        git remote add origin "$dir/origin.git" && quiet git push origin main)
    # What a run that looked would have left: the files of step 3, as the generator would
    # have written them, packed by this script.
    made=$dir/made
    mkdir -p "$made/aws/$first" "$made/aws/${first}test" "$made/codegen" "$made/docs/data"
    printf 'priv const MODELS_COMMIT: str = "%s"\n' "$new_commit" > "$made/codegen/index.blood"
    printf '// Models: at %s.\npub service S { fn more() }\n' "$new_commit" > "$made/aws/$first/service.blood"
    echo 'pub layer T {}' > "$made/aws/${first}test/test.blood"
    echo '{"totals": 4}' > "$made/docs/data/coverage.json"
    printf '%s\n' codegen/index.blood "aws/$first/service.blood" "aws/${first}test/test.blood" docs/data/coverage.json > "$dir/names"
    out=$dir/out2
    mkdir "$out"
    archive pack "$out/update.tar" "$made" "$dir/names"
    echo "aws/$first/waiters.blood" > "$out/deleted"
    echo moved > "$out/state"
    echo adds > "$out/class"
    echo adds > "$out/every"
    echo pr > "$out/how"
    echo "$old_commit" > "$out/old"
    echo "$new_commit" > "$out/new"
    echo 2026-02-03 > "$out/date"
    printf 'services\t3\t4\noperations\t9\t12\n' > "$out/counts.txt"
    # A title and a text that the job which looked could have written: neither is used.
    echo "AWS models: 1111111 → 2222222 @everyone" > "$out/title"
    echo "the text of somebody else, @everyone" > "$out/body.md"
    echo "summary @everyone" > "$out/summary"

    # --apply on a copy: the edits and the files, and nothing else.
    cp -R "$tree" "$dir/copy"
    if ! sh "$dir/copy/scripts/watch-models.sh" --apply "$out" > "$dir/said" 2>&1; then
        echo "self-test: --apply failed" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    fi
    (cd "$dir/copy" && git add -A . && git diff --cached --name-status | tr '\t' ' ' > "$dir/applied" && git diff --cached --summary > "$dir/applied.summary")
    check "what --apply changed" "$dir/applied" "M $ACCEPTED" "M aws/$first/service.blood" "D aws/$first/waiters.blood" \
        "A aws/${first}test/test.blood" 'M codegen/catalog_tests.blood' 'M codegen/index.blood' 'M docs/data/coverage.json' \
        'M docs/data/facts.json' 'M docs/guide/generating.md' 'M scripts/fetch-models.sh'
    if [ "$(wc -l < "$dir/applied" | tr -d ' ')" -ne 10 ] || grep -Eq 'mode change|100755' "$dir/applied.summary"; then
        echo "self-test: --apply changed another file, or the mode of one" >&2
        cat "$dir/applied" "$dir/applied.summary" >&2
        failed=1
    fi
    check "the pin after --apply" "$dir/copy/scripts/fetch-models.sh" "COMMIT=$new_commit"
    check "the tests of the generator after --apply" "$dir/copy/codegen/catalog_tests.blood" "is_commit_id(\"$new_commit\")" 'entries.len() == 4'
    check "the date of the models after --apply" "$dir/copy/docs/data/facts.json" '"date": "2026-02-03"'
    check "a page after --apply" "$dir/copy/docs/guide/generating.md" "commit $new_commit."
    if [ "$(cat "$dir/copy/$ACCEPTED")" != '# What is accepted.' ]; then
        echo "self-test: --apply left a line of an earlier update accepted" >&2
        failed=1
    fi

    # What is refused of an archive: each of these, and then nothing is written.
    refused() {
        # refused WHAT WANTED: the archive at $dir/bad/update.tar is refused, saying WANTED.
        cp "$out/old" "$out/new" "$out/date" "$out/counts.txt" "$out/state" "$out/how" "$dir/bad/"
        rm -rf "$dir/copy"
        cp -R "$tree" "$dir/copy"
        status=0
        sh "$dir/copy/scripts/watch-models.sh" --apply "$dir/bad" > "$dir/said" 2>&1 || status=$?
        (cd "$dir/copy" && git status --porcelain > "$dir/status")
        if [ "$status" -ne 2 ] || [ -s "$dir/status" ] || [ -e "$dir/escaped" ] || ! grep -qF -- "$2" "$dir/said"; then
            echo "self-test: $1 was not refused whole (status $status), or not for: $2" >&2
            sed 's/^/    /' "$dir/said" "$dir/status" >&2
            failed=1
        fi
    }
    hostile() {
        # hostile KIND: writes $dir/bad/update.tar with one entry more than a good one has.
        rm -rf "$dir/bad"
        mkdir "$dir/bad"
        python3 - "$dir/bad/update.tar" "$1" "$first" <<'PY'
import io, sys, tarfile

path, kind, package = sys.argv[1:]


def entry(tar, name, data=b'pub struct X {}\n', mode=0o644, type=tarfile.REGTYPE, link=''):
    info = tarfile.TarInfo(name)
    info.mode, info.type, info.linkname = mode, type, link
    info.size = len(data) if type == tarfile.REGTYPE else 0
    tar.addfile(info, io.BytesIO(data) if type == tarfile.REGTYPE else None)


with tarfile.open(path, 'w') as tar:
    entry(tar, f'aws/{package}/service.blood')
    if kind == 'workflow':
        entry(tar, '.github/workflows/ci.yml', b'on: push\n')
    elif kind == 'script':
        entry(tar, 'scripts/fetch-models.sh', b'#!/bin/sh\n')
    elif kind == 'hand-written':
        entry(tar, 'aws/crt/crt.blood')
    elif kind == 'above':
        entry(tar, f'aws/{package}/../../../escaped')
    elif kind == 'absolute':
        entry(tar, '/tmp/escaped')
    elif kind == 'deeper':
        entry(tar, f'aws/{package}/more/types.blood')
    elif kind == 'symlink':
        entry(tar, f'aws/{package}/types.blood', type=tarfile.SYMTYPE, link='../../scripts/fetch-models.sh')
    elif kind == 'hardlink':
        entry(tar, f'aws/{package}/types.blood', type=tarfile.LNKTYPE, link='scripts/fetch-models.sh')
    elif kind == 'directory':
        entry(tar, f'aws/{package}/types.blood', type=tarfile.DIRTYPE)
    elif kind == 'executable':
        entry(tar, f'aws/{package}/types.blood', mode=0o755)
    elif kind == 'binary':
        entry(tar, f'aws/{package}/types.blood', b'\xff\xfeELF')
    elif kind == 'control':
        entry(tar, f'aws/{package}/types.blood', b'// \x1b[2J\n')
    elif kind == 'twice':
        entry(tar, f'aws/{package}/service.blood')
    elif kind == 'large':
        entry(tar, f'aws/{package}/types.blood', b'a' * (32 * 1024 * 1024 + 1))
PY
    }
    for kind in workflow script hand-written above absolute deeper; do
        hostile "$kind"
        refused "an archive with a path that is not an update's ($kind)" 'is not a file an update of the models writes'
    done
    for kind in symlink hardlink directory; do
        hostile "$kind"
        refused "an archive with a $kind" 'is no plain file'
    done
    hostile executable
    refused "an archive with an executable file" 'is executable'
    hostile binary
    refused "an archive with a file that is no text" 'is not UTF-8 text'
    hostile control
    refused "an archive with a file that has control characters" 'has control characters'
    hostile twice
    refused "an archive with a file twice" 'is there twice'
    hostile large
    refused "an archive with a file of more than 32 MiB" 'is larger than'
    hostile none
    echo "scripts/generate.sh" > "$dir/bad/deleted"
    refused "a list that deletes a script" 'is not a file of a checked-in client'
    hostile none
    echo "aws/$first/service.blood" > "$dir/bad/deleted"
    refused "a file both written and deleted" 'is both written and deleted'
    # A file of the checkout that is a link is not written through.
    hostile none
    cp "$out/old" "$out/new" "$out/date" "$out/counts.txt" "$out/state" "$out/how" "$dir/bad/"
    rm -rf "$dir/copy"
    cp -R "$tree" "$dir/copy"
    rm "$dir/copy/aws/$first/service.blood"
    ln -s ../../scripts/generate.sh "$dir/copy/aws/$first/service.blood"
    status=0
    sh "$dir/copy/scripts/watch-models.sh" --apply "$dir/bad" > "$dir/said" 2>&1 || status=$?
    if [ "$status" -ne 2 ] || ! cmp -s "$dir/copy/scripts/generate.sh" "$root/scripts/generate.sh"; then
        echo "self-test: an update was written through a link of the checkout" >&2
        failed=1
    fi
    # Commits, a date and a number that are none, and a commit that is not the checkout's pin.
    for bad in "old:1111" "old:3333333333333333333333333333333333333333" "new:$new_commit;id" "date:2026-02-03\$(id)" "counts.txt:services${tab}3${tab}4;id"; do
        rm -rf "$dir/bad"
        cp -R "$out" "$dir/bad"
        printf '%s\n' "${bad#*:}" > "$dir/bad/${bad%%:*}"
        rm -rf "$dir/copy"
        cp -R "$tree" "$dir/copy"
        status=0
        sh "$dir/copy/scripts/watch-models.sh" --apply "$dir/bad" > "$dir/said" 2>&1 || status=$?
        (cd "$dir/copy" && git status --porcelain > "$dir/status")
        if [ "$status" -ne 2 ] || [ -s "$dir/status" ]; then
            echo "self-test: this was taken for ${bad%%:*}: ${bad#*:}" >&2
            failed=1
        fi
    done

    # The pull request, against a gh that answers from files and writes down what it was asked.
    fake_gh "$dir"
    asked() {
        # asked HOW OPEN CLOSED ISSUES: what gh was asked, in $dir/asked; what was said, in $dir/said.
        printf '%s' "$2" > "$dir/prs"
        printf '%s' "$3" > "$dir/closed"
        printf '%s' "${4:-}" > "$dir/open"
        printf 'models\n' > "$dir/labels"
        : > "$dir/asked"
        status=0
        PATH="$dir/bin:$PATH" GH_LOG="$dir/asked" GH_PRS="$dir/prs" GH_CLOSED="$dir/closed" GH_OPEN="$dir/open" GH_LABELS="$dir/labels" \
            MODELS_WATCH_WAIT=0 HOME="$dir" sh "$tree/scripts/watch-models.sh" "$1" "$out" > "$dir/said" 2>&1 || status=$?
        # The title, the text and the summary of the directory are not what is said on GitHub.
        if grep -q '@everyone' "$dir/asked"; then
            echo "self-test: $1 used the title, the text or the summary its directory came with" >&2
            failed=1
        fi
    }
    branch() { git -C "$dir/origin.git" rev-parse -q --verify "refs/heads/$BRANCH" 2> /dev/null || true; }

    asked --print '' ''
    check "what --print says" "$dir/said" "would run: git push" "would run: gh pr create --head $BRANCH --base main" \
        'would run: gh workflow run ci.yml' 'would run: gh workflow run website.yml'
    if [ -n "$(branch)" ] || [ -n "$(git -C "$tree" status --porcelain)" ]; then
        echo "self-test: --print pushed or wrote something" >&2
        failed=1
    fi

    asked --pr '' '' '12
'
    if [ "$status" -ne 0 ]; then
        echo "self-test: --pr failed for a first pull request" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    fi
    one=$(branch)
    check "a first pull request" "$dir/asked" \
        "pr create --head $BRANCH --base main --title AWS models: 1111111 → 2222222 --body-file " \
        "workflow run ci.yml --ref $BRANCH" "workflow run website.yml --ref $BRANCH" "pr comment 7 --body CI was started on" \
        'issue close 12 --reason completed --comment The update is a pull request now: #7'
    if [ -z "$one" ]; then
        echo "self-test: --pr pushed no branch" >&2
        failed=1
    else
        git -C "$dir/origin.git" diff --no-renames --name-status main "$one" | tr '\t' ' ' > "$dir/pushed"
        if ! cmp -s "$dir/pushed" "$dir/applied"; then
            echo "self-test: the commit of the branch is not what --apply writes" >&2
            cat "$dir/pushed" >&2
            failed=1
        fi
        if [ "$(git -C "$dir/origin.git" log -1 --format='%an <%ae>|%cn|%s' "$one")" != "$BOT_NAME <$BOT_EMAIL>|$BOT_NAME|AWS models: 1111111 → 2222222" ] ||
            [ "$(git -C "$dir/origin.git" rev-parse "$one^")" != "$(git -C "$dir/origin.git" rev-parse main)" ] ||
            [ "$(git -C "$dir/origin.git" ls-tree "$one" scripts/fetch-models.sh | cut -d ' ' -f 1)" != 100755 ]; then
            echo "self-test: the commit of the branch is not one commit of the bot on main, or a file changed its mode" >&2
            failed=1
        fi
    fi
    (cd "$tree" && quiet git checkout main && git status --porcelain > "$dir/status")
    [ ! -s "$dir/status" ] || { echo "self-test: --pr left changes in the checkout" >&2; failed=1; }

    # The day after: the same update. Nothing is pushed, the text is rewritten, no CI.
    asked --pr '7
' ''
    check "a pull request that is open" "$dir/asked" "pr edit 7 --title"
    if [ "$(branch)" != "$one" ] || grep -q 'workflow run' "$dir/asked"; then
        echo "self-test: the same update was pushed, or CI started, a second time" >&2
        failed=1
    fi
    (cd "$tree" && quiet git checkout main)

    # The default branch went on: the branch is replaced by one commit on it, and CI started.
    (cd "$tree" && echo more > other && git add other && git -c user.name=somebody -c user.email=somebody@example.com commit -q -m more && quiet git push origin main)
    asked --pr '7
' ''
    two=$(branch)
    if [ "$two" = "$one" ] || [ "$(git -C "$dir/origin.git" rev-parse "$two^")" != "$(git -C "$dir/origin.git" rev-parse main)" ] ||
        ! grep -q 'workflow run ci.yml' "$dir/asked"; then
        echo "self-test: the branch did not follow the default branch" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    fi
    (cd "$tree" && quiet git checkout main)

    # An update that breaks is a pull request too, and its comment says the run is to be red.
    echo breaking > "$out/every"
    (cd "$tree" && quiet git push origin --delete "$BRANCH")
    asked --pr '' ''
    check "the comment of an update that breaks" "$dir/asked" 'pr create --head' 'It is expected to be red'
    echo adds > "$out/every"
    two=$(branch)
    (cd "$tree" && quiet git checkout main)

    # A pull request of that title that a person closed is not opened again.
    asked --pr '' "AWS models: 1111111 → 2222222
"
    check "a pull request a person closed" "$dir/said" 'is not opened again'
    if grep -q 'pr create' "$dir/asked"; then
        echo "self-test: a pull request a person closed was opened again" >&2
        failed=1
    fi

    # An archive that is refused pushes nothing and writes no pull request.
    cp "$out/update.tar" "$dir/update.good"
    hostile workflow
    cp "$dir/bad/update.tar" "$out/update.tar"
    asked --pr '7
' ''
    if [ "$status" -ne 2 ] || [ "$(branch)" != "$two" ] || grep -Eq 'pr edit|pr create|workflow run' "$dir/asked"; then
        echo "self-test: --pr took an archive with a workflow in it" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    fi
    cp "$dir/update.good" "$out/update.tar"
    (cd "$tree" && quiet git checkout -f main && git status --porcelain > "$dir/status")
    [ ! -s "$dir/status" ] || { echo "self-test: a refused archive left changes in the checkout" >&2; failed=1; }

    # No tree could be written: the issue says so, and the pull request stays.
    echo issue > "$out/how"
    echo failed > "$out/class"
    asked --pr '7
' '' ''
    check "an update that could not be made" "$dir/asked" "issue create --title AWS models moved: 1111111 → 2222222 --label models --body-file "
    check "what is said of the pull request then" "$dir/said" 'left #7 as it is'
    if [ "$(branch)" != "$two" ] || grep -Eq 'pr edit|pr close' "$dir/asked"; then
        echo "self-test: a pull request was touched when no update could be made" >&2
        failed=1
    fi
    echo pr > "$out/how"
    echo adds > "$out/class"

    # Somebody commits to the branch: it is left, whatever the state.
    (cd "$tree" && quiet git fetch origin "$BRANCH" && quiet git checkout -q FETCH_HEAD && echo fix > fix && git add fix &&
        git -c user.name=somebody -c user.email=somebody@example.com commit -q -m fix && quiet git push origin "HEAD:refs/heads/$BRANCH" && quiet git checkout main)
    three=$(branch)
    asked --pr '7
' ''
    check "a branch somebody committed to" "$dir/said" 'it holds a commit that is not this job'
    echo current > "$out/state"
    asked --pr '7
' '' '12
'
    check "a pin that caught up" "$dir/asked" 'pr close 7' 'issue close 12 --reason completed'
    if [ "$(branch)" != "$three" ]; then
        echo "self-test: a branch somebody committed to was pushed to or deleted" >&2
        failed=1
    fi
    # The job's own branch goes when the pin is current.
    (cd "$tree" && quiet git push --force origin "$two:refs/heads/$BRANCH")
    asked --pr '' ''
    if [ -n "$(branch)" ]; then
        echo "self-test: the branch was not deleted when the pin was current" >&2
        sed 's/^/    /' "$dir/said" >&2
        failed=1
    fi

    [ "$failed" -eq 0 ] || exit 1
    echo "ok: watch-models.sh counts, writes its texts, takes an update and refuses what is none, judges it, and keeps one branch and one pull request"
}

command -v python3 > /dev/null 2>&1 || cannot "needs python3"

out=''
mode=remote
dir=''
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
        --apply | --verdict | --accept)
            if [ "$#" -gt 2 ] || [ -n "$out" ]; then usage; fi
            mode=$1
            dir=${2:-}
            break
            ;;
        --pr | --print)
            if [ "$#" -ne 2 ] || [ -n "$out" ]; then usage; fi
            mode=$1
            dir=$2
            break
            ;;
        --self-test)
            if [ "$#" -ne 1 ] || [ -n "$out" ]; then usage; fi
            self_test
            exit 0
            ;;
        *) usage ;;
    esac
done

GIT_TERMINAL_PROMPT=0
export GIT_TERMINAL_PROMPT
work=$(mktemp -d "${TMPDIR:-/tmp}/watch-models.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT QUIT PIPE TERM

# ---- look: fills $out from the repository of the models, or from two directories.
look() {
    day=''
    if [ "$mode" = local ]; then
        old_commit=${MODELS_OLD_COMMIT:-OLD_COMMIT}
        new_commit=${MODELS_NEW_COMMIT:-NEW_COMMIT}
        if is_commit "$new_commit" && [ "$(git -C "$2" rev-parse -q --verify HEAD 2> /dev/null || true)" = "$new_commit" ]; then
            day=$(TZ=UTC git -C "$2" log -1 --date=format-local:%Y-%m-%d --format=%cd)
        fi
        analyse "$1" "$2"
        return 0
    fi
    old_commit=$(pin_of "$root")
    [ -n "$old_commit" ] || cannot "scripts/fetch-models.sh pins no commit"
    new_commit=$(git ls-remote "$REPO" HEAD | cut -f1) || cannot "GitHub did not say where $REPO is"
    is_commit "$new_commit" || cannot "GitHub gave '$new_commit' for the latest commit of $REPO"
    if [ "$new_commit" = "$old_commit" ]; then
        current "no change: the pin is the latest commit of $REPO, $(short "$old_commit")"
        return 0
    fi
    # Two checkouts, each fetched by scripts/fetch-models.sh, which is asked for the
    # commit: a branch is never followed.
    cache=${MODELS_WATCH_DIR:-$HOME/.cache/blood-aws/models-watch}
    sh "$root/scripts/fetch-models.sh" "$cache/pinned" > /dev/null || cannot "could not fetch the models at $old_commit"
    MODELS_COMMIT=$new_commit sh "$root/scripts/fetch-models.sh" "$cache/latest" > /dev/null ||
        cannot "could not fetch the models at $new_commit"
    day=$(TZ=UTC git -C "$cache/latest" log -1 --date=format-local:%Y-%m-%d --format=%cd) || day=''
    analyse "$cache/pinned/models" "$cache/latest/models"
}

case $mode in
    --pr) pr "$dir" run ;;
    --print) pr "$dir" print ;;
    --verdict) verdict "${dir:-origin/main}" check ;;
    --accept) verdict "${dir:-origin/main}" accept ;;
    --apply)
        if [ -z "$dir" ]; then
            out=$work/out
            mkdir "$out"
            mode=remote
            look
            cat "$out/summary"
            [ "$(cat "$out/state")" = moved ] || exit 0
            dir=$out
        fi
        [ -n "$(pin_of "$root")" ] || cannot "scripts/fetch-models.sh pins no commit"
        apply "$dir"
        ;;
    remote | local)
        if [ -z "$out" ]; then
            out=$work/out
            mkdir "$out"
        else
            mkdir -p "$out"
            out=$(CDPATH='' cd -- "$out" && pwd -P)
            rm -f "$out/state" "$out/class" "$out/how" "$out/every" "$out/old" "$out/new" "$out/date" "$out/title" "$out/body.md" \
                "$out/summary" "$out/counts.txt" "$out/checks" "$out/generate.log" "$out/update.out" "$out/update.err" \
                "$out/every.out" "$out/every.err" "$out/update.tar" "$out/deleted" "$out/stat" "$out/refused" "$out/numbers" \
                "$out/card" "$out/notes" "$out/conformance" "$out/conformance.out" "$out/surface" "$out/surface.out"
        fi
        if [ "$mode" = local ]; then look "$2" "$3"; else look; fi
        if [ "$(cat "$out/state")" = moved ]; then
            echo "title: $(cat "$out/title")"
            echo
            cat "$out/body.md"
        else
            cat "$out/summary"
        fi
        ;;
esac
