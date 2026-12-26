// __tests__/ultra-oracle-snippets.test.ts — the page snippets of the ego lite transport
// (docs/specs/2026-12-26-ultraoracle-ego-transport-design.md, "Tests").
// Each snippet file is one expression. It is evaluated in a fresh vm context whose
// location/document/fetch/crypto are mocks. Timers and Date are vitest fake timers,
// so waits run instantly.
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'
import { readFileSync } from 'node:fs'
import { webcrypto, createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import vm from 'node:vm'
import path from 'node:path'

const DIR = path.join(__dirname, '../scripts/hooks/ultra-oracle-page')
const TAG = '0123456789abcdef'
const ID = '6a1f0c2e-1111-4222-8333-0000000c0de0'
const GRAMMAR = /^(READY|REF [A-Za-z0-9_:-]+|NOREF|ATTACHED|SENT|UORA_ID [0-9a-f-]{36}|NOTICE|HELD|NOID|PRESSED|NOPRESS|PENDING|DONE|SAVED [0-9]+ [0-9a-f]{64}|ARCHIVED|ERR [a-z0-9_-]+( [0-9]{3})?)$/
const src = (name: string) => readFileSync(path.join(DIR, `${name}.js`), 'utf8').split('__UORA_TAG__').join(TAG).split('__UORA_ID__').join(ID)

type Ctx = Record<string, unknown>
async function runRaw(name: string, ctx: Ctx): Promise<string> {
  const sandbox = vm.createContext({
    Date, setTimeout, clearTimeout, AbortController, TextEncoder, crypto: webcrypto, ...ctx,
  })
  const p = vm.runInContext(src(name), sandbox) as Promise<string>
  await vi.runAllTimersAsync()
  return p
}
async function run(name: string, ctx: Ctx): Promise<string> {
  const out = await runRaw(name, ctx)
  expect(name === 'j-get' ? out.split('\n')[0] : out).toMatch(GRAMMAR)   // J-get's answer follows its first line
  return out
}

const HOME = { origin: 'https://chatgpt.com', pathname: '/' }
const CONV = { origin: 'https://chatgpt.com', pathname: `/c/${ID}` }

interface Input { id: string; aria?: string; label?: string; outside?: boolean }
interface DomOpts { model?: string; composer?: boolean; focusTakes?: boolean; insertTakes?: boolean; clickThrows?: boolean;
  send?: 'enabled' | 'disabled' | 'none' | 'outside'; removes?: string[]; progress?: boolean; draft?: string; paras?: number; other?: number
  dialogs?: ReturnType<typeof dialog>[]; inputs?: Input[]
  loose?: string; editors?: number; brk?: 'end' | 'middle' | 'two'; brClass?: boolean; delBr?: boolean; readonly?: boolean }
const mockInput = (i: Input) => ({ id: i.id, getAttribute: () => i.aria ?? null, labels: i.label ? [{ textContent: i.label }] : [] })
// The composer's form: its Send button, upload progress and attachment chips.
function mockForm(o: DomOpts, sendBtn: unknown) {
  // Read o at query time: some tests change it while the snippet runs.
  const removes = () => (o.removes ?? []).map((n) => ({ getAttribute: () => `Remove ${n}` }))
  const one: Record<string, () => unknown> = {
    'button[aria-label="Send"]': () => (o.send === 'enabled' || o.send === 'disabled' ? sendBtn : null),
    '[role=progressbar]': () => (o.progress ? {} : null),
    'button[aria-label^="Remove "]': () => removes()[0] ?? null,
  }
  return {
    querySelector: (s: string) => one[s]?.() ?? null,
    querySelectorAll: (s: string) => (s === 'button[aria-label^="Remove "]' ? removes()
      : s === 'input[type=file]' ? (o.inputs ?? []).filter((i) => !i.outside).map(mockInput) : []),
  }
}
// The editor's querySelectorAll: its paragraphs, its breaks (the filler class unless brClass is false; 'two' is a
// classless break before the filler) and any other elements. Read o at query time: delBr changes it mid-run.
function editorAll(o: DomOpts, P: unknown) {
  const br = (nextSibling: unknown, filler: boolean) => ({ parentNode: P, nextSibling,
    classList: { contains: (c: string) => filler && c === 'ProseMirror-trailingBreak' } })
  const shapes = { end: (on: boolean) => [br(null, on)], middle: (on: boolean) => [br({}, on)], two: () => [br({}, false), br(null, true)] }
  return (s: string): unknown[] => {
    const brs = o.brk ? shapes[o.brk](o.brClass !== false) : []
    const filler = brs.filter((b) => b.classList.contains('ProseMirror-trailingBreak'))
    const other = new Array(o.other ?? 0).fill({})
    const all: Record<string, () => unknown[]> = {
      p: () => new Array(o.paras ?? 1).fill({}),
      br: () => brs,
      'br.ProseMirror-trailingBreak': () => filler,
      '*:not(p):not(br)': () => other,
      '*:not(p):not(br.ProseMirror-trailingBreak)': () => [...other, ...brs.filter((b) => !filler.includes(b))],
    }
    if (!all[s]) throw new Error(`mock: unmodelled selector ${s}`)
    return all[s]()
  }
}
// The editing commands J-send runs; insertText and delete change the composer as ChatGPT's editor does.
function execCommand(o: DomOpts, ed: { textContent: string }, calls: { insert: number }) {
  return (c: string, _u: boolean, t: string) => {
    if (c === 'insertText') { calls.insert++; if (o.insertTakes !== false) ed.textContent += t; else ed.textContent += 'X'; if (o.delBr) o.brk = undefined }
    // delBr: ChatGPT's editor leaves <p><br></p>, a break without the filler class, after the delete (E29)
    else if (c === 'delete') { ed.textContent = ''; if (o.delBr) { o.brk = 'end'; o.brClass = false } }
    return true
  }
}
function dom(o: DomOpts = {}) {
  const calls = { focus: 0, insert: 0, click: 0 }
  const sendBtn = { disabled: o.send === 'disabled', click: () => { calls.click++; if (o.clickThrows) throw new Error('page') } }
  const form = mockForm(o, sendBtn)
  const doc: Record<string, unknown> = { activeElement: null }
  const P = { get textContent() { return o.loose ?? ed.textContent } }
  const ed = {
    textContent: o.draft ?? '',
    get isContentEditable() { return !o.readonly },
    get childElementCount() { return (o.paras ?? 1) + (o.other ?? 0) },
    querySelectorAll: editorAll(o, P),
    closest: (s: string) => (s === 'form' ? form : null),
    contains: (n: unknown) => n === ed,
    // the paragraph's own text; `loose` models text sitting outside it
    querySelector: (s: string) => (s === 'p' && (o.paras ?? 1) > 0 ? P : null),
    focus: () => { calls.focus++; if (o.focusTakes !== false) doc.activeElement = ed },
  }
  doc.querySelector = (s: string) =>
    s === '.ProseMirror' ? (o.composer === false ? null : ed)
    : s === 'button[aria-label="Select ChatGPT model"]' ? (o.model === undefined ? null : { textContent: o.model })
    : s === 'button[aria-label="Send"]' ? (o.send === 'outside' ? sendBtn : null) : null
  doc.querySelectorAll = (s: string) => {
    if (s === '.ProseMirror') return o.composer === false ? [] : new Array(o.editors ?? 1).fill(ed)
    if (s === '[role=dialog]') return o.dialogs ?? []
    const id = /^\[id="(.*)"\]$/.exec(s)
    if (id) return (o.inputs ?? []).filter((i) => i.id === id[1])
    throw new Error(`mock: unmodelled selector ${s}`)
  }
  doc.execCommand = execCommand(o, ed, calls)
  doc.getSelection = () => ({ anchorNode: ed, focusNode: ed, toString: () => ed.textContent })   // selectAll selects the whole composer
  return { doc, calls, ed }
}

beforeEach(() => { vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'Date'] }) })
afterEach(() => { vi.useRealTimers() })

describe('J-home', () => {
  it('ERR draft when the page holds a second editor (revision 16)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro', editors: 2 }).doc })).toBe('ERR draft')
  })
  it('READY with the filler break as the empty paragraph\'s last child; ERR draft with a break inside the sentence (revision 16)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro', brk: 'end' }).doc })).toBe('READY')
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro', draft: 'Follow the instructions in the attached file.', brk: 'middle' }).doc })).toBe('ERR draft')
  })
  it('a composer that stays read-only -> ERR not-home; one that becomes editable while polling -> READY (revision 16)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro', readonly: true }).doc })).toBe('ERR not-home')
    const o = { model: 'Thinking effort / Pro', readonly: true }
    setTimeout(() => { o.readonly = false }, 1000)
    expect(await run('j-home', { location: HOME, document: dom(o).doc })).toBe('READY')
  })
  it('two editors with the first read-only -> ERR draft at once, not ERR not-home (revision 16)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro', readonly: true, editors: 2 }).doc })).toBe('ERR draft')
  })
  it('an editor with no content yet is polled, and a draft restored into it -> ERR draft (revision 16)', async () => {
    const o: DomOpts = { model: 'Thinking effort / Pro', paras: 0 }
    const d = dom(o)
    setTimeout(() => { o.paras = 1; d.ed.textContent = 'my notes' }, 1000)
    expect(await run('j-home', { location: HOME, document: d.doc })).toBe('ERR draft')
  })
  it('an editor that never renders content -> ERR not-home (revision 16)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro', paras: 0 }).doc })).toBe('ERR not-home')
  })
  it('an attachment chip or upload beside an editor with no content yet -> ERR draft at once (revision 16)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro', paras: 0, removes: ['notes.pdf'] }).doc })).toBe('ERR draft')
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro', paras: 0, progress: true }).doc })).toBe('ERR draft')
  })
  it('READY on the home composer with Pro', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Pro' }).doc })).toBe('READY')
  })
  it('ERR pro on a non-Pro model label', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Thinking effort / Standard' }).doc })).toBe('ERR pro')
  })
  it('READY when the model control renders after the first read (#1086)', async () => {
    const { doc } = dom({ model: 'Thinking effort / Pro' })
    const q = doc.querySelector as (s: string) => unknown
    let reads = 0
    doc.querySelector = (s: string) => (s === 'button[aria-label="Select ChatGPT model"]' && reads++ < 3 ? null : q(s))
    expect(await run('j-home', { location: HOME, document: doc })).toBe('READY')
    expect(reads).toBe(4)
  })
  it('ERR pro when the model control is missing', async () => {
    expect(await run('j-home', { location: HOME, document: dom({}).doc })).toBe('ERR pro')
  })
  it('ERR signed-out on the login page (F8)', async () => {
    expect(await run('j-home', { location: { origin: HOME.origin, pathname: '/auth/login' }, document: dom({}).doc })).toBe('ERR signed-out')
  })
  it('ERR not-home off the home path', async () => {
    expect(await run('j-home', { location: CONV, document: dom({ model: 'Pro' }).doc })).toBe('ERR not-home')
  })
  it('ERR origin on another origin', async () => {
    expect(await run('j-home', { location: { origin: 'https://evil.example', pathname: '/' }, document: dom({ model: 'Pro' }).doc })).toBe('ERR origin')
  })
  it('a throwing document still yields a grammar line', async () => {
    const doc = { querySelector: () => { throw new Error('page text that must not leak') } }
    expect(await run('j-home', { location: HOME, document: doc })).toBe('ERR schema')
  })
  // Revision 16: J-home (and J-recheck, the same snippet) stops before the upload on a draft no consult left.
  it('ERR draft when the home composer holds the operator\'s text', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', draft: 'my own notes' }).doc })).toBe('ERR draft')
  })
  it('ERR draft when the home composer holds an attachment chip', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', removes: ['photo.png'] }).doc })).toBe('ERR draft')
  })
  it('READY when the composer holds exactly the sentence an earlier consult left', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', draft: 'Follow the instructions in the attached file.' }).doc })).toBe('READY')
  })
  it('ERR draft when the sentence an earlier consult left sits beside more blocks', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', draft: 'Follow the instructions in the attached file.', paras: 2 }).doc })).toBe('ERR draft')
  })
  it('ERR draft when a line break splits the sentence an earlier consult left', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', draft: 'Follow the instructions in the attached file.', brk: 'middle', brClass: false }).doc })).toBe('ERR draft')
  })
  it('READY with an empty paragraph whose one break has no class, as J-send\'s delete leaves it (E29, revision 20)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', brk: 'end', brClass: false }).doc })).toBe('READY')
  })
  it('ERR draft with a classless break after the sentence, or one beside the filler break (revision 20)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', draft: 'Follow the instructions in the attached file.', brk: 'end', brClass: false }).doc })).toBe('ERR draft')
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', brk: 'two' }).doc })).toBe('ERR draft')
  })
  it('ERR draft when a nested block holds the sentence an earlier consult left', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', draft: 'Follow the instructions in the attached file.', paras: 2, other: 1 }).doc })).toBe('ERR draft')
  })
  it('ERR draft when part of the sentence an earlier consult left sits outside its paragraph', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', draft: 'Follow the instructions in the attached file.', loose: 'the instructions in the attached file.' }).doc })).toBe('ERR draft')
  })
  it('ERR draft when the empty composer holds a single non-text block such as a rule', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', paras: 0, other: 1 }).doc })).toBe('ERR draft')
  })
  it('ERR draft when another attachment is still loading (progress bar, no chip yet)', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', progress: true }).doc })).toBe('ERR draft')
  })
  it('ERR not-home at the deadline when the composer has no enclosing form', async () => {
    const { doc, ed } = dom({ model: 'Pro' })
    ed.closest = () => null
    expect(await run('j-home', { location: HOME, document: doc })).toBe('ERR not-home')
  })
  it('waits for the composer to render before reading its draft', async () => {
    const { doc } = dom({ model: 'Pro', draft: 'my own notes' })
    const q = doc.querySelector as (s: string) => unknown
    let reads = 0
    doc.querySelector = (s: string) => (s === '.ProseMirror' && reads++ < 3 ? null : q(s))
    expect(await run('j-home', { location: HOME, document: doc })).toBe('ERR draft')
    expect(reads).toBe(4)
  })
  it('ERR not-home at the deadline when Pro shows but the composer never renders', async () => {
    expect(await run('j-home', { location: HOME, document: dom({ model: 'Pro', composer: false }).doc })).toBe('ERR not-home')
  })
})

describe('J-attached', () => {
  const me = `uora-${TAG}.txt`
  it('ATTACHED with the finished chip, an enabled Send and no progressbar', async () => {
    expect(await run('j-attached', { location: HOME, document: dom({ removes: [me], send: 'enabled' }).doc })).toBe('ATTACHED')
  })
  it('PENDING with no chip, after one check', async () => {
    expect(await run('j-attached', { location: HOME, document: dom({ send: 'enabled' }).doc })).toBe('PENDING')
  })
  it('PENDING while the upload is still in progress', async () => {
    expect(await run('j-attached', { location: HOME, document: dom({ removes: [me], send: 'enabled', progress: true }).doc })).toBe('PENDING')
  })
  it('PENDING while Send is disabled (failed chip)', async () => {
    expect(await run('j-attached', { location: HOME, document: dom({ removes: [me], send: 'disabled' }).doc })).toBe('PENDING')
  })
  it("ERR upload on ChatGPT's renamed copy (E19)", async () => {
    expect(await run('j-attached', { location: HOME, document: dom({ removes: [`uora-${TAG}(1).txt`], send: 'enabled' }).doc })).toBe('ERR upload')
  })
})

describe('J-send', () => {
  const S = 'Follow the instructions in the attached file.'
  it('a filler break inside the leftover sentence -> ERR draft, nothing deleted or clicked (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: [`uora-${TAG}.txt`], draft: S, brk: 'middle' })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.ed.textContent).toBe(S); expect(d.calls).toMatchObject({ insert: 0, click: 0 })
  })
  it('a second editor on the page -> ERR draft, nothing inserted or clicked (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: [`uora-${TAG}.txt`], editors: 2 })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
  })
  const OWN = [`uora-${TAG}.txt`]
  it('the happy path clicks only the in-form Send button', async () => {
    const d = dom({ send: 'enabled', removes: OWN })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('SENT')
    expect(d.calls).toMatchObject({ focus: 1, insert: 1, click: 1 })
  })
  it.each([
    ['no composer', { composer: false, send: 'enabled' } as DomOpts, 'ERR focus'],
    ['focus not taken', { focusTakes: false, send: 'enabled' } as DomOpts, 'ERR focus'],
    ['inserted text differs', { insertTakes: false, send: 'enabled' } as DomOpts, 'ERR focus'],
    ['no Send button', { send: 'none' } as DomOpts, 'ERR send'],
    ['a disabled Send button', { send: 'disabled' } as DomOpts, 'ERR send'],
    ['a Send button outside the form only', { send: 'outside' } as DomOpts, 'ERR send'],
  ])('%s', async (_n, o, want) => {
    const d = dom({ removes: OWN, ...o })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe(want)
    expect(d.calls.click).toBe(0)
  })
  it('a wrong origin returns ERR origin with zero focus, insert or click calls', async () => {
    const d = dom({ send: 'enabled', removes: OWN })
    expect(await run('j-send', { location: { origin: 'https://evil.example', pathname: '/' }, document: d.doc })).toBe('ERR origin')
    expect(d.calls).toMatchObject({ focus: 0, insert: 0, click: 0 })
  })
  it('a wrong pathname returns ERR not-home with zero focus, insert or click calls', async () => {
    const d = dom({ send: 'enabled', removes: OWN })
    expect(await run('j-send', { location: CONV, document: d.doc })).toBe('ERR not-home')
    expect(d.calls).toMatchObject({ focus: 0, insert: 0, click: 0 })
  })
  it('a leftover composer draft -> ERR draft with no insert, no click, and the draft untouched (live r1)', async () => {
    const d = dom({ send: 'enabled', draft: 'someone else\'s draft', removes: OWN })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
    expect(d.ed.textContent).toBe('someone else\'s draft')
  })
  it('the sentence beside more blocks is someone else\'s draft: ERR draft, untouched (revision 16)', async () => {
    const d = dom({ send: 'enabled', draft: S, removes: OWN, paras: 2 })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
    expect(d.ed.textContent).toBe(S)
  })
  it('the sentence partly outside its paragraph is someone else\'s draft: ERR draft, untouched (revision 16)', async () => {
    const d = dom({ send: 'enabled', draft: S, removes: OWN, loose: 'the instructions in the attached file.' })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
    expect(d.ed.textContent).toBe(S)
  })
  it('the sentence split by a line break is someone else\'s draft: ERR draft, untouched (revision 16)', async () => {
    const d = dom({ send: 'enabled', draft: S, removes: OWN, brk: 'middle', brClass: false })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
  })
  it("the previous consult's sentence is cleared and sent once when the delete leaves a classless break (E29, revision 20)", async () => {
    const d = dom({ send: 'enabled', draft: S, removes: OWN, delBr: true })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('SENT')
    expect(d.calls).toMatchObject({ insert: 1, click: 1 })
    expect(d.ed.textContent).toBe(S)
  })
  it('the sentence followed by a classless break is someone else\'s draft: ERR draft, untouched (revision 20)', async () => {
    const d = dom({ send: 'enabled', draft: S, removes: OWN, brk: 'end', brClass: false })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
    expect(d.ed.textContent).toBe(S)
  })
  it("the previous consult's own sentence left as a draft is cleared, then sent once (live r1)", async () => {
    const d = dom({ send: 'enabled', draft: S, removes: OWN })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('SENT')
    expect(d.calls).toMatchObject({ insert: 1, click: 1 })
    expect(d.ed.textContent).toBe(S)
  })
  it('a throw out of the click itself is still SENT, never a result that says nothing was sent', async () => {
    const d = dom({ send: 'enabled', removes: OWN, clickThrows: true })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('SENT')
    expect(d.calls.click).toBe(1)
  })
  it('a disabled Send button after inserting -> ERR send and the sentence is removed again', async () => {
    const d = dom({ removes: OWN, send: 'disabled' })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR send')
    expect(d.ed.textContent).toBe('')
  })
  it('an insert that did not produce exactly the sentence -> ERR focus, and the composer is left as it is (revision 16)', async () => {
    const d = dom({ removes: OWN, insertTakes: false, send: 'enabled' })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR focus')
    expect(d.ed.textContent).toBe('X')
  })
  it('a failure after the composer content changed deletes nothing (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    let deletes = 0
    d.doc.execCommand = (c: string, u: boolean, t: string) => {
      if (c === 'insertText') { const r = ex(c, u, t); d.ed.textContent += ' restored draft'; return r }
      if (c === 'delete') deletes++
      return ex(c, u, t)
    }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR focus')
    expect(deletes).toBe(0)
    expect(d.calls.click).toBe(0)
    expect(d.ed.textContent).toBe(`${S} restored draft`)
  })
  it('an insert that reports success but leaves the composer empty -> ERR focus even with Send disabled (revision 16)', async () => {
    const d = dom({ send: 'disabled', removes: OWN }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    let deletes = 0
    d.doc.execCommand = (c: string, u: boolean, t: string) => { if (c === 'insertText') return true; if (c === 'delete') deletes++; return ex(c, u, t) }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR focus')
    expect(deletes).toBe(0)
    expect(d.ed.textContent).toBe('')
  })
  it.each([
    ['a foreign chip beside the consult\'s own', [`uora-${TAG}.txt`, 'photo.png']],
    ['no chip at all', [] as string[]],
    ['only a foreign chip', ['photo.png']],
  ])('%s -> ERR draft before anything is touched (revision 16)', async (_n, removes) => {
    const d = dom({ send: 'enabled', removes, draft: S })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ focus: 0, insert: 0, click: 0 })
    expect(d.ed.textContent).toBe(S)
  })
  it('a failure after focus moved elsewhere deletes nothing outside the composer (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    let deletes = 0
    d.doc.execCommand = (c: string, u: boolean, t: string) => {
      if (c === 'insertText') { const r = ex(c, u, t); d.doc.activeElement = { other: true }; return r }
      if (c === 'delete') deletes++
      return ex(c, u, t)
    }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(deletes).toBe(0)
    expect(d.calls.click).toBe(0)
    expect(d.ed.textContent).toBe(S)
  })
  it('a second paragraph that appears while inserting -> ERR draft, no click, nothing deleted (revision 16)', async () => {
    const o: DomOpts = { send: 'enabled', removes: OWN }
    const d = dom(o); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    let deletes = 0
    d.doc.execCommand = (c: string, u: boolean, t: string) => { if (c === 'insertText') o.paras = 2; if (c === 'delete') deletes++; return ex(c, u, t) }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls.click).toBe(0)
    expect(deletes).toBe(0)
  })
  it('an editor replaced while inserting -> ERR draft, no click, nothing deleted (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    const q = d.doc.querySelector as (s: string) => unknown
    let deletes = 0
    d.doc.execCommand = (c: string, u: boolean, t: string) => {
      if (c === 'insertText') d.doc.querySelector = (s: string) => (s === '.ProseMirror' ? { textContent: 'restored draft' } : q(s))
      if (c === 'delete') deletes++
      return ex(c, u, t)
    }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls.click).toBe(0)
    expect(deletes).toBe(0)
  })
  it('a focus handler that routes away from home -> ERR draft, no insert, no click (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN }); const loc = { ...HOME }
    const f = d.ed.focus; d.ed.focus = () => { f(); loc.pathname = `/c/${ID}` }
    expect(await run('j-send', { location: loc, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
  })
  it('a delete handler that focuses a replacement editor -> ERR draft, no insert (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN, draft: S }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    const other = { textContent: 'my notes' }
    d.doc.execCommand = (c: string, u: boolean, t: string) => { const r = ex(c, u, t); if (c === 'delete') d.doc.activeElement = other; return r }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
    expect(other.textContent).toBe('my notes')
  })
  it('the consult chip rendered twice -> SENT, as J-attached accepts it (live smoke)', async () => {
    const d = dom({ send: 'enabled', removes: [OWN[0], OWN[0]] })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('SENT')
    expect(d.calls.click).toBe(1)
  })
  it('editing commands that report false while their edit takes -> SENT (the editor handles the input itself)', async () => {
    const d = dom({ send: 'enabled', removes: OWN, draft: S }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    d.doc.execCommand = (c: string, u: boolean, t: string) => { ex(c, u, t); return false }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('SENT')
    expect(d.ed.textContent).toBe(S); expect(d.calls.click).toBe(1)
  })
  it('a focus handler that moves the selection out of the composer -> ERR draft, nothing inserted (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN }); const f = d.ed.focus
    d.ed.focus = () => { f(); d.doc.getSelection = () => ({ anchorNode: { outside: true }, focusNode: { outside: true }, toString: () => '' }) }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
  })
  it('a selection that reaches outside the composer -> ERR draft, nothing deleted (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN, draft: S }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    let deletes = 0
    d.doc.execCommand = (c: string, u: boolean, t: string) => {
      if (c === 'selectAll') d.doc.getSelection = () => ({ anchorNode: d.ed, focusNode: { outside: true }, toString: () => S })
      if (c === 'delete') deletes++
      return ex(c, u, t)
    }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(deletes).toBe(0); expect(d.ed.textContent).toBe(S)
  })
  it('a selectAll handler that collapses the selection -> ERR draft, the sentence left whole (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN, draft: S }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    let deletes = 0
    d.doc.execCommand = (c: string, u: boolean, t: string) => {
      if (c === 'selectAll') d.doc.getSelection = () => ({ anchorNode: d.ed, focusNode: d.ed, toString: () => '' })
      if (c === 'delete') deletes++
      return ex(c, u, t)
    }
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(deletes).toBe(0); expect(d.ed.textContent).toBe(S)
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
  })
  it('an upload still in progress beside the consult chip -> ERR draft, nothing touched (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN, progress: true })
    expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
    expect(d.calls).toMatchObject({ insert: 0, click: 0 })
  })
  it('a foreign chip that appears while inserting -> ERR draft, no click, nothing further touched (revision 16)', async () => {
    const d = dom({ send: 'enabled', removes: OWN }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    d.doc.execCommand = (c: string, u: boolean, t: string) => { if (c === 'insertText') OWN.push('photo.png'); return ex(c, u, t) }
    try {
      expect(await run('j-send', { location: HOME, document: d.doc })).toBe('ERR draft')
      expect(d.calls.click).toBe(0)
      expect(d.ed.textContent).toBe(S)
    } finally { OWN.pop() }
  })
  it('inserts exactly the fixed sentence', async () => {
    let got = ''
    const d = dom({ send: 'enabled', removes: OWN }); const ex = d.doc.execCommand as (c: string, u: boolean, t: string) => boolean
    d.doc.execCommand = (c: string, u: boolean, t: string) => { got = t; return ex(c, u, t) }
    await run('j-send', { location: HOME, document: d.doc })
    expect(got).toBe(S)
  })
})

describe('J-id', () => {
  it('UORA_ID once the path is /c/<uuid>', async () => {
    expect(await run('j-id', { location: CONV, document: {} })).toBe(`UORA_ID ${ID}`)
  })
  it('NOID on the interim path right after a send (F3), and on the home page with nothing left', async () => {
    const at = (pathname: string) => ({ origin: HOME.origin, pathname })
    expect(await run('j-id', { location: at('/c/local-chatgpt%3A' + ID), document: dom({}).doc })).toBe('NOID')
    expect(await run('j-id', { location: HOME, document: dom({ draft: S }).doc })).toBe('NOID')
  })
  it('HELD while the consult chip is still in the form and no notice may be pressed', async () => {
    expect(await run('j-id', { location: HOME, document: dom({ draft: S, removes: [ME] }).doc })).toBe('HELD')
    expect(await run('j-id', { location: HOME, document: dom({ draft: S, removes: [ME], dialogs: [dialog('')] }).doc })).toBe('HELD')
  })
  it('NOTICE on the usage notice, without pressing it', async () => {
    const n = dialog()
    expect(await run('j-id', { location: HOME, document: dom({ draft: S, removes: [ME], dialogs: [n] }).doc })).toBe('NOTICE')
    expect(n.pressed()).toEqual([])
  })
  it('an id wins over a notice', async () => {
    expect(await run('j-id', { location: CONV, document: dom({ draft: S, removes: [ME], dialogs: [dialog()] }).doc })).toBe('UORA_ID ' + ID)
  })
})

const ME = 'uora-' + TAG + '.txt'
const S = 'Follow the instructions in the attached file.'
// Element.checkVisibility: each of these two is looked at only when its option is asked for.
const visible = (hiddenBy: string) => (o: Record<string, boolean> = {}) => !o[hiddenBy]
// E30's notice: titled "Pro consumes usage faster", with "Adjust effort" and "Got it".
function dialog(body = 'Pro consumes usage faster', buttons = ['Adjust effort', 'Got it'], shown = true, heading?: string | null) {
  const pressed: string[] = []
  const name = (b: string) => b.replace(/ \((disabled|hidden|hidden label|transparent)\)$/, '')
  const bs = buttons.map((b) => ({ textContent: name(b), innerText: b.endsWith(' (hidden label)') ? '' : name(b), disabled: b.endsWith(' (disabled)'),
    checkVisibility: visible(b.endsWith(' (hidden)') ? 'visibilityProperty' : b.endsWith(' (transparent)') ? 'opacityProperty' : ''), getClientRects: () => [{}], click: () => { pressed.push(b) } }))
  return {
    textContent: body + (body ? buttons.join('') : ''), innerText: body, pressed: () => pressed, checkVisibility: visible(''),
    getClientRects: () => (shown ? [{}] : []), getAttribute: () => (heading === null ? 'label title' : null),
    querySelectorAll: (s: string) => { if (s !== 'button') throw new Error('mock: ' + s); return bs },
    querySelector: (s: string) => { if (s !== 'h1, h2') throw new Error('mock: ' + s); return heading === null ? null : { innerText: heading ?? body } },
  }
}

describe('J-press', () => {
  const press = async (o: DomOpts, location = HOME) => {
    const d = dom({ draft: S, removes: [ME], ...o })
    return [await run('j-press', { location, document: d.doc }), (o.dialogs ?? []).flatMap((x) => x.pressed())]
  }
  it('presses "Got it" once on E30\'s dialog, also beside an empty or a hidden dialog', async () => {
    expect(await press({ dialogs: [dialog()] })).toEqual(['PRESSED', ['Got it']])
    expect(await press({ dialogs: [dialog(''), dialog(), dialog('Hidden', ['Got it'], false)] })).toEqual(['PRESSED', ['Got it']])
    expect(await press({ dialogs: [{ ...dialog('Hidden text only'), innerText: '' }, dialog()] })).toEqual(['PRESSED', ['Got it']])
  })
  it.each([
    ['no dialog', { dialogs: [] }],
    ['another text', { dialogs: [dialog('Delete chat?')] }],
    ['two dialogs with text', { dialogs: [dialog(), dialog('Something else', [])] }],
    ['two "Got it" buttons', { dialogs: [dialog(undefined, ['Adjust effort', 'Got it', 'Got it'])] }],
    ['two "Adjust effort" buttons', { dialogs: [dialog(undefined, ['Adjust effort', 'Adjust effort', 'Got it'])] }],
    ['a transparent "Got it" button', { dialogs: [dialog(undefined, ['Adjust effort', 'Got it (transparent)'])] }],
    ['a transparent dialog', { dialogs: [{ ...dialog(), checkVisibility: visible('opacityProperty') }] }],
    ['a disabled "Got it" button', { dialogs: [dialog(undefined, ['Adjust effort', 'Got it (disabled)'])] }],
    ['a hidden "Got it" button', { dialogs: [dialog(undefined, ['Adjust effort', 'Got it (hidden)'])] }],
    ['a "Got it" button whose label is hidden', { dialogs: [dialog(undefined, ['Adjust effort', 'Got it (hidden label)'])] }],
    ['an "Adjust effort" button whose label is hidden', { dialogs: [dialog(undefined, ['Adjust effort (hidden label)', 'Got it'])] }],
    ['a hidden "Adjust effort" button', { dialogs: [dialog(undefined, ['Adjust effort (hidden)', 'Got it'])] }],
    ['the text in a hidden part only', { dialogs: [{ ...dialog(), innerText: 'Delete chat?' }] }],
    ['a dialog with visibility: hidden', { dialogs: [{ ...dialog(), checkVisibility: visible('visibilityProperty') }] }],
    ['no "Adjust effort" button', { dialogs: [dialog('Delete chat? Pro consumes usage faster', ['Got it'])] }],
    ['no "Got it" button', { dialogs: [dialog(undefined, ['Adjust effort'])] }],
    ['no chip', { removes: [], dialogs: [dialog()] }],
    ['a foreign chip', { removes: [ME, 'photo.png'], dialogs: [dialog()] }],
    ['an upload in progress', { progress: true, dialogs: [dialog()] }],
    ['a second editor', { editors: 2, dialogs: [dialog()] }],
    ['a changed sentence', { draft: S + ' And more.', dialogs: [dialog()] }],
    ['a second paragraph', { paras: 2, dialogs: [dialog()] }],
    ['a line break in the sentence', { brk: 'middle' as const, dialogs: [dialog()] }],
  ])('%s -> NOPRESS, nothing pressed', async (_n, o) => {
    expect(await press(o)).toEqual(['NOPRESS', []])
  })
  it('another path or origin presses nothing', async () => {
    expect(await press({ dialogs: [dialog()] }, CONV)).toEqual(['NOPRESS', []])
    expect(await press({ dialogs: [dialog()] }, { origin: 'https://evil.example', pathname: '/' })).toEqual(['ERR origin', []])
  })
})

describe('J-input', () => {
  const PRO = { model: 'Thinking effort / Pro' }
  const FILES: Input[] = [{ id: '_r_o_', aria: 'Take a photo' }, { id: '_r_q_', aria: 'Attach photos or videos' }, { id: '_r_p_', aria: 'Attach photos' }, { id: '_r_n_', aria: 'Attach files' }]
  const input = (o: DomOpts, location = HOME) => run('j-input', { location, document: dom({ ...PRO, inputs: FILES, ...o }).doc })
  it('REF with the id of the one "Attach files" input (F9), by aria-label or by its label element', async () => {
    expect(await input({})).toBe('REF _r_n_')
    expect(await input({ inputs: [{ id: 'x', label: ' Attach files ' }] })).toBe('REF x')
  })
  it.each([
    ['none', []],
    ['two', [{ id: 'a', aria: 'Attach files' }, { id: 'b', aria: 'Attach files' }]],
    ['one outside the form only', [{ id: 'a', aria: 'Attach files', outside: true }]],
    ['an id used twice in the document', [{ id: 'a', aria: 'Attach files' }, { id: 'a', aria: 'Other', outside: true }]],
    ['an id with a quote', [{ id: 'a"]', aria: 'Attach files' }]],
    ['no id', [{ id: '', aria: 'Attach files' }]],
  ])('%s -> NOREF', async (_n, inputs) => {
    expect(await input({ inputs: inputs as Input[] })).toBe('NOREF')
  })
  it('applies J-home\'s rules in one check', async () => {
    expect(await input({ model: 'Thinking effort / Standard' })).toBe('ERR pro')
    expect(await input({ draft: 'my own notes' })).toBe('ERR draft')
    expect(await input({ removes: ['photo.png'] })).toBe('ERR draft')
    expect(await input({ readonly: true })).toBe('ERR not-home')
    expect(await input({}, CONV)).toBe('ERR not-home')
    expect(await input({}, { origin: HOME.origin, pathname: '/auth/login' })).toBe('ERR signed-out')
  })
})

describe('J-facts', () => {
  const facts = async (o: DomOpts) => JSON.parse(await runRaw('j-facts', { location: HOME, document: dom(o).doc }))
  it('counts dialogs with text, chips and the sentence, and names the first dialog', async () => {
    expect(await facts({ draft: S, removes: [ME], dialogs: [dialog(''), { ...dialog('Hidden'), checkVisibility: visible('visibilityProperty') }, dialog()] })).toEqual({ dialogs: 1, chips: 1, sentence: true, title: 'Pro consumes usage faster' })
    expect(await facts({})).toEqual({ dialogs: 0, chips: 0, sentence: false, title: '' })
    expect((await facts({ dialogs: [dialog('x', [], true, null)] })).title).toBe('label title')
  })
  it('cuts the title to 80 characters of the allowed set', async () => {
    const title = (await facts({ dialogs: [dialog('x', [], true, 'A<b>"\n結論😀' + 'z'.repeat(200))] })).title
    expect(title).toBe('Ab' + 'z'.repeat(78))
  })
})

describe('containment hygiene', () => {
  it('no snippet names a hook decision key or an exit code (tests/test-node-hook-containment.sh)', () => {
    for (const n of ['j-home', 'j-input', 'j-attached', 'j-send', 'j-id', 'j-press', 'j-facts', 'j-poll', 'j-get', 'j-archive', 'step']) {
      expect(src(n)).not.toMatch(/\bpermissionDecision\b|\bdecision\b|process\.exit|exitCode/)
    }
  })
})

interface Node { id: string; parent: string | null; children: string[]; message: unknown }
function msg(role: string, ct: string, extra: Record<string, unknown> = {}) {
  return { id: '', author: { role }, content: { content_type: ct, parts: ['x'] }, status: 'finished_successfully', metadata: {}, ...extra }
}
// root(null) <- user(attachment) <- thoughts <- intermediate assistant text <- final assistant text  (E7/E19 shape)
function conv(o: { final?: Record<string, unknown>; attach?: string; extraUser?: boolean; hiddenCtx?: boolean; currentIntermediate?: boolean; followUp?: boolean } = {}) {
  const m: Record<string, Node> = {}
  const add = (id: string, parent: string | null, message: unknown) => { m[id] = { id, parent, children: [], message }; if (parent) m[parent].children.push(id) }
  add('root', null, null)
  let top = 'root'
  if (o.extraUser) { add('u0', top, msg('user', 'text')); add('a0', 'u0', msg('assistant', 'text', { end_turn: true })); top = 'a0' }
  if (o.hiddenCtx) { add('ctx', top, msg('user', 'user_editable_context', { metadata: { is_visually_hidden_from_conversation: true } })); top = 'ctx' }
  add('u1', top, msg('user', 'text', { metadata: { attachments: [{ name: o.attach ?? `uora-${TAG}.txt` }] } }))
  add('t1', 'u1', msg('assistant', 'thoughts'))
  add('a1', 't1', msg('assistant', 'text'))
  add('a2', 'a1', msg('assistant', 'text', { end_turn: true, metadata: { model_slug: 'gpt-6-pro' }, content: { content_type: 'text', parts: ['Verdict: ', 'sound — 結論 😀'] }, ...o.final }))
  // followUp: the chat was continued after the answer; a visible user turn below a2 is current_node
  if (o.followUp) add('u2', 'a2', msg('user', 'text'))
  return { mapping: m, current_node: o.followUp ? 'u2' : o.currentIntermediate ? 'a1' : 'a2' }
}
type Resp = { status: number; body?: unknown; hang?: boolean; throws?: boolean }
function fetchMock(conversation: Resp, extra: { session?: Resp; patch?: Resp } = {}) {
  const log: { url: string; method: string }[] = []
  const f = (url: string, init: { method?: string; signal: AbortSignal }) => {
    log.push({ url, method: init.method ?? 'GET' })
    const r = url === '/api/auth/session' ? (extra.session ?? { status: 200, body: { accessToken: 'tok' } })
      : init.method === 'PATCH' ? (extra.patch ?? { status: 200, body: {} }) : conversation
    if (r.throws) return Promise.reject(new TypeError('Failed to fetch'))
    if (r.hang) return new Promise((_, rej) => init.signal.addEventListener('abort', () => rej(new Error('aborted'))))
    return Promise.resolve({ status: r.status, json: async () => { if (r.body === undefined) throw new SyntaxError('bad json'); return r.body } })
  }
  return { f, log }
}
function getCtx(c: Resp, extra = {}) {
  const fm = fetchMock(c, extra)
  return { fm, ctx: { location: CONV, document: dom({}).doc, fetch: fm.f } }
}

describe('J-poll', () => {
  it('DONE on a finished final turn', async () => {
    expect(await run('j-poll', getCtx({ status: 200, body: conv() }).ctx)).toBe('DONE')
  })
  it('DONE on a terminal but unbound turn (wrong model) — J-get fails it fast', async () => {
    expect(await run('j-poll', getCtx({ status: 200, body: conv({ final: { metadata: { model_slug: 'gpt-6' } } }) }).ctx)).toBe('DONE')
  })
  it('PENDING while only the intermediate assistant text exists', async () => {
    expect(await run('j-poll', getCtx({ status: 200, body: conv({ currentIntermediate: true }) }).ctx)).toBe('PENDING')
  })
  it('PENDING when end_turn is set without a finished status', async () => {
    expect(await run('j-poll', getCtx({ status: 200, body: conv({ final: { status: 'in_progress' } }) }).ctx)).toBe('PENDING')
  })
  it.each([
    [401, 'ERR auth 401'], [403, 'ERR auth 403'], [404, 'ERR gone'], [408, 'ERR timeout'], [429, 'ERR rate 429'],
    [400, 'ERR schema 400'], [422, 'ERR schema 422'], [500, 'ERR server 500'], [503, 'ERR server 503'], [302, 'ERR schema 302'],
  ])('HTTP %i -> %s', async (status, want) => {
    expect(await run('j-poll', getCtx({ status, body: {} }).ctx)).toBe(want)
  })
  it('a 200 with malformed JSON -> ERR schema', async () => {
    expect(await run('j-poll', getCtx({ status: 200 }).ctx)).toBe('ERR schema')
  })
  it('a 200 with missing fields -> ERR schema', async () => {
    expect(await run('j-poll', getCtx({ status: 200, body: { mapping: {} } }).ctx)).toBe('ERR schema')
  })
  it('a 200 whose current message lacks author or content -> ERR schema, not PENDING', async () => {
    expect(await run('j-poll', getCtx({ status: 200, body: { mapping: { a: { message: {} } }, current_node: 'a' } }).ctx)).toBe('ERR schema')
    expect(await run('j-poll', getCtx({ status: 200, body: { mapping: { a: { message: { author: { role: 'assistant' } } } }, current_node: 'a' } }).ctx)).toBe('ERR schema')
    expect(await run('j-poll', getCtx({ status: 200, body: { mapping: { a: { message: { author: {}, content: {} } } }, current_node: 'a' } }).ctx)).toBe('ERR schema')
  })
  it('a hung conversation fetch is aborted at the budget: ERR timeout, which the core treats as PENDING (live r1)', async () => {
    const t0 = Date.now()
    expect(await run('j-poll', getCtx({ status: 200, hang: true }).ctx)).toBe('ERR timeout')
    expect(Date.now() - t0).toBeLessThanOrEqual(12000)
  })
  it('a hung session fetch is given up after 3 s', async () => {
    const t0 = Date.now()
    expect(await run('j-poll', getCtx({ status: 200, body: conv() }, { session: { status: 200, hang: true } }).ctx)).toBe('ERR timeout')
    expect(Date.now() - t0).toBe(3000)
  })
  it.each(['j-poll', 'j-get', 'j-archive'])('%s makes one check and ends inside 12 s when the last request hangs', async (name) => {
    const slow = getCtx({ status: 200, body: conv() }, { patch: { status: 200, hang: true } })
    const t0 = Date.now()
    expect(await run(name, name === 'j-archive' ? slow.ctx : getCtx({ status: 200, hang: true }).ctx)).toBe('ERR timeout')
    expect(Date.now() - t0).toBeLessThanOrEqual(12000)
  })
  it.each(['j-poll', 'j-get', 'j-archive'])('%s -> ERR binding, no fetch, when the tab shows another conversation', async (name) => {
    const g = getCtx({ status: 200, body: conv() })
    expect(await run(name, { ...g.ctx, location: { origin: HOME.origin, pathname: '/c/00000000-1111-4222-8333-000000000000' } })).toBe('ERR binding')
    expect(g.fm.log).toHaveLength(0)
  })
  it('a rejected fetch -> ERR network', async () => {
    expect(await run('j-poll', getCtx({ status: 200, throws: true }).ctx)).toBe('ERR network')
  })
  it('an origin mismatch -> ERR origin, no fetch', async () => {
    const g = getCtx({ status: 200, body: conv() })
    expect(await run('j-poll', { ...g.ctx, location: { origin: 'https://evil.example', pathname: CONV.pathname } })).toBe('ERR origin')
    expect(g.fm.log).toHaveLength(0)
  })
})

// "Pro" is a *-pro model, or a gpt model run at the "ultra" effort ChatGPT's picker labels Pro (E30).
const PRO_ANSWERS: { model_slug: string; thinking_effort?: string }[] = [
  { model_slug: 'gpt-6-pro' }, { model_slug: 'gpt-5.5-pro' }, { model_slug: 'gpt-5-6-pro' }, { model_slug: 'gpt-6.3-astra-wm', thinking_effort: 'ultra' }]
const OTHER_ANSWERS = [
  { model_slug: 'gpt-6.3-astra-wm' }, { model_slug: 'gpt-6.3-astra-wm', thinking_effort: 'max' }, { model_slug: 'research', thinking_effort: 'ultra' },
  { model_slug: 'gpt-6-profile' }, { thinking_effort: 'ultra' }, { model_slug: ['gpt-6-pro'] }]

describe('J-get', () => {
  it('SAVED with the UTF-8 byte count and SHA-256 of exactly the bytes after the newline (CJK + non-BMP)', async () => {
    const g = getCtx({ status: 200, body: conv() })
    const out = await run('j-get', g.ctx)
    const [head, ...rest] = out.split('\n')
    expect(rest).toHaveLength(1)
    const bytes = Buffer.from(rest[0], 'utf8')
    expect(head).toBe(`SAVED ${bytes.length} ${createHash('sha256').update(bytes).digest('hex')}`)
    const obj = JSON.parse(rest[0])
    expect(Object.keys(obj).sort()).toEqual(['assistant_message_id', 'attachment', 'content_type', 'effort', 'end_turn', 'id', 'model', 'role', 'status', 'tag', 'text', 'user_message_id'])
    expect(obj).toMatchObject({ tag: TAG, id: ID, text: 'Verdict: sound — 結論 😀', attachment: `uora-${TAG}.txt`, model: 'gpt-6-pro', effort: '' })
  })
  it.each(PRO_ANSWERS)('SAVED for Pro answer metadata %j', async (metadata) => {
    const g = getCtx({ status: 200, body: conv({ final: { metadata } }) })
    const out = await run('j-get', g.ctx)
    expect(out).toMatch(/^SAVED /)
    const obj = JSON.parse(out.split('\n')[1])
    expect(obj).toMatchObject({ model: metadata.model_slug, effort: metadata.thinking_effort ?? '' })
  })
  it.each(OTHER_ANSWERS)('ERR binding for other answer metadata %j', async (metadata) => {
    const g = getCtx({ status: 200, body: conv({ final: { metadata } }) })
    expect(await run('j-get', g.ctx)).toBe('ERR binding')
  })
  it.each([
    ['an intermediate assistant node', { currentIntermediate: true }, 'ERR binding'],
    ['a wrong attachment ancestry', { attach: 'uora-ffffffffffffffff.txt' }, 'ERR binding'],
    ['a non-Pro model', { final: { metadata: { model_slug: 'gpt-6' } } }, 'ERR binding'],
    ['a final node without end_turn', { final: { end_turn: undefined } }, 'ERR binding'],
    ['an extra visible user turn (continued chat)', { extraUser: true }, 'ERR binding'],
    ['non-string parts', { final: { content: { content_type: 'text', parts: ['a', { x: 1 }] } } }, 'ERR schema'],
  ])('%s -> %s', async (_n, o, want) => {
    const g = getCtx({ status: 200, body: conv(o as never) })
    expect(await run('j-get', g.ctx)).toBe(want)
  })
  it('a hidden user_editable_context node above the user message still binds', async () => {
    expect(await run('j-get', getCtx({ status: 200, body: conv({ hiddenCtx: true }) }).ctx)).toMatch(/^SAVED /)
  })
  it('a throwing crypto.subtle.digest still yields a grammar line', async () => {
    const g = getCtx({ status: 200, body: conv() })
    expect(await run('j-get', { ...g.ctx, crypto: { subtle: { digest: () => { throw new Error('leak me') } } } })).toBe('ERR schema')
  })
})

describe('Pro rule parity', () => {
  it('J-get, J-archive and the parent check agree on every generated model and effort', async () => {
    const sh = readFileSync(path.join(__dirname, '../scripts/lib/ultra-oracle-verdict.sh'), 'utf8')
    const rule = /or \((\(\.model \| test[\s\S]*?\.effort == "ultra"\)) \| not\)/.exec(sh)![1]
    const versions = ['6', '6.3', '5-6', '6.', 'x', '']
    const suffixes = ['', '-pro', '-astra-wm', '-pro-wm', '-profile', '-PRO', '-pro\n', '_pro']
    const answers = ['gpt-', 'xgpt-'].flatMap((p) => versions.flatMap((v) => suffixes.flatMap((s) =>
      ['', 'ultra', 'max'].map((effort) => ({ model: `${p}${v}${s}`, effort })))))
    const parent = JSON.parse(execFileSync('/usr/bin/jq', ['-c', `map((${rule}))`], { input: JSON.stringify(answers), encoding: 'utf8' })) as boolean[]
    const page = async (name: string, a: { model: string; effort: string }) =>
      !(await run(name, getCtx({ status: 200, body: conv({ final: { metadata: { model_slug: a.model, thinking_effort: a.effort } } }) }).ctx)).startsWith('ERR')
    for (const [i, a] of answers.entries()) {
      expect([a, await page('j-get', a), await page('j-archive', a)]).toEqual([a, parent[i], parent[i]])
    }
    expect(new Set(parent)).toEqual(new Set([true, false]))
  })
})

describe('J-archive', () => {
  it('ARCHIVED after a PATCH {is_archived:true}', async () => {
    const g = getCtx({ status: 200, body: conv() })
    expect(await run('j-archive', g.ctx)).toBe('ARCHIVED')
    expect(g.fm.log.filter((c) => c.method === 'PATCH')).toHaveLength(1)
  })
  it.each(PRO_ANSWERS)('ARCHIVED for Pro answer metadata %j', async (metadata) => {
    expect(await run('j-archive', getCtx({ status: 200, body: conv({ final: { metadata } }) }).ctx)).toBe('ARCHIVED')
  })
  it.each(OTHER_ANSWERS)('no PATCH for other answer metadata %j', async (metadata) => {
    const g = getCtx({ status: 200, body: conv({ final: { metadata } }) })
    expect(await run('j-archive', g.ctx)).toBe('ERR binding')
    expect(g.fm.log.filter((c) => c.method === 'PATCH')).toHaveLength(0)
  })
  it('a wrong attachment tag sends no PATCH', async () => {
    const g = getCtx({ status: 200, body: conv({ attach: 'uora-ffffffffffffffff.txt' }) })
    expect(await run('j-archive', g.ctx)).toBe('ERR binding')
    expect(g.fm.log.filter((c) => c.method === 'PATCH')).toHaveLength(0)
  })
  it('a continued existing conversation archives nothing', async () => {
    const g = getCtx({ status: 200, body: conv({ extraUser: true }) })
    expect(await run('j-archive', g.ctx)).toBe('ERR binding')
    expect(g.fm.log.filter((c) => c.method === 'PATCH')).toHaveLength(0)
  })
  it('a chat continued after the answer (a follow-up user turn at current_node) archives nothing', async () => {
    const g = getCtx({ status: 200, body: conv({ followUp: true }) })
    expect(await run('j-archive', g.ctx)).toBe('ERR binding')
    expect(g.fm.log.filter((c) => c.method === 'PATCH')).toHaveLength(0)
  })
  it('a node with no parent field (not an explicit null root) is malformed: no SAVED, no PATCH', async () => {
    const c = conv(); delete (c.mapping.u1 as Partial<Node>).parent
    const g = getCtx({ status: 200, body: c })
    expect(await run('j-archive', g.ctx)).toBe('ERR schema')
    expect(g.fm.log.filter((x) => x.method === 'PATCH')).toHaveLength(0)
    const c2 = conv(); delete (c2.mapping.u1 as Partial<Node>).parent
    const g2 = getCtx({ status: 200, body: c2 })
    expect(await run('j-get', g2.ctx)).toBe('ERR schema')
  })
  it('a non-Pro answer at current_node archives nothing', async () => {
    const g = getCtx({ status: 200, body: conv({ final: { metadata: { model_slug: 'gpt-6' } } }) })
    expect(await run('j-archive', g.ctx)).toBe('ERR binding')
    expect(g.fm.log.filter((c) => c.method === 'PATCH')).toHaveLength(0)
  })
  it('a failed PATCH -> ERR archive <code>', async () => {
    expect(await run('j-archive', getCtx({ status: 200, body: conv() }, { patch: { status: 500 } }).ctx)).toBe('ERR archive 500')
  })
})

describe('shared blocks', () => {
  it.each([
    ['uora fetch helpers', ['j-poll', 'j-get', 'j-archive']],
    ['uora home check', ['j-home', 'j-input']],
    ['uora notice check', ['j-id', 'j-press']],
  ])('%s is byte-identical in %j', (name, files) => {
    const block = (n: string) => { const s = src(n); return s.slice(s.indexOf('// ---- ' + name), s.indexOf('// ---- end ' + name)) }
    expect(block(files[0]).length).toBeGreaterThan(500)
    for (const f of files) expect(block(f)).toBe(block(files[0]))
  })
})

// The r1 fixtures already carry TAG and ID, so the shared run()/getCtx() replay them unchanged.
describe('live fixtures (Task 7)', () => {
  const FX = path.join(__dirname, '../tests/fixtures/ultra-oracle')
  const live = () => JSON.parse(readFileSync(path.join(FX, 'mapping-live.json'), 'utf8'))
  const userId = (j: { mapping: Record<string, { message?: { author?: { role?: string } } }> }) =>
    Object.keys(j.mapping).find((k) => j.mapping[k].message?.author?.role === 'user')!
  it('the full live mapping binds unmodified', async () => {
    expect(await run('j-get', getCtx({ status: 200, body: live() }).ctx)).toMatch(/^SAVED [0-9]+ [0-9a-f]{64}\n\{/)
  })
  it('J-poll reports DONE on the live mapping (thoughts, code and tool nodes above the answer)', async () => {
    expect(await run('j-poll', getCtx({ status: 200, body: live() }).ctx)).toBe('DONE')
  })
  it('the live mapping with an extra visible user turn above the user message -> ERR binding', async () => {
    const j = live(); const uid = userId(j)
    j.mapping.extra = { id: 'extra', parent: j.mapping[uid].parent, children: [uid], message: { author: { role: 'user' }, content: { content_type: 'text', parts: ['old'] }, metadata: {} } }
    j.mapping[uid].parent = 'extra'
    expect(await run('j-get', getCtx({ status: 200, body: j }).ctx)).toBe('ERR binding')
  })
  it('the live mapping with a hidden user_editable_context node inserted still binds', async () => {
    const j = live(); const uid = userId(j)
    j.mapping.ctx = { id: 'ctx', parent: j.mapping[uid].parent, children: [uid], message: { author: { role: 'user' }, content: { content_type: 'user_editable_context' }, metadata: { is_visually_hidden_from_conversation: true } } }
    j.mapping[uid].parent = 'ctx'
    expect(await run('j-get', getCtx({ status: 200, body: j }).ctx)).toMatch(/^SAVED /)
  })
  it('the E7 node carries every field path §5 reads', () => {
    const n = JSON.parse(readFileSync(path.join(FX, 'node-e7.json'), 'utf8'))
    expect(n.message.author.role).toBe('assistant')
    expect(n.message.content.content_type).toBe('text')
    expect(Array.isArray(n.message.content.parts)).toBe(true)
    expect(n.message.status).toBe('finished_successfully')
    expect(n.message.end_turn).toBe(true)
    expect(n.message.metadata.model_slug).toMatch(/^gpt-[0-9]+(\.[0-9]+)*-pro$/)
    expect(typeof n.parent).toBe('string')
  })
})

export { run, dom, GRAMMAR, HOME, CONV, TAG, ID, createHash }
