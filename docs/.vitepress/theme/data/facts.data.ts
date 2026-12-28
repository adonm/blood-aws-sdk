// What every page may quote: facts read from the sources, the numbers measured by hand
// (docs/data/facts.json), the totals of the coverage data (docs/data/coverage.json), what
// the endpoint conformance program found (docs/data/conformance.json), and which CRT each
// release was built on (docs/data/crt-history.json).
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
// @ts-ignore: a plain JavaScript module, shared with the page generator.
import { DOCS, repoFacts } from '../../../scripts/lib/repo.mjs'
// @ts-ignore: a plain JavaScript module, shared with the page generator.
import { crtReleases, crtSince } from '../../../scripts/crt-history.mjs'

declare const data: any
export { data }

export default {
  watch: ['../../../data/*.json', '../../../../aws/**/service.blood', '../../../../workspace.blood'],
  load() {
    const coverage = JSON.parse(readFileSync(join(DOCS, 'data/coverage.json'), 'utf8'))
    const conformance = JSON.parse(readFileSync(join(DOCS, 'data/conformance.json'), 'utf8'))
    const measured = JSON.parse(readFileSync(join(DOCS, 'data/facts.json'), 'utf8'))
    const repository = (process.env.DOCS_REPOSITORY_URL || 'https://github.com/guizmaii-opensource/blood-aws').replace(/\/+$/, '')
    return {
      ...repoFacts(),
      // The releases, newest first, each with its Blood and its CRT, and since when the CRT stands.
      crt_releases: crtReleases(),
      // The row of the newest release: on a branch whose pins moved, the first row is not it.
      crt_released: crtReleases().find((row: any) => !row.pending),
      crt_since: crtSince(),
      repository,
      // How `blood pkg add` names the repository: `github:owner/name` for one on GitHub.
      package_source: repository.replace(/^https:\/\/github\.com\//, 'github:'),
      measured,
      conformance,
      coverage: {
        totals: coverage.totals,
        protocols: coverage.protocols,
        refusals: coverage.refusals,
        skips: coverage.skips,
        auth: coverage.auth,
        written_out: coverage.written_out,
        streams: coverage.streams,
      },
    }
  },
}
