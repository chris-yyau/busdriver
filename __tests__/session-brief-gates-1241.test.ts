/**
 * #1241: the brief injected into every session repeats the gate table of the orchestrator
 * skill, and it had lost a gate without anyone noticing. Both must show the same rows.
 */
import { describe, it, expect } from 'vitest'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

// The table under the gates heading, from its header to the next blank line.
function gateTable(file: string): string {
  const text = readFileSync(join(__dirname, '..', 'skills/orchestrator', file), 'utf8').replaceAll('\r\n', '\n')
  return text.split('\n\n').find((block) => block.startsWith('| Gate |')) ?? ''
}

describe('session brief (#1241)', () => {
  it('shows the same gate table as the orchestrator skill', () => {
    expect(gateTable('SKILL.md')).toContain('git commit')
    expect(gateTable('session-brief.md')).toBe(gateTable('SKILL.md'))
  })
})
