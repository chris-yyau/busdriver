/**
 * #1442: block-no-verify's subcommand search read the rest of the command again for every git word
 * and every candidate, so a long command took minutes and met the 5000 ms deadline. It is linear now.
 */
import { describe, it, expect } from 'vitest'
import { createRequire } from 'node:module'
import { resolve } from 'node:path'

const HOOK = resolve(__dirname, '../scripts/hooks/block-no-verify.js')
const { run } = createRequire(import.meta.url)(HOOK) as { run: (raw: string) => { exitCode: number } }
const NV = '--no' + '-verify'
const exit = (command: string) => run(JSON.stringify({ tool_input: { command } })).exitCode

// Verdicts the old search gave for an option, its value, or a quoted name before the subcommand.
const BLOCKED = [
  `git -x --git-dir=/g -C "a b" commit ${NV}`, `git "-x commit ${NV}"`, 
  `git -c commit push ${NV}`, `git "--am -x commit ${NV}`, `/git -/git ./git push ${NV}`,
  `# git push\ngit commit ${NV}`, `git -x\\\n commit ${NV}`,
]
const ALLOWED = [
  `git -C commit status ${NV}`, `git status commit ${NV}`, `git -x ; commit ${NV}`, `git commitment ${NV}`,
  `# git commit ${NV}`, `git -x | push ${NV}`,
]
// Open gaps in the old search, kept as they were (#1439).
const GAPS = [`git -C "a commit" push ${NV}`, `git -x # commit\n push ${NV}`]

describe('block-no-verify: linear subcommand search (#1442)', () => {
  it.each(BLOCKED)('blocks %j', c => expect(exit(c)).toBe(2))
  it.each(ALLOWED)('allows %j', c => expect(exit(c)).toBe(0))
  it.each(GAPS)('still misses %j', c => expect(exit(c)).toBe(0))

  it.each(['echo "git push" ; ', 'git status commit ', 'echo "$(', '-/git ', '-/git -c commit ', '/git""', '/git""-', 'git # commit ', 'git "-x commit ;" -c '])('stays fast on many %j', unit => {
    const start = Date.now()
    for (const end of ['', 'commitment ; commit', '-c commit status', "-c 'x=;y' commit", `"${' commit'.repeat(12000)}"`]) {
      expect(exit(`echo ${unit.repeat(12000)}${end}`)).toBe(0)
    }
    expect(Date.now() - start).toBeLessThan(4000)
  }, 40000)
})
