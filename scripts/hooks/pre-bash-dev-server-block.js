#!/usr/bin/env node
'use strict';

const MAX_STDIN = 1024 * 1024;
const path = require('path');
const vm = require('vm');
const { splitShellSegments } = require('../lib/shell-split');
const {
  extractCommandSubstitutions,
  extractSubshellGroups
} = require('../lib/shell-substitution');

const DEV_COMMAND_WORDS = new Set([
  'npm',
  'pnpm',
  'yarn',
  'bun',
  'npx',
  'tmux'
]);
const SKIPPABLE_PREFIX_WORDS = new Set(['env', 'command', 'builtin', 'exec', 'noglob', 'sudo', 'nohup']);
const PREFIX_OPTION_VALUE_WORDS = {
  env: new Set(['-u', '-C', '-S', '--unset', '--chdir', '--split-string']),
  sudo: new Set([
    '-u',
    '-g',
    '-h',
    '-p',
    '-r',
    '-t',
    '-C',
    '--user',
    '--group',
    '--host',
    '--prompt',
    '--role',
    '--type',
    '--close-from'
  ])
};

function readToken(input, startIndex) {
  let index = startIndex;
  while (index < input.length && /\s/.test(input[index])) index += 1;
  if (index >= input.length) return null;

  let token = '';
  let quote = null;

  while (index < input.length) {
    const ch = input[index];

    if (quote) {
      if (ch === quote) {
        quote = null;
        index += 1;
        continue;
      }

      if (ch === '\\' && quote === '"' && index + 1 < input.length) {
        token += input[index + 1];
        index += 2;
        continue;
      }

      token += ch;
      index += 1;
      continue;
    }

    if (ch === '"' || ch === "'") {
      quote = ch;
      index += 1;
      continue;
    }

    if (/\s/.test(ch)) break;

    if (ch === '\\' && index + 1 < input.length) {
      token += input[index + 1];
      index += 2;
      continue;
    }

    token += ch;
    index += 1;
  }

  return { token, end: index };
}

function shouldSkipOptionValue(wrapper, optionToken) {
  if (!wrapper || !optionToken || optionToken.includes('=')) return false;
  const optionSet = PREFIX_OPTION_VALUE_WORDS[wrapper];
  return Boolean(optionSet && optionSet.has(optionToken));
}

function isOptionToken(token) {
  return token.startsWith('-') && token.length > 1;
}

function normalizeCommandWord(token) {
  if (!token) return '';
  const base = path.basename(token).toLowerCase();
  return base.replace(/\.(cmd|exe|bat)$/i, '');
}

// { word, end }: the command word as normalizeCommandWord spells it, and where it ends; or null.
function getLeadingCommandWord(segment) {
  let index = 0;
  let activeWrapper = null;
  let skipNextValue = false;

  while (index < segment.length) {
    const parsed = readToken(segment, index);
    if (!parsed) return null;
    index = parsed.end;

    const token = parsed.token;
    if (!token) continue;

    if (skipNextValue) {
      skipNextValue = false;
      continue;
    }

    if (token === '--') {
      activeWrapper = null;
      continue;
    }

    if (token === '{' || token === '}') continue;

    if (/^[A-Za-z_][A-Za-z0-9_]*=.*/.test(token)) continue;

    const normalizedToken = normalizeCommandWord(token);

    if (SKIPPABLE_PREFIX_WORDS.has(normalizedToken)) {
      activeWrapper = normalizedToken;
      continue;
    }

    if (activeWrapper && isOptionToken(token)) {
      if (shouldSkipOptionValue(activeWrapper, token)) {
        skipNextValue = true;
      }
      continue;
    }

    return { word: normalizedToken, end: index };
  }

  return null;
}

const TMUX_LAUNCHER = /^\s*tmux\s+(new|new-session|new-window|split-window)\b/;
// Trailing (?![\w-]) rather than \b: \b treats a hyphen as a word boundary, so
// `dev\b` matches the `dev` prefix of distinct scripts like `dev-setup` /
// `dev-docs` / `dev-build` and wrongly blocks them. The lookahead still matches
// the dev server (`dev`, `dev;`, `dev:ssr`, ...) but not a `dev-<suffix>` script.
// sanitized-node.sh skips this hook when the payload holds no 'dev' in any case (#1314): an
// alternative without 'dev' needs its _need row changed too.
const DEV_PATTERN = /\b(npm\s+run\s+dev|pnpm(?:\s+run)?\s+dev|yarn(?:\s+run)?\s+dev|bun(?:\s+run)?\s+dev)(?![\w-])/;

/**
 * Collect every command-line segment we should evaluate. Returns the top-level
 * segments first, then segments harvested from `$(...)` / backtick command
 * substitutions and plain `(...)` subshell groups, recursively.
 *
 * Without this expansion the leading-command and dev-pattern check below only
 * sees the outermost command, so wrappers like `$(npm run dev)` and
 * `(npm run dev)` (which still spawn a dev server) sneak past.
 */
function collectCheckSegments(cmd) {
  const segments = [...splitShellSegments(cmd)];
  const queue = [cmd];
  const seen = new Set();

  while (queue.length) {
    const current = queue.shift();
    if (seen.has(current)) continue;
    seen.add(current);

    for (const body of extractCommandSubstitutions(current)) {
      for (const seg of splitShellSegments(body)) segments.push(seg);
      queue.push(body);
    }
    for (const body of extractSubshellGroups(current)) {
      for (const seg of splitShellSegments(body)) segments.push(seg);
      queue.push(body);
    }
  }

  return segments;
}

function isBlockedDevSegment(segment) {
  const lead = getLeadingCommandWord(segment);
  if (!lead || !DEV_COMMAND_WORDS.has(lead.word) || TMUX_LAUNCHER.test(segment)) return false;
  // The second test is for a command word that only runs a runner, such as NPM on a case-insensitive
  // file system or n""pm (#1436). The arguments stay as written.
  return DEV_PATTERN.test(segment) || DEV_PATTERN.test(lead.word + segment.slice(lead.end));
}

const BLOCK_MESSAGE = [
  '[Hook] BLOCKED: Dev server must run in tmux for log access',
  '[Hook] Use: tmux new-session -d -s dev "npm run dev"',
  '[Hook] Then: tmux attach -t dev'
].join('\n');

// Nested substitutions make the parse super-linear, and in-process there is no spawnSync
// timeout to stop it; a vm timeout interrupts even synchronous code, so a pathological
// command blocks instead of wedging the hook (#1339).
const PARSE_TIMEOUT_MS = 5000;
const PARSE_CONTEXT = vm.createContext({ collectCheckSegments, isBlockedDevSegment });
const PARSE_SCRIPT = new vm.Script('collectCheckSegments(cmd).some(isBlockedDevSegment)');
const TIMEOUT_MESSAGE = '[Hook] BLOCKED: dev-server-block could not classify this command within '
  + PARSE_TIMEOUT_MS + ' ms; simplify or split it';
const PARSE_ERROR_MESSAGE = '[Hook] BLOCKED: dev-server-block could not classify this command: its parse failed; simplify or split it';

// true: a dev-server launch; false: none; 'timeout' or 'error': undecided (the parse ran past the
// deadline, or failed, e.g. a stack overflow on deep nesting). The caller blocks an undecided command.
function classifyWithinDeadline(cmd) {
  PARSE_CONTEXT.cmd = cmd;
  try {
    return PARSE_SCRIPT.runInContext(PARSE_CONTEXT, { timeout: PARSE_TIMEOUT_MS }) === true;
  } catch (err) {
    return err && err.code === 'ERR_SCRIPT_EXECUTION_TIMEOUT' ? 'timeout' : 'error';
  } finally {
    PARSE_CONTEXT.cmd = '';
  }
}

// Exported so run-with-flags runs it in-process instead of spawning a second node on every Bash call (#1339).
function run(rawInput) {
  // The same bound the CLI's stdin reader applies, so both entry points decide on the same text.
  const raw = String(rawInput).substring(0, MAX_STDIN);
  try {
    const input = JSON.parse(raw);
    const cmd = String(input.tool_input?.command || '');

    if (process.platform !== 'win32') {
      const verdict = classifyWithinDeadline(cmd);
      if (verdict === 'timeout') return { exitCode: 2, stderr: TIMEOUT_MESSAGE };
      if (verdict === 'error') return { exitCode: 2, stderr: PARSE_ERROR_MESSAGE };
      if (verdict) return { exitCode: 2, stderr: BLOCK_MESSAGE };
    }
  } catch {
    // ignore parse errors and pass through
  }

  return raw;
}

module.exports = { run };

if (require.main === module) {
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
      return;
    }
    console.error(result.stderr);
    process.exit(result.exitCode);
  });
}
