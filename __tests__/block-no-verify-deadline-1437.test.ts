/**
 * #1437: block-no-verify's subcommand search is superlinear in repeated git words, and a hook
 * killed at its timeout lets the command through. run() and the stdin path now stop the check at
 * a 5000 ms vm deadline and block, as dev-server-block does (#1339).
 */
import { describe, it, expect } from 'vitest'
import { spawnSync } from 'node:child_process'
import * as path from 'node:path'
import { fileURLToPath } from 'node:url'
import { createRequire } from 'node:module'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const HOOK = path.join(root, 'scripts/hooks/block-no-verify.js')
const { run } = createRequire(import.meta.url)(HOOK) as { run: (raw: string) => { exitCode: number, stderr?: string } }
const NV = '--no' + '-verify'
const payload = (command: string) => JSON.stringify({ tool_input: { command } })
const REASON = 'BLOCKED: block-no-verify could not classify this command within 5000 ms; simplify or split it'
// Takes minutes without the deadline: every git word searches and tokenizes the rest.
const SLOW = 'git status commit '.repeat(3000)

describe('block-no-verify: a check past its deadline blocks (#1437)', () => {
  it('run() blocks a command it cannot classify within 5000 ms', () => {
    const t = Date.now()
    const r = run(payload(SLOW))
    expect([r.exitCode, r.stderr]).toEqual([2, REASON])
    expect(Date.now() - t).toBeLessThan(15000)
  }, 30000)

  it('the direct stdin path blocks it too', () => {
    const r = spawnSync(process.execPath, [HOOK], { input: payload(SLOW), encoding: 'utf8', timeout: 30000 })
    expect([r.status, r.stderr.trim()]).toEqual([2, REASON])
  }, 40000)

  it.each([
    [`git commit --no-verify`, 2], ['git -c core.hooksPath=/x commit', 2], ['git status', 0],
    ['git status && git commit -m x', 0], [`git status && git commit --no-verify`, 2],
  ])('decides %j as before', (c, want) => expect(run(payload(c)).exitCode).toBe(want))
})
