/**
 * #1437: a hook killed at its timeout lets the command through, so run() and the stdin path stop
 * the check at a 5000 ms vm deadline and block, as dev-server-block does (#1339).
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
// The search is linear (#1442), so no input is slow by itself: a stub hangs the check instead.
// The search calls reverse() for a git word with an option and a subcommand name after it.
const SLOW = 'git -x status commit'
const HANG = ['--import', 'data:text/javascript,Array.prototype.reverse=()=>{for(;;);}']

describe('block-no-verify: a check past its deadline blocks (#1437)', () => {
  it('run() blocks a command it cannot classify within 5000 ms', () => {
    const script = `const r = require(${JSON.stringify(HOOK)}).run(${JSON.stringify(payload(SLOW))}); console.log(JSON.stringify([r.exitCode, r.stderr]))`
    const r = spawnSync(process.execPath, [...HANG, '-e', script], { encoding: 'utf8', timeout: 30000 })
    expect(JSON.parse(r.stdout)).toEqual([2, REASON])
    expect(run(payload(SLOW)).exitCode).toBe(0)
  }, 40000)

  it('the direct stdin path blocks it too', () => {
    const r = spawnSync(process.execPath, [...HANG, HOOK], { input: payload(SLOW), encoding: 'utf8', timeout: 30000 })
    expect([r.status, r.stderr.trim()]).toEqual([2, REASON])
  }, 40000)

  it.each([
    [`git commit --no-verify`, 2], ['git -c core.hooksPath=/x commit', 2], ['git status', 0],
    ['git status && git commit -m x', 0], [`git status && git commit --no-verify`, 2],
  ])('decides %j as before', (c, want) => expect(run(payload(c)).exitCode).toBe(want))
})
