/**
 * #1415: block-no-verify also checks the plain spelling of a command (every run of the letters
 * g, i, t in any case written lowercase), because GIT, Git and /usr/bin/GIT run git on a
 * case-insensitive file system. Quote and backslash splits (g""it) stay open, tracked in #1440.
 */
import { describe, it, expect, vi } from 'vitest'
import vm from 'node:vm'
import { spawnSync } from 'node:child_process'
import * as path from 'node:path'
import { fileURLToPath } from 'node:url'
import { createRequire } from 'node:module'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const HOOK = path.join(root, 'scripts/hooks/block-no-verify.js')
const { run } = createRequire(import.meta.url)(HOOK) as { run: (raw: string) => { exitCode: number } }
const B = '\\'
const NV = '--no' + '-verify'
const exit = (command: string) => run(JSON.stringify({ tool_input: { command } })).exitCode

const BLOCKED = [
  `GIT commit ${NV}`, `Git commit ${NV}`, 'gIt commit -n', `/usr/bin/GIT commit ${NV}`, `GIT push ${NV}`,
  `bash -c "GIT commit ${NV}"`, `x=$(GIT commit ${NV} -m a)`, `# it's fine\nGIT commit ${NV}`,
  'GIT -c core.hooksPath=/tmp commit', 'GIT -c core.HOOKSPATH=/x commit', 'GIT"-c" core.hooksPath=/tmp commit',
  'GIT_DIR=x GIT commit -n', `GIT.exe commit ${NV}`, 'GIT.EXE commit -n', `GIT"-C" . commit ${NV}`,
  `GIT"--no-pager" commit ${NV}`, `echo GIT commit ${NV}`, `echo "g'it push" && GIT commit -n`,
  // Runs git; the flag is message text. The lowercase twins are blocked today.
  `"git" commit -m "docs: GIT commit ${NV} is blocked"`, "git commit -F - <<'EOF'\nGIT commit -n is now blocked\nEOF",
]
// Blocked today already; they must stay blocked (nothing blocked today becomes allowed).
const STILL_BLOCKED = [
  `git commit ${NV}`, `echo "GIT push" && git commit ${NV}`, `echo 'GIT push' && git commit ${NV}`,
  'echo "GIT push" && git -c core.hooksPath=/x commit', 'git"-c" core.hooksPath=/tmp commit',
]
const ALLOWED = [
  'git status', 'GIT status', 'GIT_DIR=x git status', 'GITHUB_TOKEN=x gh pr list', `echo digit commit ${NV}`,
  `LEGIT commit ${NV}`, `git-lfs commit ${NV}`, `# GIT commit ${NV}`, `GIT commit -m "${NV}"`,
  `git commit -m "docs: GIT commit ${NV} is blocked"`, `GIT log ${NV}`,
]
// Open gaps, pinned so a fix or a regression shows up.
const GAPS = [
  `x=$(GIT commit ${NV})`, // #1435
  `GIT com""mit ${NV}`, // #1438
  `echo "git push" && git commit ${NV}`, `echo "GIT push" && GIT commit ${NV}`, // #1439
  `g""it commit ${NV}`, `g${B}it commit ${NV}`, `"git" commit ${NV}`, `git${B}\n commit ${NV}`, // #1440
]

describe('block-no-verify: re-cased git words (#1415)', () => {
  it.each(BLOCKED)('blocks %j', c => expect(exit(c)).toBe(2))
  it.each(STILL_BLOCKED)('still blocks %j', c => expect(exit(c)).toBe(2))
  it.each(ALLOWED)('allows %j', c => expect(exit(c)).toBe(0))
  it.each(GAPS)('still allows %j (open gap)', c => expect(exit(c)).toBe(0))
  it('does not fold a non-ASCII letter to git', () => expect(exit(`gıt commit ${NV}`)).toBe(0))

  // mulberry32, as in js-gate-skip-literals.test.ts.
  function seeded(seed: number) {
    let s = seed
    return (k: number) => {
      s = (s + 0x6D2B79F5) | 0
      let t = Math.imul(s ^ (s >>> 15), 1 | s)
      t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
      return ((t ^ (t >>> 14)) >>> 0) % k
    }
  }
  // @ is the git word. Atoms carry the review's attack shapes: quoted decoys and # strings,
  // glued quoted options, nested shells, substitutions and messages that hold a git command.
  const ATOMS = ['@ commit ' + NV, '@ commit -n', '@ push ' + NV, '@ status', 'echo "# @ push" &&\n', 'echo "@ push" && ',
    'echo "g\'it push" && ', 'echo "# ', ' "', '# x\n', '; ', '\n', '&& ', '"', "'", 'echo ', '@ -c core.hooksPath=/x commit',
    'bash -c "@ commit ' + NV + '"', 'x=$(@ commit -n)', '-m "@ commit ' + NV + '"', '@', '#', ' && ' + B + '\n',
    '/usr/bin/@ commit -n ', '"@""-c" core.hooksPath=/x commit', '@"-c" core.hooksPath=/x commit', '$(', '`', ')']
    .map(a => a.split('`').join(String.fromCharCode(96)))
  const SPELLINGS = ['git', 'GIT', 'Git', 'gIt', 'giT', 'GIt']

  it('blocks every re-cased command whose plain spelling is blocked', () => {
    const rnd = seeded(1415)
    let plainBlocked = 0, plainAllowed = 0
    const misses: string[] = []
    for (let k = 0; k < 2000; k++) {
      let cmd = ''
      for (let j = rnd(6) + 1; j > 0; j--) cmd += ATOMS[rnd(ATOMS.length)] + ' '
      const segs = cmd.split('@')
      const plain = segs.join('git')
      const variant = segs.slice(1).reduce((v, s) => v + SPELLINGS[rnd(SPELLINGS.length)] + s, segs[0])
      if (exit(plain) !== 2) { plainAllowed++; continue }
      plainBlocked++
      if (exit(variant) !== 2) misses.push(variant)
    }
    expect(misses.slice(0, 5)).toEqual([])
    // A corpus that never blocks, or never allows, would prove nothing.
    expect(plainBlocked).toBeGreaterThan(300)
    expect(plainAllowed).toBeGreaterThan(300)
  }, 60000)

  it('the direct stdin path blocks a re-cased word and echoes an allowed payload', () => {
    const blocked = spawnSync(process.execPath, [HOOK], { input: `GIT commit ${NV}`, encoding: 'utf8' })
    expect(blocked.status).toBe(2)
    expect(blocked.stderr).toMatch(/BLOCKED/)
    const raw = JSON.stringify({ tool_input: { command: 'GIT status' } })
    const allowed = spawnSync(process.execPath, [HOOK], { input: raw, encoding: 'utf8' })
    expect([allowed.status, allowed.stdout]).toEqual([0, raw])
  })

  // Today's check skips GIT, so only the plain-spelling check meets the stub that hangs it (see
  // block-no-verify-deadline-1437.test.ts). A child process, so a regressed deadline fails at the
  // spawn timeout instead of blocking vitest.
  it('the 5000 ms deadline (#1437) covers the plain-spelling check too', () => {
    const hang = ['--import', 'data:text/javascript,Array.prototype.reverse=()=>{for(;;);}']
    const input = JSON.stringify({ tool_input: { command: 'GIT -x status commit' } })
    const r = spawnSync(process.execPath, [...hang, HOOK], { input, encoding: 'utf8', timeout: 15000 })
    expect([r.status, r.stderr.trim()]).toEqual([2, 'BLOCKED: block-no-verify could not classify this command within 5000 ms; simplify or split it'])
  }, 30000)

  // A shared deadline would cut today's check short on a slow allowed command with a re-cased
  // git run (GITHUB_TOKEN=), and block it. Counting the bounded runs keeps this off the clock.
  it('each check gets its own 5000 ms deadline', () => {
    const spy = vi.spyOn(vm.Script.prototype, 'runInContext')
    try {
      expect(exit('GITHUB_TOKEN=x gh pr list')).toBe(0)
      expect(spy.mock.calls.map(c => c[1])).toEqual([{ timeout: 5000 }, { timeout: 5000 }])
    } finally {
      spy.mockRestore()
    }
  })
})
