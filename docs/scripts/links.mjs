#!/usr/bin/env node
// Checks the links of the built website: docs/.vitepress/dist, which `npm run build` writes.
//
//     node docs/scripts/links.mjs [DIST]                    the links inside the site
//     node docs/scripts/links.mjs --external --out DIR [DIST]   the links that leave it
//     node docs/scripts/links.mjs --self-test
//
// Inside the site. VitePress fails a build on a link to a page that does not exist, and
// does not look at the part after `#`. This does: every `<a href>` of every built page has
// to lead to a file of the site, and where it names an anchor, the page it leads to has to
// have an element with that id. `npm run build` runs it after VitePress, so a build that
// ends has no dead link and no dead anchor. Status 1 and the list when it finds one.
//
// Leaving the site (--external). Every address that starts with http:// or https:// is
// asked for, once, whatever the number of pages that link to it. The answers are of three
// kinds, and the difference is the point:
//
//   alive            any answer from 200 to 399, after following redirections
//   dead             404 or 410, or a host name that does not exist, twice in a row. A
//                    name counts as not existing only on a machine that resolves the
//                    names of others: where no name resolves, nothing is known
//   could not check  everything else: 401, 403 and 429, which is what a site answers a
//                    program it does not want (or one that asks too often), an error of
//                    the server, no answer in time. Asked three times first.
//
// Only the dead ones are a finding. Links into this project's own repository on GitHub
// (`.../blob/main/PATH`, `.../tree/main/PATH`: several hundred, one for each source the
// pages name) are not asked of GitHub, which would answer 429 long before the last one:
// the path is looked for in the checkout, which is what the default branch holds when the
// site is built from it. No more than two requests are open to one host at a time.
//
// DIR (--out) then holds what scripts/watch-links.sh makes one issue of:
//
//   state      `current` (no link is dead) or `moved`
//   title      for `moved`: Website: dead links
//   body.md    for `moved`: each dead link with the pages that have it, and under their
//              own heading those that could not be checked
//   summary    one line, for a log
//   report.md  always: the same lists, for the summary of a run
//
// Status with --external: 0 it could say what it found, whatever that is; 2 it could not
// look (no built site). Nothing is fetched but the addresses the site links to, and
// nothing of an answer is kept but its status.
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { lookup } from 'node:dns/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { dirname, join, posix, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = resolve(HERE, '../..')
const TITLE = 'Website: dead links'

function normalizeBase(value) {
  const trimmed = value.trim().replace(/^\/+|\/+$/g, '')
  return trimmed === '' ? '/' : `/${trimmed}/`
}

function entities(text) {
  return text
    .replace(/&#x([0-9a-f]+);/gi, (_, hex) => String.fromCodePoint(parseInt(hex, 16)))
    .replace(/&#([0-9]+);/g, (_, digits) => String.fromCodePoint(parseInt(digits, 10)))
    .replace(/&amp;/g, '&')
    .replace(/&quot;/g, '"')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
}

function decoded(text) {
  try {
    return decodeURIComponent(text)
  } catch {
    return text
  }
}

/** Every .html file under `dir`, as paths relative to it with forward slashes. */
function pagesOf(dir) {
  const found = []
  const walk = (at) => {
    for (const entry of readdirSync(at, { withFileTypes: true })) {
      const path = join(at, entry.name)
      if (entry.isDirectory()) walk(path)
      else if (entry.isFile() && entry.name.endsWith('.html')) found.push(relative(dir, path).split('\\').join('/'))
    }
  }
  walk(dir)
  return found.sort()
}

/** The ids and the links of one built page. */
function read(html) {
  const ids = new Set()
  for (const match of html.matchAll(/\s(?:id|name)="([^"]*)"/g)) ids.add(entities(match[1]))
  const links = []
  for (const match of html.matchAll(/<a\s[^>]*?href="([^"]*)"/g)) links.push(entities(match[1]))
  return { ids, links }
}

/** The site as files: what every page has, and how an address inside it is resolved. */
function site(dist, base) {
  const pages = new Map()
  for (const page of pagesOf(dist)) pages.set(page, read(readFileSync(join(dist, page), 'utf8')))
  const file = (path) => {
    const full = join(dist, path)
    return existsSync(full) && statSync(full).isFile()
  }
  /** The file an address inside the site leads to, from the page that links it; or null. */
  const target = (from, path) => {
    let at
    if (path === '') at = from
    else if (path.startsWith('/')) {
      if (!path.startsWith(base) && path + '/' !== base) return null
      at = path.slice(base.length)
    } else at = posix.join(posix.dirname(from), path)
    at = posix.normalize(at).replace(/\/+$/, '')
    if (at.startsWith('..')) return null
    if (at === '.' || at === '') return file('index.html') ? 'index.html' : null
    for (const candidate of [at, `${at}.html`, posix.join(at, 'index.html')]) {
      if (file(candidate)) return candidate
    }
    return null
  }
  return { pages, target }
}

/** Splits the links of the site into problems inside it and addresses that leave it. */
function sorted(dist, base) {
  const { pages, target } = site(dist, base)
  const problems = []
  const external = new Map()
  for (const [page, { links }] of pages) {
    for (const href of links) {
      if (/^https?:\/\//i.test(href)) {
        const address = href.replace(/#.*$/, '')
        if (!external.has(address)) external.set(address, new Set())
        external.get(address).add(page)
        continue
      }
      if (/^[a-z][a-z0-9+.-]*:/i.test(href) || href.startsWith('//')) continue
      const hash = href.indexOf('#')
      const path = decoded((hash < 0 ? href : href.slice(0, hash)).replace(/\?.*$/, ''))
      const anchor = hash < 0 ? '' : decoded(href.slice(hash + 1))
      const to = target(page, path)
      if (to === null) {
        problems.push(`${page}: the link \`${href}\` leads to no page and no file of the site`)
        continue
      }
      if (anchor === '' || !to.endsWith('.html')) continue
      if (!pages.get(to).ids.has(anchor)) problems.push(`${page}: the link \`${href}\` names the anchor \`#${anchor}\`, and ${to} has no element with that id`)
    }
  }
  return { pages: pages.size, problems, external }
}

// ---- The links that leave the site.

const TRIES = 3
const PER_HOST = 2

/** One request: `alive`, `dead` or `unknown`, and why. */
async function once(address, timeout) {
  try {
    const response = await fetch(address, {
      method: 'GET',
      redirect: 'follow',
      signal: AbortSignal.timeout(timeout),
      headers: { 'user-agent': 'Mozilla/5.0 (compatible; link-check)', accept: 'text/html,application/xhtml+xml,*/*;q=0.8' },
    })
    // The status is all that is wanted of the answer.
    await response.body?.cancel().catch(() => {})
    if (response.status >= 200 && response.status < 400) return { kind: 'alive', why: String(response.status) }
    if (response.status === 404 || response.status === 410) return { kind: 'dead', why: `HTTP ${response.status}` }
    return { kind: 'unknown', why: `HTTP ${response.status}` }
  } catch (error) {
    const code = error?.cause?.code ?? error?.code ?? error?.name ?? 'error'
    if (code === 'ENOTFOUND') return { kind: 'dead', why: 'no such host' }
    return { kind: 'unknown', why: String(code).replace(/[^A-Za-z0-9_ -]/g, '').slice(0, 40) }
  }
}

/** Asks until the answer is `alive`, or the same kind twice, or TRIES times. */
async function asked(address, { timeout, wait }) {
  let last = null
  for (let attempt = 1; attempt <= TRIES; attempt++) {
    const answer = await once(address, timeout)
    if (answer.kind === 'alive') return answer
    if (answer.kind === 'dead' && last?.kind === 'dead') return answer
    last = answer
    if (attempt < TRIES) await new Promise((done) => setTimeout(done, wait * attempt))
  }
  // Dead once and something else once is not dead.
  return last.kind === 'dead' ? { kind: 'unknown', why: `${last.why}, and another answer before it` } : last
}

/** Whether this machine resolves host names at all: without that, "no such host" says nothing. */
async function resolves() {
  for (const name of ['example.com', 'iana.org']) {
    try {
      await lookup(name)
      return true
    } catch {
      // The next one.
    }
  }
  return false
}

/** A link into this project's repository: the path it names, or null. */
function ownPath(address, repository) {
  if (!repository) return null
  const prefix = address.startsWith(`${repository}/blob/main/`) ? `${repository}/blob/main/` : address.startsWith(`${repository}/tree/main/`) ? `${repository}/tree/main/` : null
  if (prefix === null) return null
  return decoded(address.slice(prefix.length).replace(/[?#].*$/, ''))
}

async function checked(external, { repository, root, timeout = 20000, wait = 2000, names = null }) {
  const results = new Map()
  const hosts = new Map()
  for (const address of [...external.keys()].sort()) {
    const path = ownPath(address, repository)
    if (path !== null) {
      const inside = resolve(root, path)
      const ok = (inside === root || inside.startsWith(root + '/')) && existsSync(inside)
      results.set(address, ok ? { kind: 'alive', why: 'in the checkout' } : { kind: 'dead', why: 'no such path in the repository' })
      continue
    }
    let host
    try {
      host = new URL(address).host
    } catch {
      results.set(address, { kind: 'dead', why: 'no address' })
      continue
    }
    if (!hosts.has(host)) hosts.set(host, [])
    hosts.get(host).push(address)
  }
  // Each host has its own queue, PER_HOST wide; the hosts are asked side by side.
  await Promise.all(
    [...hosts.values()].map(async (queue) => {
      const worker = async () => {
        for (let address = queue.shift(); address !== undefined; address = queue.shift()) results.set(address, await asked(address, { timeout, wait }))
      }
      await Promise.all(Array.from({ length: PER_HOST }, worker))
    }),
  )
  const noHost = [...results].filter(([, answer]) => answer.why === 'no such host')
  if (noHost.length > 0 && !(names ?? (await resolves()))) {
    for (const [address] of noHost) results.set(address, { kind: 'unknown', why: 'this machine resolves no host name' })
  }
  return results
}

/** An address as markdown shows it without reading anything into it. */
function shown(address) {
  return /^https?:\/\/[A-Za-z0-9._~:/?#@!$&'*+,;=%-]+$/.test(address) && !address.includes('`') ? `<${address}>` : `\`${address.replace(/`/g, "'").slice(0, 300)}\``
}

function listed(kind, external, results) {
  const lines = []
  for (const [address, answer] of [...results].sort(([a], [b]) => (a < b ? -1 : 1))) {
    if (answer.kind !== kind) continue
    const pages = [...external.get(address)].sort()
    const some = pages.slice(0, 5).map((page) => `\`${page.replace(/\.html$/, '')}\``)
    lines.push(`- ${shown(address)}: ${answer.why}. Linked from ${some.join(', ')}${pages.length > 5 ? ` and ${pages.length - 5} more pages` : ''}`)
  }
  return lines
}

function written(out, external, results) {
  const dead = listed('dead', external, results)
  const unknown = listed('unknown', external, results)
  const alive = [...results.values()].filter((answer) => answer.kind === 'alive').length
  const today = new Date().toISOString().slice(0, 10)
  const run = process.env.LINKS_RUN_URL ? ` in [this run](${process.env.LINKS_RUN_URL})` : ''
  const unknownPart =
    unknown.length === 0
      ? []
      : [
          '### Could not be checked',
          '',
          'These answered neither "here it is" nor "it is gone": a site that refuses programs (401, 403), one that was asked too often (429), an error of the server, no answer in time. None of them is counted as dead. One that stays here week after week is worth opening in a browser.',
          '',
          ...unknown,
          '',
        ]
  const report = [`${alive} links that leave the website are alive, ${dead.length} are dead, ${unknown.length} could not be checked.`, '', ...(dead.length > 0 ? ['### Dead', '', ...dead, ''] : []), ...unknownPart]
  mkdirSync(out, { recursive: true })
  for (const name of ['state', 'title', 'body.md', 'summary', 'report.md']) rmSync(join(out, name), { force: true })
  writeFileSync(join(out, 'report.md'), report.join('\n') + '\n')
  if (dead.length === 0) {
    writeFileSync(join(out, 'state'), 'current\n')
    writeFileSync(join(out, 'summary'), `no link that leaves the website is dead: ${alive} are alive, ${unknown.length} could not be checked\n`)
    return
  }
  const body = [
    `The website links to ${dead.length} ${dead.length === 1 ? 'address that is' : 'addresses that are'} gone: the site answered 404 or 410 twice, the host does not exist, or the path is not in the repository. Each is followed by the pages that link to it.`,
    '',
    '### Dead',
    '',
    ...dead,
    '',
    ...unknownPart,
    'A link is mended in the page that has it, under `docs/` or in the source a page is made from (`docs/scripts/pages.mjs`); the links inside the site are checked by every build, and are not here.',
    '',
    '---',
    '',
    `Written by \`docs/scripts/links.mjs --external\`${run} on ${today}. It looks once a week, rewrites this issue while a link is dead, and closes it when none is. To see the same on a clone: \`scripts/watch-links.sh\`, after \`npm run build\` in \`docs/\`.`,
  ]
  let text = body.join('\n') + '\n'
  // An issue takes 65536 characters.
  if (text.length > 60000) text = text.slice(0, 60000) + '\n\n... and more: the summary of the run has the whole list.\n'
  writeFileSync(join(out, 'state'), 'moved\n')
  writeFileSync(join(out, 'title'), TITLE + '\n')
  writeFileSync(join(out, 'body.md'), text)
  writeFileSync(join(out, 'summary'), `${dead.length} links that leave the website are dead, ${unknown.length} could not be checked\n`)
}

// ---- The self-test: a site of four pages, and a server that answers as sites do.

async function selfTest() {
  const dir = mkdtempSync(join(tmpdir(), 'links-'))
  const failures = []
  const expect = (what, ok) => {
    if (!ok) failures.push(what)
  }
  const server = createServer((request, response) => {
    const status = { '/ok': 200, '/gone': 404, '/removed': 410, '/refused': 403, '/slow-down': 429, '/broken': 500 }[request.url] ?? 404
    if (request.url === '/moved') {
      response.writeHead(301, { location: '/ok' })
      response.end()
      return
    }
    response.writeHead(status)
    response.end('x')
  })
  await new Promise((done) => server.listen(0, '127.0.0.1', done))
  const there = `http://127.0.0.1:${server.address().port}`
  try {
    const dist = join(dir, 'dist')
    mkdirSync(join(dist, 'guide'), { recursive: true })
    mkdirSync(join(dir, 'root', 'scripts'), { recursive: true })
    writeFileSync(join(dir, 'root', 'scripts', 'here.sh'), '')
    writeFileSync(join(dist, 'logo.svg'), '<svg/>')
    const repo = 'https://github.com/o/r'
    writeFileSync(
      join(dist, 'index.html'),
      `<h1 id="top">x</h1><a href="/base/guide/start">a</a><a href="/base/guide/start.html#install">b</a><a href="/base/guide/start#no-such">c</a>
       <a href="/base/nowhere">d</a><a href="#top">e</a><a href="#missing">f</a><a href="/base/logo.svg">g</a><a href="/elsewhere/x">h</a>
       <a href="mailto:x@example.com">i</a><a href="/base/guide/">j</a><a href="/base/">k</a>
       <a href="${there}/ok">1</a><a href="${there}/gone#part">2</a><a href="${there}/removed">3</a><a href="${there}/refused">4</a>
       <a href="${there}/slow-down">5</a><a href="${there}/broken">6</a><a href="${there}/moved">7</a>
       <a href="${repo}/blob/main/scripts/here.sh">8</a><a href="${repo}/blob/main/scripts/gone.sh#L3">9</a><a href="${repo}/blob/main/../../etc/passwd">10</a>`,
    )
    writeFileSync(join(dist, 'guide', 'start.html'), `<h2 id="install">x</h2><a href="../">up</a><a href="./other#a%20b">o</a><a href="other.html#nope">p</a><a href="${there}/gone">2</a>`)
    writeFileSync(join(dist, 'guide', 'other.html'), '<h2 id="a b">x</h2>')
    writeFileSync(join(dist, 'guide', 'index.html'), '<a href="&#x2F;base&#x2F;">amp</a><a href="start?x=1&amp;y=2#install">q</a>')
    const found = sorted(dist, '/base/')
    const wanted = [
      'index.html: the link `/base/guide/start#no-such` names the anchor `#no-such`',
      'index.html: the link `/base/nowhere` leads to no page',
      'index.html: the link `#missing` names the anchor `#missing`',
      'index.html: the link `/elsewhere/x` leads to no page',
      'guide/start.html: the link `other.html#nope` names the anchor `#nope`',
    ]
    for (const line of wanted) expect(`a problem inside the site is not found: ${line}`, found.problems.some((problem) => problem.startsWith(line)))
    expect(`the problems inside the site are not those ${wanted.length}: ${JSON.stringify(found.problems, null, 1)}`, found.problems.length === wanted.length)
    expect('the pages are not counted', found.pages === 4)
    expect('an address that leaves the site is not kept once, without its anchor', found.external.has(`${there}/gone`) && found.external.get(`${there}/gone`).size === 2)

    // A name that cannot exist (RFC 2606) is dead where names resolve, and unknown where none does.
    found.external.set('http://no-such-host.invalid/x', new Set(['index.html']))
    const blind = await checked(new Map([['http://no-such-host.invalid/x', new Set(['index.html'])]]), { repository: repo, root: dir, timeout: 5000, wait: 10, names: false })
    expect('a host that does not resolve is dead on a machine that resolves none', blind.get('http://no-such-host.invalid/x').kind === 'unknown')
    const results = await checked(found.external, { repository: repo, root: join(dir, 'root'), timeout: 5000, wait: 10, names: true })
    const kind = (path) => results.get(path.startsWith('http') ? path : there + path)?.kind
    for (const [path, want] of [
      ['/ok', 'alive'],
      ['/moved', 'alive'],
      ['/gone', 'dead'],
      ['/removed', 'dead'],
      ['/refused', 'unknown'],
      ['/slow-down', 'unknown'],
      ['/broken', 'unknown'],
      [`${repo}/blob/main/scripts/here.sh`, 'alive'],
      [`${repo}/blob/main/scripts/gone.sh`, 'dead'],
      [`${repo}/blob/main/../../etc/passwd`, 'dead'],
      ['http://no-such-host.invalid/x', 'dead'],
    ]) {
      expect(`${path} is ${kind(path)}, and should be ${want}`, kind(path) === want)
    }
    const out = join(dir, 'out')
    written(out, found.external, results)
    const body = readFileSync(join(out, 'body.md'), 'utf8')
    expect('the state of a site with dead links is not `moved`', readFileSync(join(out, 'state'), 'utf8') === 'moved\n')
    expect('the title is not the one', readFileSync(join(out, 'title'), 'utf8') === TITLE + '\n')
    expect('a dead link is not listed with its pages', body.includes(`- <${there}/gone>: HTTP 404. Linked from \`guide/start\`, \`index\``))
    expect('a link into the repository that is gone is not listed', body.includes(`- <${repo}/blob/main/scripts/gone.sh>: no such path in the repository`))
    const dead = body.slice(body.indexOf('### Dead'), body.indexOf('### Could not be checked'))
    expect('a refused or a throttled link is listed as dead', !dead.includes('/refused') && !dead.includes('/slow-down') && !dead.includes('/broken'))
    const unknown = body.slice(body.indexOf('### Could not be checked'))
    expect('what could not be checked is not listed apart', unknown.includes(`${there}/refused>: HTTP 403`) && unknown.includes(`${there}/slow-down>: HTTP 429`) && unknown.includes(`${there}/broken>: HTTP 500`))
    expect('the summary does not count', readFileSync(join(out, 'summary'), 'utf8') === '5 links that leave the website are dead, 3 could not be checked\n')
    // Nothing dead: the state is `current`, whatever could not be checked.
    for (const address of [...results.keys()]) if (results.get(address).kind === 'dead') results.set(address, { kind: 'alive', why: '200' })
    written(out, found.external, results)
    expect('the state of a site with no dead link is not `current`', readFileSync(join(out, 'state'), 'utf8') === 'current\n' && !existsSync(join(out, 'body.md')))
    expect('the report of a clean site does not list what could not be checked', readFileSync(join(out, 'report.md'), 'utf8').includes('/refused>: HTTP 403'))
  } finally {
    await new Promise((done) => server.close(done))
    rmSync(dir, { recursive: true, force: true })
  }
  if (failures.length > 0) {
    for (const failure of failures) console.error(`links.mjs: self-test: ${failure}`)
    process.exit(1)
  }
  console.log('ok: links.mjs finds dead links and anchors inside a site, and tells a dead link that leaves it from one it could not check')
}

async function main(args) {
  if (args[0] === '--self-test' && args.length === 1) return selfTest()
  let external = false
  let out = null
  let dist = join(ROOT, 'docs/.vitepress/dist')
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--external') external = true
    else if (args[i] === '--out' && i + 1 < args.length) out = args[++i]
    else if (!args[i].startsWith('-')) dist = resolve(args[i])
    else {
      console.error('usage: node docs/scripts/links.mjs [DIST]\n       node docs/scripts/links.mjs --external --out DIR [DIST]\n       node docs/scripts/links.mjs --self-test')
      process.exit(2)
    }
  }
  if (!existsSync(join(dist, 'index.html'))) {
    console.error(`links.mjs: ${dist} holds no built site: run \`npm run build\` in docs/ first`)
    process.exit(2)
  }
  const base = normalizeBase(process.env.DOCS_BASE ?? '/blood-aws/')
  const found = sorted(dist, base)
  if (!external) {
    if (found.problems.length > 0) {
      for (const problem of found.problems) console.error(`links.mjs: ${problem}`)
      console.error(`links.mjs: ${found.problems.length} dead links or anchors inside the site`)
      process.exit(1)
    }
    console.log(`links.mjs: the links and the anchors inside the site lead somewhere, on ${found.pages} pages`)
    return
  }
  if (out === null) {
    console.error('links.mjs: --external needs --out DIR')
    process.exit(2)
  }
  const repository = (process.env.DOCS_REPOSITORY_URL || 'https://github.com/guizmaii-opensource/blood-aws').replace(/\/+$/, '')
  const results = await checked(found.external, { repository, root: ROOT })
  written(resolve(out), found.external, results)
  process.stdout.write(readFileSync(join(resolve(out), 'report.md'), 'utf8'))
}

main(process.argv.slice(2)).catch((error) => {
  console.error(`links.mjs: ${error.stack ?? error.message}`)
  process.exit(2)
})
