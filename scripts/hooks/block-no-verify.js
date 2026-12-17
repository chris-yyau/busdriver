#!/usr/bin/env node
/**
 * PreToolUse Hook: Block --no-verify flag
 *
 * Blocks git hook-bypass flags (--no-verify, -c / --config-env core.hooksPath=) to protect
 * pre-commit, commit-msg, and pre-push hooks from being skipped by AI agents.
 *
 * Replaces the previous npx-based invocation that failed in pnpm-only projects
 * (EBADDEVENGINES) and could not be disabled via ECC_DISABLED_HOOKS.
 *
 * Exit codes:
 *   0 = allow (not a git command or no bypass flags)
 *   2 = block (bypass flag detected)
 */

'use strict';

const vm = require('vm');

const MAX_STDIN = 1024 * 1024;
let raw = '';

/**
 * Git commands that support the --no-verify flag.
 */
const GIT_COMMANDS_WITH_NO_VERIFY = [
  'commit',
  'push',
  'merge',
  'cherry-pick',
  'rebase',
  'am',
];
// One of them as a whole word.
const SUBCOMMAND = new RegExp(`(?<=\\s)(?:${GIT_COMMANDS_WITH_NO_VERIFY.join('|')})(?=[\\s;&#|>)\\]}"']|$)`, 'g');

const SPACES = /(?:\s|\\\n)*/y;

/**
 * Characters that can appear immediately before 'git' in a command string.
 */
const VALID_BEFORE_GIT = ' \t\n\r;&|$`(<{!"\']/.~\\';

// Git config section and variable names are case-insensitive
// (subsection names are case-sensitive but core.hooksPath has none),
// so we normalize the candidate token to lowercase before matching.
// See https://git-scm.com/docs/git-config — "The variable names are
// case-insensitive."
const GIT_CONFIG_KEY_PREFIX = 'core.hookspath=';

// Git global options whose value is the next word. Keep in step with
// _GIT_VALUE_OPTS in hooks/gate-scripts/lib/gitcmd_detect.py (#1173).
const GIT_VALUE_OPTS = new Set(['-c', '-C', '--work-tree', '--git-dir', '--namespace',
  '--super-prefix', '--config-env', '--attr-source', '--shallow-file']);
const LONGEST_VALUE_OPT = Math.max(...Array.from(GIT_VALUE_OPTS, option => option.length));

const COMMIT_OPTIONS_WITH_VALUE = new Set([
  '-m',
  '--message',
  '-F',
  '--file',
  '-C',
  '--reuse-message',
  '-c',
  '--reedit-message',
  '--author',
  '--date',
  '--template',
  '--fixup',
  '--squash',
  '--pathspec-from-file',
]);

const COMMIT_OPTIONS_WITH_INLINE_VALUE = [
  '--message=',
  '--file=',
  '--reuse-message=',
  '--reedit-message=',
  '--author=',
  '--date=',
  '--template=',
  '--fixup=',
  '--squash=',
  '--pathspec-from-file=',
];

// Short options that take a value. When seen as part of a combined
// short-option token (e.g. -tn), git's parser treats the rest of the
// token as the option's value (template path 'n' here), so the scanner
// must stop at this character — anything after it is the inline value,
// not another flag.
const COMMIT_SHORT_OPTIONS_WITH_VALUE = new Set(['m', 'F', 'C', 'c', 't']);

// The escaped char joins the word; backslash-newline is a line continuation
// the shell drops, backslash included (#1173). Returns [value, tokenStart].
function takeEscaped(char, value, tokenStart, i) {
  if (char !== '\n') return [value + char, tokenStart === null ? i - 1 : tokenStart];
  return [value, value === '' && tokenStart === i - 1 ? null : tokenStart];
}

function tokenizeShellWords(input, start = 0, end = input.length) {
  const tokens = [];
  let value = '';
  let tokenStart = null;
  let quote = null;
  let escaped = false;

  function beginToken(index) {
    if (tokenStart === null) {
      tokenStart = index;
    }
  }

  function pushToken(index) {
    if (tokenStart === null) {
      return;
    }

    tokens.push({
      value,
      start: tokenStart,
      end: index,
    });
    value = '';
    tokenStart = null;
  }

  for (let i = start; i < end; i++) {
    const char = input.charAt(i);

    if (escaped) {
      escaped = false;
      [value, tokenStart] = takeEscaped(char, value, tokenStart, i);
      continue;
    }

    if (quote) {
      if (char === quote) {
        quote = null;
        continue;
      }

      if (quote === '"' && char === '\\') {
        beginToken(i);
        escaped = true;
        continue;
      }

      beginToken(i);
      value += char;
      continue;
    }

    if (char === '"' || char === "'") {
      beginToken(i);
      quote = char;
      continue;
    }

    if (char === '\\') {
      beginToken(i);
      escaped = true;
      continue;
    }

    if (/\s/.test(char)) {
      pushToken(i);
      continue;
    }

    beginToken(i);
    value += char;
  }

  if (escaped) {
    value += '\\';
  }
  pushToken(end);

  return tokens;
}

function findCommandSegmentEnd(input, start) {
  let quote = null;
  let escaped = false;

  for (let i = start; i < input.length; i++) {
    const char = input.charAt(i);

    if (escaped) {
      escaped = false;
      continue;
    }

    if (quote) {
      if (quote === '"' && char === '\\') {
        escaped = true;
        continue;
      }
      if (char === quote) {
        quote = null;
      }
      continue;
    }

    if (char === '"' || char === "'") {
      quote = char;
      continue;
    }

    if (char === '\\') {
      escaped = true;
      continue;
    }

    if (char === ';' || char === '|' || char === '&' || char === '\n') {
      return i;
    }
  }

  return input.length;
}

function commitOptionConsumesNextValue(value) {
  if (isCommitNoVerifyShortFlag(value)) {
    return false;
  }

  if (COMMIT_OPTIONS_WITH_VALUE.has(value)) {
    return true;
  }

  const shortValueOption = getCommitShortValueOption(value);
  return Boolean(shortValueOption && shortValueOption.consumesNextValue);
}

function commitOptionContainsInlineValue(value) {
  if (isCommitNoVerifyShortFlag(value)) {
    return false;
  }

  if (COMMIT_OPTIONS_WITH_INLINE_VALUE.some(prefix => value.startsWith(prefix))) {
    return true;
  }

  const shortValueOption = getCommitShortValueOption(value);
  return Boolean(shortValueOption && shortValueOption.containsInlineValue);
}

function getCommitShortValueOption(value) {
  if (!value.startsWith('-') || value.startsWith('--') || value === '-') {
    return null;
  }

  const options = value.slice(1);
  for (let i = 0; i < options.length; i++) {
    if (COMMIT_SHORT_OPTIONS_WITH_VALUE.has(options.charAt(i))) {
      return {
        consumesNextValue: i === options.length - 1,
        containsInlineValue: i < options.length - 1,
      };
    }
  }

  return null;
}

// Short options whose presence in a combined cluster means the remainder of the
// token is that option's inline value, not more flags. Superset of
// COMMIT_SHORT_OPTIONS_WITH_VALUE: also includes `-u[<mode>]` (--untracked-files)
// and `-S[<keyid>]` (--gpg-sign), which take an OPTIONAL *inline-only* value.
// They are deliberately NOT added to COMMIT_SHORT_OPTIONS_WITH_VALUE because they
// never consume the *next* token (git only accepts their value attached, e.g.
// `-uno`, `-Skey`), so the next-value scanners must not treat them that way.
const SHORT_OPTS_WITH_INLINE_VALUE = new Set(['m', 'F', 'C', 'c', 't', 'u', 'S']);

function isCommitNoVerifyShortFlag(value) {
  // Detect `-n` (--no-verify) anywhere in a combined short-flag cluster, e.g.
  // `git commit -an` (a + n) — fixes the upstream bug where the flag had to be
  // first. But git stops treating a cluster as flags once it hits an option that
  // carries an inline value: the remainder is that value, not more flags. So
  // `-tn` is `-t n` (template "n"), `-mMSGn` is `-m` with value "MSGn", `-uno` is
  // `-u no`, and `-Snoone@x` is `-S noone@x` — none are --no-verify. Scan left to
  // right, returning true on a standalone `n` flag but bailing at the first
  // inline-value-bearing option.
  if (value.length < 2 || value[0] !== '-' || value[1] === '-') return false;
  for (let i = 1; i < value.length; i += 1) {
    const ch = value[i];
    if (ch === 'n') return true;
    if (SHORT_OPTS_WITH_INLINE_VALUE.has(ch)) return false;
    if (!/[a-zA-Z]/.test(ch)) return false;
  }
  return false;
}

function startsComment(input, idx) {
  if (input.charAt(idx) !== '#') return false;
  const prev = idx > 0 ? input.charAt(idx - 1) : '';
  return prev !== '$' && prev !== '\\';
}

/**
 * For each position, whether it is inside a shell comment.
 */
function commentPositions(input) {
  const inComment = new Uint8Array(input.length + 1);
  let seen = 0;
  for (let i = 0; i < input.length; i++) {
    inComment[i] = seen;
    if (input.charAt(i) === '\n') seen = 0;
    else if (startsComment(input, i)) seen = 1;
  }
  inComment[input.length] = seen;
  return inComment;
}

/**
 * Find the next 'git' token in the input starting from a position.
 *
 * sanitized-node.sh skips this hook when the payload holds no 'git' in any case (#1314).
 * run() also checks the plain spelling, every git word lowercase (checkCommandAll, #1415).
 * Matching a spelling without those letters (g""it, #1440) needs its _need row changed too.
 */
function findGit(input, start) {
  let pos = start;
  while (pos < input.length) {
    const idx = input.indexOf('git', pos);
    if (idx === -1) return null;

    const isExe = input.slice(idx + 3, idx + 7).toLowerCase() === '.exe';
    const len = isExe ? 7 : 3;
    const after = input[idx + len] || ' ';
    if (!/[\s"']/.test(after)) {
      pos = idx + 1;
      continue;
    }

    const before = idx > 0 ? input[idx - 1] : ' ';
    if (VALID_BEFORE_GIT.includes(before)) return { idx, len };
    pos = idx + 1;
  }
  return null;
}

/**
 * Where each shell word ends, for every position read as unquoted.
 */
function wordEnds(input) {
  const size = input.length;
  const plain = new Uint32Array(size + 2).fill(size);
  const single = new Uint32Array(size + 2).fill(size);
  const double = new Uint32Array(size + 2).fill(size);
  for (let i = size - 1; i >= 0; i--) {
    const char = input.charAt(i);
    single[i] = char === "'" ? plain[i + 1] : single[i + 1];
    const next = char === '\\' ? i + 2 : i + 1;
    double[i] = char === '"' ? plain[next] : double[next];
    let rest = plain;
    if (char === '"') rest = double;
    else if (char === "'") rest = single;
    plain[i] = /\s/.test(char) ? i : rest[next];
  }
  return plain;
}

/**
 * The value of the word from start to end, or only its first part when it is too long to be one of
 * GIT_VALUE_OPTS.
 */
function optionName(input, start, end) {
  for (let length = 64; ; length *= 2) {
    const cut = Math.min(end, start + length);
    const { value } = tokenizeShellWords(input, start, cut)[0];
    if (cut === end || value.length > LONGEST_VALUE_OPT + 1) return value;
  }
}

function skipSpaces(input, start) {
  SPACES.lastIndex = start;
  return start + SPACES.exec(input)[0].length;
}

/**
 * Keeps the answer for each option passed, last one first, and returns the first one's.
 */
function keepAnswers(known, passed, last) {
  let found = last;
  for (const { at, inside } of passed.reverse()) {
    found = inside || found;
    if (at !== -1) known.set(at, found);
  }
  return found;
}

/**
 * Finds the subcommand of a git word: the returned function takes the end of that word and gives
 * the subcommand's { index, name }, or null.
 *
 * It is the first word that is not an option or an option's value, if that spells one. A name after
 * a space inside a quoted option or value counts too: the quote may belong to the text around.
 * The answer for each option passed is kept, so git words among options do not read the rest again
 * (#1442).
 */
function subcommandFinder(input, { ends, names, nameFrom }) {
  const known = new Map();

  function firstName(start, end, accepts = () => true) {
    let at = nameFrom[start];
    while (at < names.length && names[at].index < end && !accepts(names[at])) at++;
    return at < names.length && names[at].index < end ? names[at] : null;
  }

  // An option passed: a name inside it counts, unless the option cut there takes a value, which
  // makes the name that value.
  function passOption(at, end) {
    return { at, inside: firstName(at + 1, end, ({ index }) => !GIT_VALUE_OPTS.has(optionName(input, at, index))) };
  }

  return gitEnd => {
    const passed = [];
    let expectValue = false;
    let found = null;

    for (let at = skipSpaces(input, gitEnd); at < input.length; at = skipSpaces(input, ends[at])) {
      if (!expectValue && known.has(at)) {
        found = known.get(at);
        break;
      }
      const option = expectValue ? null : optionName(input, at, ends[at]);
      if (option !== null && !option.startsWith('-')) {
        found = firstName(at, at + 1);
        break;
      }
      passed.push(expectValue ? { at: -1, inside: firstName(at + 1, ends[at]) } : passOption(at, ends[at]));
      expectValue = GIT_VALUE_OPTS.has(option);
    }
    return keepAnswers(known, passed, found);
  };
}

/**
 * What detectGitCommand needs to know about the input, read once, or null without a subcommand name
 * outside comments.
 */
function readWords(input) {
  const inComment = commentPositions(input);
  SUBCOMMAND.lastIndex = 0; // matchAll starts there
  const names = Array.from(input.matchAll(SUBCOMMAND), m => ({ index: m.index, name: m[0] })).filter(({ index }) => !inComment[index]);
  if (names.length === 0) return null;
  const nameFrom = new Uint32Array(input.length + 2).fill(names.length); // the first name at or after each position
  for (let i = input.length, place = names.length; i >= 0; i--) {
    if (place > 0 && names[place - 1].index === i) place--;
    nameFrom[i] = place;
  }
  return {
    inComment,
    lastName: names[names.length - 1].index,
    findSubcommand: subcommandFinder(input, { ends: wordEnds(input), names, nameFrom }),
    separatorBefore: new Map(), // the last ; or | before a subcommand found for an earlier git word
  };
}

/**
 * Detect which git subcommand (commit, push, etc.) is being invoked.
 * Returns { command, offset } where offset is the position right after the
 * subcommand keyword, so callers can scope flag checks to only that portion.
 */
function detectGitCommand(input, start, words) {
  const { inComment, lastName, findSubcommand, separatorBefore } = words;

  while (start < input.length) {
    const git = findGit(input, start);
    if (!git) return null;

    const gitEnd = git.idx + git.len;
    if (gitEnd > lastName) return null;
    start = gitEnd;
    if (inComment[git.idx]) continue;

    const subcommand = findSubcommand(gitEnd);
    if (!subcommand) continue;
    const { index: commandStart, name: command } = subcommand;
    if (!separatorBefore.has(commandStart)) {
      const between = input.slice(gitEnd, commandStart);
      separatorBefore.set(commandStart, gitEnd + Math.max(between.lastIndexOf(';'), between.lastIndexOf('|')));
    }
    if (separatorBefore.get(commandStart) >= gitEnd) continue;

    return { command, offset: commandStart + command.length, gitStart: git.idx, gitEnd, commandStart };
  }
  return null;
}

/**
 * Check if the input contains a --no-verify flag for a specific git command.
 * Only inspects the portion of the input starting at `offset` (the position
 * right after the detected subcommand keyword) so that flags belonging to
 * earlier commands in a chain are not falsely matched.
 */
function hasNoVerifyFlag(input, command, offset) {
  const segmentEnd = findCommandSegmentEnd(input, offset);
  const tokens = tokenizeShellWords(input, offset, segmentEnd);
  let skipNext = false;

  for (const token of tokens) {
    const value = token.value;

    if (skipNext) {
      skipNext = false;
      continue;
    }

    if (value === '--') {
      break;
    }

    if (command === 'commit') {
      if (commitOptionConsumesNextValue(value)) {
        skipNext = true;
        continue;
      }

      if (commitOptionContainsInlineValue(value)) {
        continue;
      }
    }

    if (value === '--no-verify') return true;

    // For commit, -n is shorthand for --no-verify.
    if (command === 'commit' && isCommitNoVerifyShortFlag(value)) {
      return true;
    }
  }

  return false;
}

function isSeparateHooksPathOverride(option, next) {
  return (option === '-c' || option === '--config-env') &&
    next !== undefined && next.value.toLowerCase().startsWith(GIT_CONFIG_KEY_PREFIX);
}

function isAttachedHooksPathOverride(lowered) {
  return lowered.startsWith(`-c${GIT_CONFIG_KEY_PREFIX}`) ||
    lowered.startsWith(`--config-env=${GIT_CONFIG_KEY_PREFIX}`);
}

/**
 * Check if the input contains a -c or --config-env core.hooksPath= override.
 */
function hasHooksPathOverride(input, detected) {
  const tokens = tokenizeShellWords(input, detected.gitEnd, detected.commandStart);

  for (let i = 0; i < tokens.length; i++) {
    const value = tokens[i].value;
    // Git config section + variable names are case-insensitive, so a
    // bypass attempt like `core.HOOKSPATH=...` or `core.hookspath=...`
    // must compare against the lowercased token.
    const lowered = value.toLowerCase();

    // -c / --config-env carry an override as their value; any other
    // option's value is never an override, whatever it spells.
    if (GIT_VALUE_OPTS.has(value)) {
      if (isSeparateHooksPathOverride(value, tokens[i + 1])) return true;
      i++;
      continue;
    }

    if (isAttachedHooksPathOverride(lowered)) {
      return true;
    }
  }

  return false;
}

/**
 * Check a command string for git hook bypass attempts.
 */
function checkCommand(input) {
  const words = input.includes('git') ? readWords(input) : null;
  if (!words) return { blocked: false };
  let start = 0;

  while (start < input.length) {
    const detected = detectGitCommand(input, start, words);
    if (!detected) return { blocked: false };

    const { command: gitCommand, offset } = detected;

    if (hasHooksPathOverride(input, detected)) {
      return {
        blocked: true,
        reason: `BLOCKED: Overriding core.hooksPath is not allowed with git ${gitCommand}. Git hooks must not be bypassed.`,
      };
    }

    if (hasNoVerifyFlag(input, gitCommand, offset)) {
      return {
        blocked: true,
        reason: `BLOCKED: --no-verify flag is not allowed with git ${gitCommand}. Git hooks must not be bypassed.`,
      };
    }

    start = findCommandSegmentEnd(input, offset) + 1;
  }

  return { blocked: false };
}

// Every run of the letters g, i, t in any case (#1415). Non-unicode /i folds only ASCII here.
const GIT_WORD = /git/gi;

// Today's check first, unchanged, so nothing it blocks is ever allowed. Then the same check on
// the plain spelling (every git word lowercase): GIT, Git and /usr/bin/GIT run git on a
// case-insensitive file system (#1415).
// Time: each check runs inside its own 5000 ms deadline below, which blocks a check that runs past
// it (#1437), so the second check never shortens today's; a command costs at most twice that.
function checkCommandAll(input) {
  const result = checkWithinDeadline(input);
  if (result.blocked) return result;
  const plain = input.replace(GIT_WORD, 'git');
  return plain === input ? result : checkWithinDeadline(plain);
}

// A check can run long on a very large command, and in-process there is no spawnSync timeout to
// stop it. A hook killed at its timeout lets the command through, so a vm timeout, which interrupts
// even synchronous code, blocks it instead (#1437, as #1339 did for dev-server-block).
const CHECK_TIMEOUT_MS = 5000;
const CHECK_CONTEXT = vm.createContext({ checkCommand });
const CHECK_SCRIPT = new vm.Script('checkCommand(cmd)');
const TIMEOUT_REASON = 'BLOCKED: block-no-verify could not classify this command within '
  + CHECK_TIMEOUT_MS + ' ms; simplify or split it';

function checkWithinDeadline(cmd) {
  CHECK_CONTEXT.cmd = cmd;
  try {
    return CHECK_SCRIPT.runInContext(CHECK_CONTEXT, { timeout: CHECK_TIMEOUT_MS });
  } catch (err) {
    if (err && err.code === 'ERR_SCRIPT_EXECUTION_TIMEOUT') return { blocked: true, reason: TIMEOUT_REASON };
    throw err;
  } finally {
    CHECK_CONTEXT.cmd = '';
  }
}

/**
 * Extract the command string from hook input (JSON or plain text).
 */
function extractCommand(rawInput) {
  const trimmed = rawInput.trim();
  if (!trimmed.startsWith('{')) return trimmed;

  try {
    const parsed = JSON.parse(trimmed);
    if (typeof parsed !== 'object' || parsed === null) return trimmed;

    // Claude Code format: { tool_input: { command: "..." } }
    const cmd = parsed.tool_input?.command;
    if (typeof cmd === 'string') return cmd;

    // Generic JSON formats
    for (const key of ['command', 'cmd', 'input', 'shell', 'script']) {
      if (typeof parsed[key] === 'string') return parsed[key];
    }

    return trimmed;
  } catch {
    return trimmed;
  }
}

/**
 * Exportable run() for in-process execution via run-with-flags.js.
 */
function run(rawInput) {
  const command = extractCommand(rawInput);
  const result = checkCommandAll(command);

  if (result.blocked) {
    return {
      exitCode: 2,
      stderr: result.reason,
    };
  }

  return { exitCode: 0 };
}

module.exports = { run };

// Stdin fallback for spawnSync execution — only when invoked directly, not via require()
if (require.main === module) {
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', chunk => {
    if (raw.length < MAX_STDIN) {
      const remaining = MAX_STDIN - raw.length;
      raw += chunk.substring(0, remaining);
    }
  });

  process.stdin.on('end', () => {
    const command = extractCommand(raw);
    const result = checkCommandAll(command);

    if (result.blocked) {
      process.stderr.write(result.reason + '\n');
      process.exit(2);
    }

    process.stdout.write(raw);
  });
}
