// __tests__/ultra-oracle-step.test.ts — step.js, run against a fake ego lite environment and a real run dir
// (docs/specs/2026-12-26-ultraoracle-ego-transport-design.md, "One call").
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import * as fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const STEP = fs.readFileSync(path.join(__dirname, '../scripts/hooks/ultra-oracle-page/step.js'), 'utf8')
type Env = Record<string, unknown>
const uoraStep = new Function(STEP + '\nreturn uoraStep')() as (cfg: Env, env: Env) => Promise<void>
const TAG = '0123456789abcdef', NAME = 'uora ' + TAG

let base = '', rd = ''
beforeEach(() => {
  base = fs.mkdtempSync(path.join(os.tmpdir(), 'uora-step-')); rd = base + '/run-' + TAG
  fs.mkdirSync(rd + '/c', { recursive: true }); fs.writeFileSync(rd + '/permit', ''); fs.mkdirSync(base + '/run-ffffffffffffffff')
})
afterEach(() => { fs.rmSync(base, { recursive: true, force: true }) })

interface Space { name: string; ownership: string }
// A fake ego lite: log holds every call that changes something, in order.
function ego(o: { spaces?: Space[]; evaluate?: (js: string) => unknown; onList?: () => void; onCreate?: () => void; onNewPage?: () => void; onUse?: () => void; finishThrows?: boolean; fs?: unknown } = {}) {
  const log: string[] = []
  const spaces = o.spaces ?? [{ name: NAME, ownership: 'agent' }]
  const page = (label: string) => ({
    label, goto: async (u: string) => { log.push('goto ' + label + ' ' + u) },
    evaluate: async (js: string) => { log.push('evaluate'); return o.evaluate ? o.evaluate(js) : 'READY' },
    setInputFiles: async (s: string, f: string[]) => { log.push('upload ' + s + ' ' + f.join()) },
  })
  const task = (name: string) => ({
    page, newPage: async () => { o.onNewPage?.(); return page('p2') },
    finish: async (a: unknown) => { log.push('finish ' + name + ' ' + JSON.stringify(a)); if (o.finishThrows) throw new Error('no') },
  })
  const env = {
    fs: o.fs ?? fs,
    listTaskSpaces: async () => { const s = spaces.slice(); o.onList?.(); return s },
    useTaskSpace: async (name: string) => { log.push('use ' + name); o.onUse?.(); return task(name) },
    createTaskSpace: async (name: string) => { log.push('create ' + name); o.onCreate?.(); return task(name) },
  }
  return { env, log }
}
const cfg = (op: string, extra: Env = {}) => ({ op, n: 3, tag: TAG, rd, page: 'p2', ...extra })
const result = () => (fs.existsSync(rd + '/c/r.3') ? fs.readFileSync(rd + '/c/r.3', 'utf8') : null)
const revoke = () => fs.rmSync(rd + '/permit')

describe('step.js', () => {
  it('ping answers PONG in a 0600 file and leaves no temp file', async () => {
    await uoraStep(cfg('ping'), ego().env)
    expect(result()).toBe('PONG\n')
    expect(fs.statSync(rd + '/c/r.3').mode & 0o777).toBe(0o600)
    expect(fs.readdirSync(rd + '/c')).toEqual(['r.3'])
  })

  it('open finishes agent-owned leftovers only, then loads ChatGPT in a new page', async () => {
    const e = ego({ spaces: [{ name: 'uora ffffffffffffffff', ownership: 'agent' }, { name: 'uora eeeeeeeeeeeeeeee', ownership: 'agentDelegatedToUser' },
      { name: 'uora dddddddddddddddd', ownership: 'user' }, { name: 'my trip', ownership: 'agent' }, { name: 'uora notes', ownership: 'agent' }] })
    await uoraStep(cfg('open'), e.env)
    expect(result()).toBe('PAGE p2\n')
    expect(e.log).toEqual(['use uora ffffffffffffffff', 'finish uora ffffffffffffffff {"keep":[]}', 'create ' + NAME, 'goto p2 https://chatgpt.com/'])
  })
  it('open leaves the space of a run it does not know alone: another HOME holds its own lock', async () => {
    const e = ego({ spaces: [{ name: 'uora 1111111111111111', ownership: 'agent' }] })
    await uoraStep(cfg('open'), e.env)
    expect(e.log).toEqual(['create ' + NAME, 'goto p2 https://chatgpt.com/'])
  })
  it('open goes on when a leftover will not close', async () => {
    const e = ego({ spaces: [{ name: 'uora ffffffffffffffff', ownership: 'agent' }], finishThrows: true }), old = base + '/run-ffffffffffffffff'
    fs.utimesSync(old, 1, 1)
    await uoraStep(cfg('open'), e.env)
    expect(result()).toBe('PAGE p2\n')
    expect(Date.now() - fs.statSync(old).mtimeMs).toBeLessThan(60000)   // the sweep leaves it for the next try
  })
  it('open stops when the permit goes between the listing and the first finish', async () => {
    const e = ego({ spaces: [{ name: 'uora ffffffffffffffff', ownership: 'agent' }], onList: revoke })
    await uoraStep(cfg('open'), e.env)
    expect(result()).toBe('STOPPED\n'); expect(e.log).toEqual([])
  })
  it('open leaves a leftover alone when the permit goes while reaching it', async () => {
    const e = ego({ spaces: [{ name: 'uora ffffffffffffffff', ownership: 'agent' }], onUse: revoke })
    await uoraStep(cfg('open'), e.env)
    expect(result()).toBe('STOPPED\n'); expect(e.log).toEqual(['use uora ffffffffffffffff'])
  })
  it.each(['onCreate', 'onNewPage'])('open finishes the space it just made when the permit goes during %s', async (when) => {
    const e = ego({ spaces: [], [when]: revoke })
    await uoraStep(cfg('open'), e.env)
    expect(result()).toBe('STOPPED\n'); expect(e.log).toEqual(['create ' + NAME, 'finish ' + NAME + ' {"keep":[]}'])
  })

  const MUTATING: [string, Env][] = [['open', {}], ['upload', { js: 'x', staged: '/s' }],
    ['eval', { snippet: 'j-send', js: 'x' }], ['eval', { snippet: 'j-press', js: 'x' }], ['eval', { snippet: 'j-archive', js: 'x' }]]
  it.each(MUTATING)('%s %j does nothing without a permit', async (op, extra) => {
    revoke()
    const e = ego({ evaluate: () => 'REF a' })
    await uoraStep(cfg(op, extra), e.env)
    expect(result()).toBe('STOPPED\n'); expect(e.log.filter((l) => !l.startsWith('use '))).toEqual([])
  })
  it.each(MUTATING)('%s %j changes nothing once the run dir is gone, and leaves no file', async (op, extra) => {
    fs.rmSync(rd, { recursive: true })
    const e = ego({ evaluate: () => 'REF a' })
    await expect(uoraStep(cfg(op, extra), e.env)).rejects.toThrow()
    expect(e.log.filter((l) => !l.startsWith('use '))).toEqual([]); expect(fs.existsSync(rd)).toBe(false)
  })
  it('eval of a read-only snippet needs no permit', async () => {
    revoke()
    await uoraStep(cfg('eval', { snippet: 'j-id', js: 'x' }), ego({ evaluate: () => 'NOID' }).env)
    expect(result()).toBe('NOID\n')
  })

  it('upload sets the staged file on the input J-input named', async () => {
    const e = ego({ evaluate: () => 'REF _r_n_' })
    await uoraStep(cfg('upload', { js: 'x', staged: '/s/uora.txt' }), e.env)
    expect(result()).toBe('UPLOADED\n'); expect(e.log.at(-1)).toBe('upload [id="_r_n_"] /s/uora.txt')
  })
  it('upload stops when the permit goes during J-input', async () => {
    const e = ego({ evaluate: () => { revoke(); return 'REF _r_n_' } })
    await uoraStep(cfg('upload', { js: 'x', staged: '/s' }), e.env)
    expect(result()).toBe('STOPPED\n'); expect(e.log.at(-1)).toBe('evaluate')
  })
  it.each(['NOREF', 'ERR draft'])('upload passes %s on without uploading', async (r) => {
    const e = ego({ evaluate: () => r })
    await uoraStep(cfg('upload', { js: 'x', staged: '/s' }), e.env)
    expect(result()).toBe(r + '\n'); expect(e.log.at(-1)).toBe('evaluate')
  })

  it('get writes the answer unchanged, 0600, before its result', async () => {
    const json = '{"text":"結論 😀 ' + String.fromCodePoint(0x2028) + '\\n"}', order: string[] = []
    const spy = { ...fs, renameSync: (a: string, b: string) => { order.push(path.basename(b)); fs.renameSync(a, b) } }
    await uoraStep(cfg('get', { js: 'x' }), ego({ evaluate: () => 'SAVED 1 ab\n' + json, fs: spy }).env)
    expect(fs.readFileSync(rd + '/c/answer.3.json', 'utf8')).toBe(json)
    expect(fs.statSync(rd + '/c/answer.3.json').mode & 0o777).toBe(0o600)
    expect(result()).toBe('SAVED 1 ab\n'); expect(order).toEqual(['answer.3.json', 'r.3'])
  })
  it('get passes an error on and writes no answer', async () => {
    await uoraStep(cfg('get', { js: 'x' }), ego({ evaluate: () => 'ERR rate 429' }).env)
    expect(result()).toBe('ERR rate 429\n'); expect(fs.readdirSync(rd + '/c')).toEqual(['r.3'])
  })

  it.each([
    ['agent', 'CLOSED', ['use ' + NAME, 'finish ' + NAME + ' {"keep":[]}']],
    ['user', 'CLOSED', []], ['agentDelegatedToUser', 'HANDED', []], ['something new', 'HANDED', []], [null, 'ABSENT', []],
  ])('close with ownership %s -> %s', async (ownership, want, calls) => {
    revoke()   // the teardown removes the permit first
    const e = ego({ spaces: ownership ? [{ name: NAME, ownership }] : [{ name: 'other', ownership: 'agent' }] })
    await uoraStep(cfg('close'), e.env)
    expect(result()).toBe(want + '\n'); expect(e.log).toEqual(calls)
  })
  it.each(['eval', 'upload', 'get'])('%s returns HANDED without useTaskSpace when the operator has control (F15)', async (op) => {
    const e = ego({ spaces: [{ name: NAME, ownership: 'agentDelegatedToUser' }] })
    await uoraStep(cfg(op, { js: 'x', snippet: 'j-poll', staged: '/s' }), e.env)
    expect(result()).toBe('HANDED\n'); expect(e.log).toEqual([])
  })

  it.each([
    ['a page timeout', 'eval', () => { throw new Error('PageEvaluationTimeoutError') }],
    ['a non-string result', 'eval', () => ({})],
    ['a non-string answer', 'get', () => undefined],
    ['two lines from eval', 'eval', () => 'A\nB'],
  ])('%s leaves no result file: the call is lost', async (_n, op, evaluate) => {
    await expect(uoraStep(cfg(op, { js: 'x', snippet: 'j-send' }), ego({ evaluate }).env)).rejects.toThrow()
    expect(result()).toBeNull()
  })
  it('a space that is gone, a failed close and an unknown op are lost calls', async () => {
    await expect(uoraStep(cfg('eval', { js: 'x' }), ego({ spaces: [] }).env)).rejects.toThrow()
    await expect(uoraStep(cfg('close'), ego({ finishThrows: true }).env)).rejects.toThrow()
    await expect(uoraStep(cfg('nope'), ego().env)).rejects.toThrow()
    expect(result()).toBeNull()
  })
  it.each(['get', 'close'])('a %s that outlives the cleanup leaves nothing behind', async (op) => {
    fs.rmSync(rd + '/c', { recursive: true })
    await expect(uoraStep(cfg(op, { js: 'x' }), ego({ evaluate: () => 'SAVED 1 a\n{}' }).env)).rejects.toThrow()
    expect(fs.readdirSync(rd)).toEqual(['permit'])
  })
})
