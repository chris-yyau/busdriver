#!/usr/bin/env node
'use strict';

/**
 * Central runner for the CI schema/security validators.
 *
 * Runs every validator, reports each result, and exits non-zero if any fail
 * (unlike an `&&` chain, it does not stop at the first failure — so one run
 * surfaces all problems).
 *
 * check-unicode-safety runs in its default smuggling-only mode: it flags
 * invisible/dangerous unicode (zero-width, bidi, tag block, variation-selector
 * supplements) but not the decorative status emoji this repo uses by design.
 * Set ECC_UNICODE_SCAN_EMOJI=1 to additionally forbid emoji in source.
 */

const { execFileSync } = require('child_process');
const path = require('path');

const VALIDATORS = [
  'validate-agents.js',
  'validate-model-routes.js',
  'validate-commands.js',
  'validate-hooks.js',
  'validate-skills.js',
  'validate-rules.js',
  'validate-install-manifests.js',
  'validate-no-personal-paths.js',
  'validate-workflow-security.js',
  'check-unicode-safety.js',
];

let failed = 0;
for (const validator of VALIDATORS) {
  const script = path.join(__dirname, validator);
  process.stdout.write(`\n── ${validator} ──\n`);
  try {
    execFileSync(process.execPath, [script], { stdio: 'inherit' });
  } catch {
    console.error(`FAIL: ${validator}`);
    failed++;
  }
}

// The gate content lock: an edit under hooks/gate-scripts/ or scripts/hooks/
// without `gate-integrity.sh --update` fails here, not first in CI.
process.stdout.write('\n── gate-integrity.sh --check ──\n');
try {
  execFileSync('/bin/bash', [path.join(__dirname, '..', 'gate-integrity.sh'), '--check'], {
    stdio: 'inherit',
    // Same env as the CI fail-fast step (tests.yml: env -i PATH=/usr/bin:/bin): system
    // binaries decide the verdict. If gates ran under another python3, the check names
    // its foreign __pycache__ files and says to delete them (they regenerate).
    env: { PATH: '/usr/bin:/bin', HOME: process.env.HOME || '/' },
  });
} catch (e) {
  // The script prints its own cause above (a lock diff with the --update fix, bytecode,
  // no repo, a tempdir error); a status other than 1 means it did not run to a verdict.
  console.error(e.status === 1
    ? 'FAIL: gate-integrity (see its output above)'
    : `FAIL: gate-integrity could not run: ${e.message}`);
  failed++;
}

const total = VALIDATORS.length + 1;
console.log(`\n${total - failed}/${total} validators passed`);
process.exit(failed > 0 ? 1 : 0);
