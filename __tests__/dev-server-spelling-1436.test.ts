/**
 * #1436: NPM run dev starts npm's dev server on a case-insensitive file system, and so does n""pm run dev,
 * but dev-server-block matched the command word only as written.
 */
import { describe, it, expect } from 'vitest'
import * as path from 'node:path'
import { fileURLToPath } from 'node:url'
import { createRequire } from 'node:module'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const { run } = createRequire(import.meta.url)(path.join(root, 'scripts/hooks/pre-bash-dev-server-block.js')) as {
  run: (raw: string) => string | { exitCode: number, stderr: string }
}
const blocks = (command: string) => {
  const out = run(JSON.stringify({ tool_input: { command } }))
  return typeof out === 'object' && out.exitCode === 2 && out.stderr.includes('Dev server must run in tmux')
}

// run() does not classify on win32.
describe.skipIf(process.platform === 'win32')('dev-server-block: spelling of the command word (#1436)', () => {
  it.each([
    'NPM run dev', 'Npm run dev:ssr', 'PNPM dev', 'pNpM run dev', 'Yarn dev', 'YARN run dev', 'Bun dev', 'BUN run dev',
    '/usr/local/bin/NPM run dev', 'env FOO=1 NPM run dev', 'cd app && NPM run dev > log', 'echo $(NPM run dev)', '(Yarn dev)',
    'n""pm run dev', '"npm" run dev', "'yarn' dev", 'n\\pm run dev', '"/usr/local/bin/PNPM" dev', 'npm.cmd run dev',
  ])('blocks %j', c => expect(blocks(c)).toBe(true))

  it.each([
    'NPM run build', 'NPM run dev-docs', 'echo NPM run dev',
    // npm's own words and the script name are case-sensitive.
    'NPM RUN dev', 'npm run DEV', 'Yarn Dev',
    'tmux new-session -d -s dev "NPM run dev"',
    // Another command's argument.
    'npm run build -- --title "NPM run dev"', 'npm test -- -t "uses Yarn dev"', 'NPM test -- Yarn dev',
  ])('allows %j', c => expect(blocks(c)).toBe(false))

  it('gives every letter case of a runner the verdict of its lower case', () => {
    for (const runner of ['npm', 'pnpm', 'yarn', 'bun']) {
      for (const rest of [' run dev', ' dev', ' run dev:ssr; ls', ' run dev-docs', ' run build', ' test -- npm run dev']) {
        const expected = blocks(runner + rest)
        for (let bits = 1; bits < 1 << runner.length; bits++) {
          const recased = [...runner].map((c, i) => (bits >> i & 1 ? c.toUpperCase() : c)).join('')
          expect([recased + rest, blocks(recased + rest)]).toEqual([recased + rest, expected])
        }
      }
    }
  })

  // Known gap: the words after the command are read as written. A fix moves these to the blocked rows.
  it.each(['npm "run" dev', 'npm run "dev"', 'npm run d""ev', 'npm run d\\ev'])('still allows %j', c => expect(blocks(c)).toBe(false))
})
