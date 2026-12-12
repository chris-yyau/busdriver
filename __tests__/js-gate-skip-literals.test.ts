/**
 * #1314: sanitized-node.sh allows without starting node when a closed JS gate's required
 * literal is absent from the payload. These tests pin the wrapper's literals and check them
 * against the hooks themselves, so the two cannot drift apart unnoticed.
 */
import { describe, it, expect } from 'vitest'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import * as path from 'node:path'
import { fileURLToPath } from 'node:url'
import { createRequire } from 'node:module'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const req = createRequire(import.meta.url)
const wrapperSource = readFileSync(path.join(root, 'hooks/gate-scripts/lib/sanitized-node.sh'), 'utf8')
const B = '\\'

const GATES = [
  { rel: 'scripts/hooks/block-no-verify.js', id: 'pre:bash:block-no-verify', row: '[gG][iI][tT]', need: /git/i },
  { rel: 'scripts/hooks/pre-bash-dev-server-block.js', id: 'pre:bash:dev-server-block', row: '[dD][eE][vV]', need: /dev/i },
].map(g => ({ ...g, run: req(path.join(root, g.rel)).run as (raw: string) => unknown }))

// The wrapper's condition, for a payload within its size cap.
const skips = (need: RegExp, raw: string) => !need.test(raw) && !raw.includes(B + 'u')

// A block on the command's content. "Could not classify" (deadline, parse failure) is not one:
// giving those up without the literal is the accepted change in the ADR 0016 amendment.
const blocksOnContent = (out: unknown) => {
  const r = out as { exitCode?: number, stderr?: string } | string
  return typeof r === 'object' && r?.exitCode === 2 && !/could not classify/.test(r.stderr ?? '')
}

const ATOMS = [
  'git', 'git ', 'git commit ', 'git push ', 'git -c core.hooksPath=/x commit ', 'commit ', 'push ',
  '--no-verify ', ' --no-verify', '-n ', '-nm ', '-m x ', '-c core.hooksPath=x ',
  'dev', 'npm run dev ', 'yarn dev ', 'pnpm dev', 'bun run dev', 'npm run ', 'yarn ', 'pnpm ', 'bun ', 'tmux ',
  'gi', 'de', 'g', 'i', 't', 'd', 'e', 'v', 'GIT ', 'Git ', 'DEV ', 'g""it ', "d''ev ", 'env ', 'sudo ', 'x',
  B, B + B, B + '\n', '"', "'", '`', '$(', ')', '(', '{ ', '; }', '&&', '||', ';', '&', '|', ' ', '\n', '\t', '#', "$'",
]

function payloads(n: number) {
  // mulberry32: integer arithmetic throughout, so the fixed seed does not collapse into a short cycle.
  let s = 1314
  const rnd = (k: number) => {
    s = (s + 0x6D2B79F5) | 0
    let t = Math.imul(s ^ (s >>> 15), 1 | s)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) % k
  }
  return Array.from({ length: n }, (_, k) => {
    let command = ''
    for (let j = rnd(14) + 1; j > 0; j--) command += ATOMS[rnd(ATOMS.length)]
    if (k % 10 === 1) return command // plain text
    const raw = JSON.stringify({ cwd: '/x', tool_name: 'Bash', tool_input: { command } })
    if (k % 10 === 2) return raw.slice(0, -2) // malformed JSON
    if (k % 10 === 3) return raw.replace(/g(?=it)/g, () => B + 'u0067').replace(/d(?=ev)/g, () => B + 'u0064')
    return raw
  })
}

describe('sanitized-node.sh skip literals', () => {
  it('the wrapper has exactly these rows', () => {
    const rows = [...wrapperSource.matchAll(/^\s*(scripts\/hooks\/\S+\.js)\)\s+_need='([^']+)'/gm)].map(m => [m[1], m[2]])
    expect(rows).toEqual(GATES.map(g => [g.rel, g.row]))
  })

  it.each(GATES)('$rel never blocks a payload the wrapper would skip', ({ need, run }) => {
    let blocks = 0
    let skipped = 0
    const wrong: string[] = []
    const corpus = payloads(20000)
    expect(new Set(corpus).size).toBeGreaterThan(15000)
    for (const raw of corpus) {
      const block = blocksOnContent(run(raw))
      const skip = skips(need, raw)
      blocks += +block
      skipped += +skip
      if (block && skip) wrong.push(raw)
    }
    expect(wrong.slice(0, 5)).toEqual([])
    // A corpus that never blocks, or never skips, would prove nothing.
    expect(blocks).toBeGreaterThan(500)
    expect(skipped).toBeGreaterThan(500)
  }, 60000)

  // The generator only knows today's words, so a new pattern must fail here instead.
  it('the hook patterns still need the literals', () => {
    const noVerify = readFileSync(path.join(root, GATES[0].rel), 'utf8')
    expect(noVerify.match(/const idx = input\.indexOf\(([^,]+),/)?.[1]).toBe("'git'")
    const dev = readFileSync(path.join(root, GATES[1].rel), 'utf8')
    const alternatives = dev.match(/const DEV_PATTERN = \/\\b\((.+)\)\(\?!\[\\w-\]\)\/;/)?.[1].split('|') ?? []
    expect(alternatives.length).toBeGreaterThan(3)
    for (const a of alternatives) expect(a).toContain('dev')
  })

  it.each(GATES)('$rel: the real wrapper agrees with the hook', ({ id, rel, run }) => {
    const sample = payloads(600).filter((raw, k) => k % 20 < 2 || (k % 20 < 6 && blocksOnContent(run(raw)))).slice(0, 60)
    expect(sample.some(raw => blocksOnContent(run(raw)))).toBe(true)
    // The wrapper as shipped, except that it finds this test's own node on any host.
    const cands = '_cands=(/opt/homebrew/bin /usr/local/bin /usr/bin /bin)'
    expect(wrapperSource.split(cands).length).toBe(2)
    const dir = mkdtempSync(path.join(tmpdir(), 'js-gate-skip-'))
    try {
      const wrapper = path.join(dir, 'wrapper.sh')
      writeFileSync(wrapper, wrapperSource.replace(cands, () => `_cands=('${path.dirname(process.execPath)}')`))
      for (const raw of sample) {
        const r = spawnSync('/usr/bin/env', ['-i', 'PATH=/usr/bin:/bin', 'CLAUDE_PLUGIN_ROOT=' + root,
          '/bin/bash', wrapper, id, rel, 'standard,strict'], { input: raw, encoding: 'utf8' })
        expect([r.status, raw]).toEqual([blocksOnContent(run(raw)) ? 2 : 0, raw])
      }
    } finally {
      rmSync(dir, { recursive: true, force: true })
    }
  }, 120000)
})
