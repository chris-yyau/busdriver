/**
 * #1314: sanitized-node.sh allows without starting node when a closed JS gate's required
 * literal is absent from the payload. These tests pin the wrapper's literals and check them
 * against the hooks themselves, so the two cannot drift apart unnoticed.
 */
import { describe, it, expect, afterAll } from 'vitest'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import * as path from 'node:path'
import { fileURLToPath } from 'node:url'
import { createRequire } from 'node:module'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const req = createRequire(import.meta.url)
const wrapperSource = readFileSync(path.join(root, 'hooks/gate-scripts/lib/sanitized-node.sh'), 'utf8')
const B = '\\'

const CFG_REL = 'scripts/hooks/config-protection.js'
const CFG_WORDS = ['eslint', 'prettier', 'biome.json', 'ruff.toml', '.shellcheckrc', '.stylelintrc', '.markdownlint']
// #1432: the characters outside ASCII that the hook's fold turns into letters of CFG_WORDS.
const FOLDS = ['\u{131}', '\u{17f}', '\u{212a}', '\u{fb00}', '\u{fb05}', '\u{fb06}']
const CFG_ROW = [...CFG_WORDS.map(w => w.replace(/[a-z]/g, c => `[${c}${c.toUpperCase()}]`)),
  ...FOLDS.map(c => '$' + [...Buffer.from(c)].map(b => B + 'x' + b.toString(16)).join(''))]
const CFG_NEEDLES = [...CFG_WORDS, ...FOLDS]
const cfgHas = (r: string) => {
  const lower = r.replace(/[A-Z]/g, c => c.toLowerCase())
  return CFG_NEEDLES.some(w => lower.includes(w))
}
const foldsIntoWord = (s: string) => {
  const f = s.toUpperCase().toLowerCase()
  return CFG_WORDS.some(w => w.includes(f))
}
function nonAsciiSources() {
  const found: string[] = []
  for (let c = 0x80; c < 0x110000; c++) {
    const s = String.fromCodePoint(c)
    if (foldsIntoWord(s)) found.push(s)
  }
  return found
}
const PROTECTED: string[] = [...req(path.join(root, CFG_REL)).PROTECTED_FILES]
const RECASED = [
  ...PROTECTED.map(n => n.replace(/[a-z]/, c => c.toUpperCase())), ...PROTECTED.map(n => n.toUpperCase()),
  ...PROTECTED.map(n => n.replace('ff', '\u{fb00}').replace('st', '\u{fb06}').replace('i', '\u{131}').replace('s', '\u{17f}').replace('k', '\u{212a}')),
]
// Every protected name exists here in each spelling, so an edit naming one blocks on any file
// system. No literal may be in its path.
const DIR = realpathSync(mkdtempSync(path.join(tmpdir(), 'jsgate-')))
for (const n of [...PROTECTED, ...RECASED]) writeFileSync(path.join(DIR, n), '')
afterAll(() => rmSync(DIR, { recursive: true, force: true }))

type Gate = { rel: string, id: string, row: string[], has: (raw: string) => boolean, gen: (n: number) => string[] }
const GATES = ([
  { rel: 'scripts/hooks/block-no-verify.js', id: 'pre:bash:block-no-verify', row: ['[gG][iI][tT]'], has: (r: string) => /git/i.test(r), gen: (n: number) => payloads(n) },
  { rel: 'scripts/hooks/pre-bash-dev-server-block.js', id: 'pre:bash:dev-server-block', row: ['[dD][eE][vV]'], has: (r: string) => /dev/i.test(r), gen: (n: number) => payloads(n) },
  { rel: CFG_REL, id: 'pre:config-protection', row: CFG_ROW, has: cfgHas, gen: (n: number) => edits(n) },
] as Gate[]).map(g => ({ ...g, run: req(path.join(root, g.rel)).run as (raw: string) => unknown }))

// The wrapper's condition, for a payload within its size cap.
const skips = (g: Gate, raw: string) => !g.has(raw) && !raw.includes(B + 'u')

// config-protection throws on a truthy non-string path; the runner blocks on that under
// --fail-closed, and a skip gives it up (the accepted change in the ADR 0016 amendment).
const crashPayload = (raw: string) => {
  try {
    const t = JSON.parse(raw)?.tool_input
    const v = t?.file_path || t?.file
    return !!v && typeof v !== 'string'
  } catch { return false }
}
const verdict = (g: { run: (raw: string) => unknown }, raw: string) => {
  try {
    return blocksOnContent(g.run(raw)) ? 'block' : 'allow'
  } catch (e) {
    if (crashPayload(raw) && (e as { code?: string })?.code === 'ERR_INVALID_ARG_TYPE') return 'crash'
    throw e
  }
}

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
  'gi', 'de', 'g', 'i', 't', 'd', 'e', 'v', 'GIT ', 'Git ', '/usr/bin/GIT ', 'gIt ', 'GIT.EXE ', 'DEV ', 'g""it ', "d''ev ", 'env ', 'sudo ', 'x',
  B, B + B, B + '\n', '"', "'", '`', '$(', ')', '(', '{ ', '; }', '&&', '||', ';', '&', '|', ' ', '\n', '\t', '#', "$'",
]

// mulberry32: integer arithmetic throughout, so the fixed seed does not collapse into a short cycle.
function seeded(seed: number) {
  let s = seed
  return (k: number) => {
    s = (s + 0x6D2B79F5) | 0
    let t = Math.imul(s ^ (s >>> 15), 1 | s)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) % k
  }
}

function payloads(n: number) {
  const rnd = seeded(1314)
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

const NAMES = [...PROTECTED, ...RECASED]
const PIECES = [
  ...NAMES, 'eslintrc', '.Eslintrc', 'prettier.config.ts', 'biome', 'ruff', '.shellcheck', 'stylelint.json',
  'markdownlint.json', 'src/', 'a/b/', DIR + '/', '/', '..', '../', './', '.', B, '"', "'", ' ', 'x', 'README.md', 'é',
]
const ESC = /(eslint|prettier|biome|ruff|shellcheck|stylelint|markdownlint)/g
const ODD = [42, true, {}, [], 0, false, null, '', { a: 'eslint' }, ['biome.json'], 1.5]

// Pieces first, so kinds 4 and 5 draw the same numbers before replacing the path.
function editPath(rnd: (k: number) => number, kind: number) {
  let p = ''
  for (let j = rnd(5) + 1; j > 0; j--) p += PIECES[rnd(PIECES.length)]
  if (kind === 4 || kind === 5) p = (rnd(2) ? DIR + '/' : '') + PROTECTED[rnd(PROTECTED.length)]
  return p
}

function editPayload(k: number, kind: number, p: string, raw: string) {
  if (kind === 1) return p // plain text
  if (kind === 2) return raw.slice(0, -2) // malformed JSON
  if (kind === 3) return raw.replace(ESC, m => B + 'u00' + m.charCodeAt(0).toString(16) + m.slice(1))
  if (kind === 8 && k % 100 === 8) return ''
  return raw
}

function edits(n: number) {
  const rnd = seeded(2026)
  return Array.from({ length: n }, (_, k) => {
    const kind = k % 10
    const p = editPath(rnd, kind)
    const value: unknown = kind === 7 ? ODD[rnd(ODD.length)] : p
    const tool = ['Write', 'Edit', 'MultiEdit'][rnd(3)]
    const cwd = [DIR, DIR, '.', undefined][rnd(4)]
    const raw = JSON.stringify({ tool_name: tool, cwd, tool_input: { [rnd(2) ? 'file_path' : 'file']: value, content: 'x' } })
    return editPayload(k, kind, p, raw)
  })
}

type Run = Gate & { run: (raw: string) => unknown }

// One pass over a corpus: blocks the hook makes, payloads the wrapper skips, and the overlap.
function tally(g: Run, corpus: string[]) {
  const t = { blocks: 0, skipped: 0, crashes: 0, wrong: [] as string[] }
  for (const raw of corpus) {
    const v = verdict(g, raw)
    const skip = skips(g, raw)
    // For config-protection only a protected name resolving to a planted file counts.
    const block = v === 'block' && (g.rel !== CFG_REL || /^BLOCKED: Modifying/.test((g.run(raw) as { stderr: string }).stderr))
    t.blocks += +block
    t.skipped += +skip
    t.crashes += +(v === 'crash' && skip)
    if (v === 'block' && skip) t.wrong.push(raw)
  }
  return t
}

// The real-wrapper sample: some of everything, more blocks, and for config-protection every
// empty and crash payload.
const inSample = (g: Run, raw: string, k: number) => k % 20 < 2 || (k % 20 < 6 && verdict(g, raw) === 'block')
  || (g.rel === CFG_REL && (raw === '' || crashPayload(raw)))

// The wrapper's exit status for a payload, per class.
function wantStatus(g: Run, raw: string) {
  if (raw === '') return 2
  const v = verdict(g, raw)
  if (v === 'crash') return skips(g, raw) ? 0 : 2
  return v === 'block' ? 2 : 0
}

describe('sanitized-node.sh skip literals', () => {
  it('the wrapper has exactly these rows', () => {
    const rows = [...wrapperSource.matchAll(/^\s*(scripts\/hooks\/\S+\.js)\)\s+_need=\(([^)]*)\)/gm)]
      .map(m => [m[1], (m[2].match(/\$?'[^']*'|\S+/g) ?? []).map(w => w.replace(/'/g, ''))])
    expect(rows).toEqual(GATES.map(g => [g.rel, g.row]))
  })

  it('the planted directory holds no literal', () => {
    expect(GATES.every(g => !g.has(DIR))).toBe(true)
  })

  it.each(GATES)('$rel never blocks a payload the wrapper would skip', (g) => {
    const corpus = g.gen(20000)
    expect(new Set(corpus).size).toBeGreaterThan(g.rel === CFG_REL ? 12000 : 15000)
    const { blocks, skipped, crashes, wrong } = tally(g, corpus)
    expect(wrong.slice(0, 5)).toEqual([])
    if (g.rel === CFG_REL) expect(crashes).toBeGreaterThan(0)
    // A corpus that never blocks, or never skips, would prove nothing.
    expect(blocks).toBeGreaterThan(500)
    expect(skipped).toBeGreaterThan(500)
  }, 60000)

  // The generator only knows today's words, so a new pattern must fail here instead.
  it('the hook patterns still need the literals', () => {
    const noVerify = readFileSync(path.join(root, GATES[0].rel), 'utf8')
    expect(noVerify.match(/const idx = input\.indexOf\(([^,]+),/)?.[1]).toBe("'git'")
    // #1415: the second check runs on the plain spelling, which only lowercases g-i-t runs.
    expect(noVerify).toContain('const GIT_WORD = /git/gi;')
    expect(noVerify).toContain("const plain = input.replace(GIT_WORD, 'git');")
    expect(noVerify).toContain("const CHECK_SCRIPT = new vm.Script('checkCommand(cmd)');")
    expect(noVerify).toContain('const result = checkCommandAll(command);')
    const dev = readFileSync(path.join(root, GATES[1].rel), 'utf8')
    const alternatives = dev.match(/const DEV_PATTERN = \/\\b\((.+)\)\(\?!\[\\w-\]\)\/;/)?.[1].split('|') ?? []
    expect(alternatives.length).toBeGreaterThan(3)
    for (const a of alternatives) expect(a).toContain('dev')
  })

  it('config-protection: every protected name contains a literal, and the comparison is unchanged', () => {
    expect(PROTECTED.length).toBeGreaterThan(30)
    expect(PROTECTED.filter(n => !CFG_WORDS.some(w => n.includes(w)))).toEqual([])
    // The fold has no other non-ASCII source for a letter of these words.
    expect(nonAsciiSources()).toEqual(FOLDS)
    const src = readFileSync(path.join(root, CFG_REL), 'utf8')
    expect(src).toContain([
      '  const input = parseInput(inputOrRaw);',
      "  const filePath = input?.tool_input?.file_path || input?.tool_input?.file || '';",
      '  if (!filePath) return { exitCode: 0 };',
      '',
      '  const basename = path.basename(filePath);',
    ].join('\n'))
    expect(src).toContain('  if (!PROTECTED_FILES.has(basename.toUpperCase().toLowerCase())) return { exitCode: 0 };')
    expect(src.match(/PROTECTED_FILES\.has/g)?.length).toBe(1)
    expect(src.match(/exitCode: 2,/g)?.length).toBe(3)
  })

  it.each(GATES)('$rel: the real wrapper agrees with the hook', (g) => {
    const { id, rel } = g
    const sample = g.gen(600).filter((raw, k) => inSample(g, raw, k)).slice(0, 90)
    expect(sample.some(raw => verdict(g, raw) === 'block')).toBe(true)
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
        expect([r.status, raw]).toEqual([wantStatus(g, raw), raw])
      }
    } finally {
      rmSync(dir, { recursive: true, force: true })
    }
  }, 120000)
})
