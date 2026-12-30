// Keeps docs/data/crt-history.json: which AWS Common Runtime each release of blood-aws was
// built on, and which Blood it was written for. The table of README.md and the one of the
// website's Compatibility page are both made from that file.
//
//     node docs/scripts/crt-history.mjs           # say what is wrong, or that nothing is
//     node docs/scripts/crt-history.mjs --write   # bring the file and README.md up to date
//
// The CRT has no version of its own: it is the libraries of the table in scripts/build-crt.sh,
// each at a tag and a commit, the patches under aws/crt/patches, and the script that builds
// them. The file's first entry has to be that of the checkout, and the newest release it
// lists has to be `aws.VERSION`. So a pin, a patch or the build script that moves, and a
// version that is set, each fail the build of the site (docs/scripts/pages.mjs) until
// `--write` has been run and what it wrote is checked in.
//
// A release is a tag, and a checkout in CI has no tags, so nothing here asks Git: what a
// release had is written down when its version is set, and stays.
//
// `--write` cannot tell a version that is released from one that is only set. When the CRT
// of the checkout is not the one its version is listed with, it takes the version for
// released, and lists the new CRT as that of the next release. Where the version was set and
// not yet tagged, move its line into the first entry by hand.
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { DOCS, ROOT, directories, exists, files, read } from './lib/repo.mjs'

const FILE = join(DOCS, 'data/crt-history.json')
const README = join(ROOT, 'README.md')
const START = '<!-- crt-releases:start (written by docs/scripts/crt-history.mjs --write, from docs/data/crt-history.json) -->'
const END = '<!-- crt-releases:end -->'
const RUN = 'run `node docs/scripts/crt-history.mjs --write` and check in what it writes'

const sha256 = (rel) => createHash('sha256').update(readFileSync(join(ROOT, rel))).digest('hex')

function capture(text, pattern, what) {
  const m = pattern.exec(text)
  if (!m) throw new Error(`crt-history.mjs: cannot find ${what}`)
  return m[1]
}

/** The CRT of the checkout, as an entry of the file has it. */
function current() {
  const libraries = []
  for (const line of read('scripts/build-crt.sh').split('\n')) {
    const m = /^([a-z0-9-]+)\|(https:\/\/github\.com\/[\w.-]+\/[\w.-]+)\|(v[\w.]+)\|([0-9a-f]{40})$/.exec(line)
    if (m) libraries.push({ name: m[1], repository: m[2], tag: m[3], commit: m[4] })
  }
  if (libraries.length === 0) throw new Error('crt-history.mjs: cannot find the pinned CRT libraries in scripts/build-crt.sh')
  const patches = []
  if (exists('aws/crt/patches')) {
    for (const name of directories('aws/crt/patches')) {
      for (const path of files(`aws/crt/patches/${name}`, (file) => file.endsWith('.patch'))) patches.push({ path, sha256: sha256(path) })
    }
  }
  return {
    libraries,
    patches,
    build_script: sha256('scripts/build-crt.sh'),
    version: capture(read('aws/aws.blood'), /pub const VERSION: str = "([^"]+)"/, 'aws.VERSION'),
    blood: capture(read('workspace.blood'), /toolchain: "([^"]+)"/, 'the toolchain of workspace.blood'),
  }
}

const identity = (crt) => JSON.stringify([crt.libraries, crt.patches, crt.build_script])
const tags = (crt) => crt.libraries.map((l) => `${l.name} ${l.tag}`).join(', ')

export function crtHistory() {
  return JSON.parse(readFileSync(FILE, 'utf8'))
}

/**
 * The rows of the table, newest first: the releases that share a Blood and a CRT, with that
 * CRT. `same_crt` says that the CRT is that of the row above, and `same` that at least the
 * libraries and their tags are, so that a table need not repeat them; `pending` that no release
 * has this CRT yet.
 */
export function crtReleases(history = crtHistory()) {
  const rows = []
  for (const crt of history.crts) {
    const libraries = crt.libraries.map((l) => ({
      ...l,
      url: `${l.repository}/releases/tag/${l.tag}`,
      patches: crt.patches.filter((p) => p.path.startsWith(`aws/crt/patches/${l.name}/`)).map((p) => p.path),
    }))
    const groups = []
    for (const release of crt.releases) {
      const last = groups[groups.length - 1]
      if (last && last.blood === release.blood) last.releases.push(release.version)
      else groups.push({ blood: release.blood, releases: [release.version] })
    }
    if (groups.length === 0) groups.push({ blood: '', releases: [] })
    for (const [at, group] of groups.entries()) {
      const above = rows[rows.length - 1]
      rows.push({
        ...group,
        same_crt: at > 0,
        pending: group.releases.length === 0,
        libraries,
        patches: crt.patches.length,
        tags: tags(crt),
        same: above !== undefined && above.tags === tags(crt),
        note: crt.note || '',
        // For a page that cannot write a backquote where it quotes this.
        note_text: (crt.note || '').replaceAll('`', ''),
      })
    }
  }
  return rows
}

/**
 * Since when nothing moved, for the newest CRT that a release has: `built` is the oldest release
 * with that very CRT, `tags` the oldest of the unbroken run of releases with its libraries at
 * its tags, and `newest` the newest release with it.
 */
export function crtSince(history = crtHistory()) {
  const released = history.crts.filter((crt) => crt.releases.length > 0)
  const newest = released[0]
  let oldest = newest
  for (const crt of released) {
    if (tags(crt) !== tags(newest)) break
    oldest = crt
  }
  const last = (crt) => crt.releases[crt.releases.length - 1].version
  const patches = newest.patches.length
  const since = {
    newest: newest.releases[0].version,
    built: last(newest),
    tags: last(oldest),
    libraries: newest.libraries.length,
    patches: patches === 1 ? 'one patch' : `${count(patches)} patches`,
    the_patches: patches === 1 ? 'the patch' : patches === 0 ? 'no patch' : `the ${count(patches)} patches`,
  }
  return { ...since, sentence: sinceSentence(since) }
}

/**
 * The sentence under the table, in README.md and on the site. A release that is the first with
 * its tags, or with its CRT, is said to be that, and not "every release since" itself.
 */
function sinceSentence(since) {
  const crt = `with the commits, ${since.the_patches} and the script that builds it`
  const tags = `The ${count(since.libraries)} tags of ${since.newest}`
  if (since.tags === since.newest) {
    return `${since.newest} is the first release with its ${count(since.libraries)} tags, and the first with its CRT: ${crt.slice(5)}.`
  }
  if (since.built === since.newest) {
    return `${tags} are those of every release since ${since.tags}, and ${since.newest} is the first with its CRT: ${crt.slice(5)}.`
  }
  return `${tags} are those of every release since ${since.tags}, and its CRT, ${crt}, is that of every release since ${since.built}.`
}

function count(n) {
  return ['no', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten'][n] ?? String(n)
}

/** The table as README.md has it, between its two marks. */
function readmeTable(history) {
  const lines = ['| blood-aws | Blood | AWS Common Runtime |', '|---|---|---|']
  for (const row of crtReleases(history)) {
    const what = row.same_crt
      ? 'The same CRT.'
      : row.same
        ? `The same ${count(row.libraries.length)} tags.`
        : row.libraries
          .map((l) => `[${l.name} ${l.tag}](${l.url})` + l.patches.map((p) => ` + [one patch](${p})`).join(''))
          .join(', ') + '.'
    lines.push(
      `| ${row.pending ? 'The next release (`main`)' : row.releases.join(', ')} | ${row.blood} | ${[what, row.same_crt ? '' : row.note].filter(Boolean).join(' ')} |`,
    )
  }
  const since = crtSince(history)
  lines.push(
    '',
    since.sentence,
  )
  return lines.join('\n')
}

function readmeWith(text, table) {
  const from = text.indexOf(START)
  const to = text.indexOf(END)
  if (from < 0 || to < from) return null
  return `${text.slice(0, from)}${START}\n${table}\n${text.slice(to)}`
}

/** What is wrong with the file or with the table of README.md, each in a sentence. */
export function crtHistoryProblems() {
  const history = crtHistory()
  const now = current()
  const problems = []
  const newest = history.crts[0]
  if (!newest || identity(newest) !== identity(now)) {
    problems.push(
      `docs/data/crt-history.json does not start with the CRT this checkout builds (the table of scripts/build-crt.sh, the patches under aws/crt/patches, or the script itself changed): ${RUN}`,
    )
  }
  const releases = history.crts.flatMap((crt) => crt.releases)
  if (releases.length === 0 || releases[0].version !== now.version) {
    problems.push(`docs/data/crt-history.json lists ${releases[0]?.version ?? 'no release'} as the newest release, and aws.VERSION is ${now.version}: ${RUN}`)
  }
  if (new Set(releases.map((r) => r.version)).size !== releases.length) problems.push('docs/data/crt-history.json lists a release twice')
  for (const [at, crt] of history.crts.entries()) {
    if (at > 0 && crt.releases.length === 0) problems.push('docs/data/crt-history.json has an entry without a release that is not its first')
  }
  const readme = readFileSync(README, 'utf8')
  const wanted = readmeWith(readme, readmeTable(history))
  if (wanted === null) problems.push(`README.md has lost the two marks its table of releases stands between ("${START}" and "${END}")`)
  else if (wanted !== readme) problems.push(`the table of releases in README.md is not what docs/data/crt-history.json gives: ${RUN}`)
  return problems
}

function write() {
  const history = crtHistory()
  const now = current()
  const said = []
  const listed = history.crts.flatMap((crt) => crt.releases).some((r) => r.version === now.version)
  if (!history.crts[0] || identity(history.crts[0]) !== identity(now)) {
    history.crts.unshift({ note: '', libraries: now.libraries, patches: now.patches, build_script: now.build_script, releases: [] })
    said.push(
      listed
        ? `the CRT of this checkout is new, and ${now.version} is listed with another: it is listed as that of the next release. If ${now.version} is not released yet, move its line into the first entry by hand`
        : 'the CRT of this checkout is new: it has an entry of its own',
    )
  }
  if (!listed) {
    history.crts[0].releases.unshift({ version: now.version, blood: now.blood })
    said.push(`${now.version} is listed, written for Blood ${now.blood}`)
  }
  // One library, one patch and one release to a line, as the file is checked in.
  const one = (items, indent) => (items.length === 0 ? '[]' : `[\n${items.map((item) => `${indent}  ${JSON.stringify(item).replace(/([{,])"/g, '$1 "').replace(/":/g, '": ').replace(/}$/, ' }')}`).join(',\n')}\n${indent}]`)
  const text =
    `{\n  "//": ${JSON.stringify(history['//'])},\n  "crts": [\n` +
    history.crts
      .map(
        (crt) =>
          `    {\n      "note": ${JSON.stringify(crt.note || '')},\n      "libraries": ${one(crt.libraries, '      ')},\n      "patches": ${one(crt.patches, '      ')},\n` +
          `      "build_script": ${JSON.stringify(crt.build_script)},\n      "releases": ${one(crt.releases, '      ')}\n    }`,
      )
      .join(',\n') +
    '\n  ]\n}\n'
  if (text !== readFileSync(FILE, 'utf8')) {
    writeFileSync(FILE, text)
    said.push('wrote docs/data/crt-history.json')
  }
  const readme = readFileSync(README, 'utf8')
  const wanted = readmeWith(readme, readmeTable(history))
  if (wanted === null) throw new Error(`README.md has lost the two marks its table of releases stands between ("${START}" and "${END}")`)
  if (wanted !== readme) {
    writeFileSync(README, wanted)
    said.push('wrote the table of releases in README.md')
  }
  for (const line of said) console.log(`crt-history.mjs: ${line}`)
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const args = process.argv.slice(2)
    if (args.length > 1 || (args.length === 1 && args[0] !== '--write')) {
      console.error('usage: node docs/scripts/crt-history.mjs [--write]')
      process.exit(2)
    }
    if (args[0] === '--write') write()
    const problems = crtHistoryProblems()
    for (const problem of problems) console.error(`crt-history.mjs: ${problem}`)
    if (problems.length > 0) process.exit(1)
    console.log('crt-history.mjs: docs/data/crt-history.json and the table of README.md are what this checkout gives')
  } catch (error) {
    console.error(error.message.startsWith('crt-history.mjs') ? error.message : `crt-history.mjs: ${error.message}`)
    process.exit(1)
  }
}
