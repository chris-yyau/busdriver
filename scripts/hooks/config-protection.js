#!/usr/bin/env node
/**
 * Config Protection Hook
 *
 * Blocks modifications to linter/formatter config files.
 * Agents frequently modify these to make checks pass instead of fixing
 * the actual code. This hook steers the agent back to fixing the source.
 *
 * Exit codes:
 *   0 = allow (not a config file, or first-time creation of one)
 *   2 = block (existing config file modification attempted)
 */

'use strict';

const fs = require('fs');
const path = require('path');

const MAX_STDIN = 1024 * 1024;
let raw = '';

// Names are lower case: the edited file's name is folded before the lookup (#1432).
// Every name must contain an element of config-protection's _need row in
// hooks/gate-scripts/lib/sanitized-node.sh, or the wrapper skips node for it (#1314).
const PROTECTED_FILES = new Set([
  // ESLint (legacy + v9 flat config, JS/TS/MJS/CJS)
  '.eslintrc',
  '.eslintrc.js',
  '.eslintrc.cjs',
  '.eslintrc.json',
  '.eslintrc.yml',
  '.eslintrc.yaml',
  'eslint.config.js',
  'eslint.config.mjs',
  'eslint.config.cjs',
  'eslint.config.ts',
  'eslint.config.mts',
  'eslint.config.cts',
  // Prettier (all config variants including ESM)
  '.prettierrc',
  '.prettierrc.js',
  '.prettierrc.cjs',
  '.prettierrc.json',
  '.prettierrc.yml',
  '.prettierrc.yaml',
  'prettier.config.js',
  'prettier.config.cjs',
  'prettier.config.mjs',
  // Biome
  'biome.json',
  'biome.jsonc',
  // Ruff (Python)
  '.ruff.toml',
  'ruff.toml',
  // Note: pyproject.toml is intentionally NOT included here because it
  // contains project metadata alongside linter config. Blocking all edits
  // to pyproject.toml would prevent legitimate dependency changes.
  // Shell / Style / Markdown
  '.shellcheckrc',
  '.stylelintrc',
  '.stylelintrc.json',
  '.stylelintrc.yml',
  '.markdownlint.json',
  '.markdownlint.yaml',
  '.markdownlintrc'
]);

function parseInput(inputOrRaw) {
  if (typeof inputOrRaw === 'string') {
    try {
      return inputOrRaw.trim() ? JSON.parse(inputOrRaw) : {};
    } catch {
      return {};
    }
  }

  return inputOrRaw && typeof inputOrRaw === 'object' ? inputOrRaw : {};
}

/**
 * Resolve a protected-config file_path to an ABSOLUTE path so the existence check does not
 * depend on THIS process's cwd. The sanitized-node.sh wrapper runs node from a neutral cwd
 * (to defeat version-manager shims that read repo-local .tool-versions/.nvmrc), so a relative
 * file_path must be resolved against the PAYLOAD's cwd — and that cwd must itself be absolute
 * (a relative one like "." would resolve against the neutral "/" and hide an existing config).
 * Returns the absolute path, or null when it cannot be resolved (caller FAILS CLOSED).
 */
function resolveProtectedPath(filePath, payloadCwd) {
  if (path.isAbsolute(filePath)) return filePath;
  if (typeof payloadCwd === 'string' && path.isAbsolute(payloadCwd)) {
    // Not a traversal sink: the result is only lstat'd for an existence CHECK (block/allow) —
    // never opened, read, or written — so a `..` segment can at most change whether we block.
    return path.resolve(payloadCwd, filePath); // nosemgrep: javascript.lang.security.audit.path-traversal.path-join-resolve-traversal.path-join-resolve-traversal
  }
  return null;
}

/**
 * True if something (file, dir, or symlink) exists at absPath. Uses lstatSync so a dangling
 * symlink still counts as present, and treats only genuine ENOENT as absent — any other error
 * (EACCES/EPERM/ELOOP) leaves the guard closed (returns true), never silently weakened.
 */
function pathExists(absPath) {
  try {
    fs.lstatSync(absPath);
    return true;
  } catch (err) {
    return !(err && err.code === 'ENOENT');
  }
}

/**
 * Exportable run() for in-process execution via run-with-flags.js.
 * Avoids the ~50-100ms spawnSync overhead when available.
 */
function run(inputOrRaw, options = {}) {
  if (options.truncated) {
    return {
      exitCode: 2,
      stderr:
        `BLOCKED: Hook input exceeded ${options.maxStdin || MAX_STDIN} bytes. ` +
        'Refusing to bypass config-protection on a truncated payload. ' +
        'Retry with a smaller edit or disable the config-protection hook temporarily.'
    };
  }

  const input = parseInput(inputOrRaw);
  const filePath = input?.tool_input?.file_path || input?.tool_input?.file || '';
  if (!filePath) return { exitCode: 0 };

  const basename = path.basename(filePath);
  // On a case-insensitive file system .ESLintrc.json opens .eslintrc.json. Upper then lower
  // also folds the long s, the Kelvin sign and the ligatures, as APFS does.
  if (!PROTECTED_FILES.has(basename.toUpperCase().toLowerCase())) return { exitCode: 0 };

  const absPath = resolveProtectedPath(filePath, input.cwd);
  if (absPath === null) {
    // Cannot prove first-time creation for a relative path with no trustworthy absolute base
    // → FAIL CLOSED rather than risk allowing a silent edit of an existing config.
    return {
      exitCode: 2,
      stderr:
        `BLOCKED: cannot resolve relative config path ${filePath} (no absolute payload cwd). ` +
        'Retry with an absolute path, or disable the config-protection hook temporarily.'
    };
  }

  // Allow first-time creation — there's no existing config to weaken (a brand-new config in a
  // project that has none is a legitimate bootstrap, e.g. scaffolding ESLint into a fresh repo).
  if (!pathExists(absPath)) {
    return { exitCode: 0 };
  }

  return {
    exitCode: 2,
    stderr:
      `BLOCKED: Modifying ${basename} is not allowed. ` +
      'Fix the source code to satisfy linter/formatter rules instead of ' +
      'weakening the config. If this is a legitimate config change, ' +
      'disable the config-protection hook temporarily.'
  };

  return { exitCode: 0 };
}

module.exports = { run, PROTECTED_FILES };

// Stdin fallback for spawnSync execution
if (require.main === module) {
  let truncated = /^(1|true|yes)$/i.test(String(process.env.ECC_HOOK_INPUT_TRUNCATED || ''));
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', chunk => {
    if (raw.length < MAX_STDIN) {
      const remaining = MAX_STDIN - raw.length;
      raw += chunk.substring(0, remaining);
      if (chunk.length > remaining) truncated = true;
    } else {
      truncated = true;
    }
  });

  process.stdin.on('end', () => {
    const result = run(raw, {
      truncated,
      maxStdin: Number(process.env.ECC_HOOK_INPUT_MAX_BYTES) || MAX_STDIN
    });

    if (result.stderr) {
      process.stderr.write(result.stderr + '\n');
    }

    if (result.exitCode === 2) {
      process.exit(2);
    }

    process.stdout.write(raw);
  });
}
