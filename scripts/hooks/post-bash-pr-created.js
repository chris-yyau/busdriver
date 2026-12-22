#!/usr/bin/env node
/**
 * PostToolUse hook: after `gh pr create` succeeds, instruct Claude
 * to invoke pr-grind and clear any stale pr-grind-clean marker.
 *
 * Output protocol:
 *   - Emits the instruction as PostToolUse hookSpecificOutput.additionalContext
 *     (the only channel a PostToolUse hook has to reach Claude, #1335)
 *   - Removes stale .claude/pr-grind-clean.local (new PR invalidates old marker)
 */

'use strict';

const fs = require('fs');
const path = require('path');

// #1335: Claude Code sends the Bash result as tool_response {stdout, stderr}; tool_output is
// the legacy shape. Only stdout names a created PR: gh prints an existing PR's URL on stderr
// ("a pull request ... already exists"). Each field is matched on its own, so a URL can never
// be assembled across two fields.
// Only the first response container present is read (the canonical tool_response wins over a
// legacy copy), and within it stdout wins over output, even when empty. Each text is
// [text, merged]: a string container and the legacy output can merge stdout with stderr.
const texts = c => (typeof c === 'string' ? [[c, true]]
  : c && typeof c === 'object' ? (typeof c.stdout === 'string' ? [[c.stdout, false]] : typeof c.output === 'string' ? [[c.output, true]] : [])
  : []);

// gh pr create prints the new PR's URL on stdout, but stdout text cannot say which command of a
// compound line printed a URL, so the hook names no PR as created: it lists what was printed and
// leaves the attribution to Claude. The merge gate binds pr-grind-clean.local to one PR number and
// its reviewed head, so a misread URL here cannot authorize merging another PR.
const printedPrUrls = input => [...new Set([[input.tool_response, input.toolResponse, input.tool_output, input.toolOutput].find(c => c != null)]
  // Only in a merged text can gh's own "a pull request for branch ... already exists:" error
  // appear; there it is cut out together with the existing PR's URL it names.
  .flatMap(texts)
  .map(([t, merged]) => (merged ? t.replace(/^a pull request for branch [^\n]* already exists:?\s*https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/pull\/\d+/gim, '') : t))
  .flatMap(t => t.match(/https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/pull\/\d+/g) || []))];

/**
 * Core logic — called by run-with-flags.js via direct require().
 *
 * @param {string} rawInput - Raw JSON from stdin (PostToolUse hook data)
 * @returns {string|object} Modified output or pass-through
 */
function run(rawInput) {
  try {
    const input = JSON.parse(rawInput);
    const cmd = String(input.tool_input?.command || '');

    // new is gh's alias of create (#1544). A text match, not a parse, for both names: this is a
    // reminder. A split spelling (cr"eate", n"ew") gets none; the PR and merge gates read those.
    // A match in a comment or a quoted argument is harmless: the text below says to grind no PR
    // this command did not create.
    if (!/\bgh\s+pr\s+(?:create|new)\b/.test(cmd)) {
      return rawInput;
    }

    const prUrls = printedPrUrls(input);

    if (prUrls.length === 0) {
      return rawInput;
    }

    const prNums = prUrls.map(u => u.replace(/.+\/pull\/(\d+)/, '$1'));

    try {
      const stateDir = process.env.BUSDRIVER_STATE_DIR || '.claude';
      const stateDirPath = path.resolve(stateDir);
      if (fs.existsSync(stateDirPath)) {
        // Invalidate any stale pr-grind-clean marker from a previous PR. Nothing is written: the old
        // pr-pending-grind.local write is gone (#1335), since stdout cannot say which printed PR this
        // command created and no gate reads that file (pr-grind's completion only removes it).
        fs.rmSync(path.join(stateDirPath, 'pr-grind-clean.local'), { force: true });
      }
    } catch {
      // Non-fatal — marker write failure shouldn't break the hook
    }

    const instruction = [
      '─── PR Grind Required ───',
      `gh pr create ran and printed: ${prUrls.join(' ')}`,
      '',
      'For each PR this command created, you MUST now invoke `busdriver:pr-grind` (or `/pr-grind`).',
      'Grind no PR this command did not create (one another command printed, or one whose create failed).',
      'It will grind reviewer feedback and merge when clean (default behavior),',
      'or stop at "Ready for Shipping" in repos that opted in (ADR 0054).',
      'Do NOT run `gh pr merge` separately — pr-grind owns the merge.',
      '',
      'Do NOT enable GitHub auto-merge or give compound "grind then merge" instructions.',
      'Use `busdriver:pr-grind --no-merge` if you want to stop at "Ready for merge".',
      'If pr-grind prints "Ready for Shipping", stop: do not merge, do not re-run with',
      '`--no-merge`, and never post an `@cursor` comment yourself; pr-grind posts the',
      'Shipping kick when the PR is eligible (never under `--no-merge`).',
      '─────────────────────────'
    ].join('\n');

    return {
      stdout: JSON.stringify({
        hookSpecificOutput: { hookEventName: 'PostToolUse', additionalContext: instruction }
      }),
      stderr: `[Hook] gh pr create printed PR #${prNums.join(', #')} — pr-grind required before merge\n`
    };
  } catch {
    return rawInput;
  }
}

// ── stdin entry point (backwards-compatible) ────────────────────
if (require.main === module) {
  const MAX_STDIN = 1024 * 1024;
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', chunk => {
    if (raw.length < MAX_STDIN) {
      const remaining = MAX_STDIN - raw.length;
      raw += chunk.substring(0, remaining);
    }
  });

  process.stdin.on('end', () => {
    const result = run(raw);
    if (typeof result === 'string') {
      process.stdout.write(result);
    } else if (result && typeof result === 'object') {
      if (result.stderr) {
        process.stderr.write(result.stderr);
      }
      process.stdout.write(result.stdout || raw);
    }
  });
}

module.exports = { run };
