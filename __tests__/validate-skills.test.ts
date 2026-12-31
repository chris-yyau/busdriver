import { describe, it, expect, afterAll } from 'vitest';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, copyFileSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Claude Code replaces a bare $0, $1, … in a SKILL.md with the skill's arguments.
const root = mkdtempSync(join(tmpdir(), 'validate-skills-'));
afterAll(() => rmSync(root, { recursive: true, force: true }));
mkdirSync(join(root, 'scripts', 'ci'), { recursive: true });
mkdirSync(join(root, 'skills', 'demo'), { recursive: true });
const script = join(root, 'scripts', 'ci', 'validate-skills.js');
copyFileSync(join(__dirname, '..', 'scripts', 'ci', 'validate-skills.js'), script);

function validate(body: string) {
  writeFileSync(join(root, 'skills', 'demo', 'SKILL.md'), '---\nname: demo\ndescription: d\n---\n' + body + '\n');
  return spawnSync(process.execPath, [script], { encoding: 'utf8' });
}

describe('validate-skills: bare $N', () => {
  it.each(["awk '{print $1}'", 'v=$0', 'rm "$2.err"', 'cost $12'])('refuses %s', body => {
    const r = validate('text\n' + body);
    expect(r.status).toBe(1);
    expect(r.stderr).toContain('demo/SKILL.md:6 - bare $N');
  });

  it.each(["awk '{print $(1)}'", 'rm "${2}.err"', 'literal \\$1', '$1x', '$ARGUMENTS'])('accepts %s', body => {
    expect(validate(body).status).toBe(0);
  });
});
