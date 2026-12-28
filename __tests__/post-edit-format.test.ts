/**
 * post-edit-format.js — which formatter it may run, and where (ADR 0076).
 *
 * The formatter comes from the edited file's checkout, so the hook runs one only
 * inside the project the session was opened in (CLAUDE_PROJECT_DIR), and only one
 * that is already installed: it never downloads a package.
 */
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { spawnSync } from 'node:child_process'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { fileURLToPath } from 'node:url'

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const RUNNER = path.join(REPO_ROOT, 'scripts', 'hooks', 'run-with-flags.js')

// The stand-in formatters are shell scripts.
describe.skipIf(process.platform === 'win32')('post-edit-format', () => {
  let tmp: string
  let calls: string

  const script = (file: string) => {
    fs.mkdirSync(path.dirname(file), { recursive: true })
    fs.writeFileSync(file, `#!/bin/sh\necho "${path.basename(file)} $*" >> "${calls}"\n`, { mode: 0o755 })
  }

  function project(name: string, installed = true): string {
    const dir = path.join(tmp, name)
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true })
    fs.writeFileSync(path.join(dir, 'package.json'), '{}')
    fs.writeFileSync(path.join(dir, '.prettierrc'), '{}')
    fs.writeFileSync(path.join(dir, 'src', 'a.ts'), 'let a\n')
    if (installed) script(path.join(dir, 'node_modules', '.bin', 'prettier'))
    return dir
  }

  /** Edits src/a.ts in `dir` and returns what the stand-in formatters were asked to do. */
  function edit(dir: string, sessionProject?: string): string {
    const env: NodeJS.ProcessEnv = { ...process.env, CLAUDE_PLUGIN_ROOT: REPO_ROOT, PATH: `${path.join(tmp, 'path')}:${process.env.PATH}` }
    for (const name of ['CLAUDE_PROJECT_DIR', 'CLAUDE_PACKAGE_MANAGER', 'ECC_HOOK_PROFILE', 'ECC_DISABLED_HOOKS', 'ECC_DRY_RUN']) delete env[name]
    if (sessionProject !== undefined) env.CLAUDE_PROJECT_DIR = sessionProject
    const input = JSON.stringify({ tool_name: 'Edit', tool_input: { file_path: path.join(dir, 'src', 'a.ts') } })
    const r = spawnSync(process.execPath, [RUNNER, 'post:edit:format', 'scripts/hooks/post-edit-format.js', 'standard,strict'], {
      input, env, encoding: 'utf8', cwd: dir // so a fallback to the hook's own cwd would format the file
    })
    expect(r.status).toBe(0)
    return fs.existsSync(calls) ? fs.readFileSync(calls, 'utf8') : ''
  }

  beforeEach(() => {
    tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'post-edit-format-'))
    calls = path.join(tmp, 'calls')
    script(path.join(tmp, 'path', 'npx'))
  })
  afterEach(() => fs.rmSync(tmp, { recursive: true, force: true }))

  it('runs the installed formatter inside the session project', () => {
    const dir = project('app')
    expect(edit(dir, dir)).toBe(`prettier --write ${path.join(dir, 'src', 'a.ts')}\n`)
  })

  it('runs it when the session project is reached through a symlink', () => {
    const dir = project('app')
    fs.symlinkSync(dir, path.join(tmp, 'link'))
    expect(edit(dir, path.join(tmp, 'link'))).toMatch(/^prettier --write /)
  })

  it('does not run the formatter of a checkout outside the session project', () => {
    expect(edit(project('app-other'), project('app'))).toBe('')
  })

  it('does not run one from a checkout linked into the session project', () => {
    const dir = project('app')
    fs.symlinkSync(project('other'), path.join(dir, 'linked'))
    expect(edit(path.join(dir, 'linked'), dir)).toBe('')
  })

  it('does not format a file in a linked directory that has no project of its own', () => {
    const dir = project('app')
    fs.mkdirSync(path.join(tmp, 'plain', 'src'), { recursive: true })
    fs.writeFileSync(path.join(tmp, 'plain', 'src', 'a.ts'), 'let a\n')
    fs.symlinkSync(path.join(tmp, 'plain'), path.join(dir, 'linked'))
    expect(edit(path.join(dir, 'linked'), dir)).toBe('')
  })

  it('does not run a formatter found above the session project', () => {
    const dir = project('app')
    expect(edit(dir, path.join(dir, 'src'))).toBe('')
  })

  it('runs nothing when the session project is unknown', () => {
    expect(edit(project('app'))).toBe('')
  })

  it('does not fetch a formatter that is not installed', () => {
    const dir = project('app', false)
    expect(edit(dir, dir)).toBe('')
  })
})
