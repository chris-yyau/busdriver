#!/usr/bin/env node
/**
 * PostToolUse Hook: Warn about console.log statements after edits
 *
 * Cross-platform (Windows, macOS, Linux)
 *
 * Runs after Edit tool use. If the edited JS/TS file contains console.log
 * statements, warns with line numbers to help remove debug statements
 * before committing.
 */

const fs = require('fs');

// run() executes in-process, outside the legacy spawn's 30 s timeout, so a FIFO or device at
// the edited path must not block: open non-blocking and read only a regular file.
function readRegularFile(filePath) {
  let fd;
  try {
    fd = fs.openSync(filePath, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK || 0));
    return fs.fstatSync(fd).isFile() ? fs.readFileSync(fd, 'utf8') : null;
  } catch {
    return null;
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
}

function consoleLogWarnings(filePath) {
  if (!filePath || !/\.(ts|tsx|js|jsx)$/.test(filePath)) return [];
  const content = readRegularFile(filePath);
  if (!content) return [];

  // Only the first five are reported, so stop there and allocate nothing per line.
  const lines = content.split('\n');
  const matches = [];
  for (let i = 0; i < lines.length && matches.length < 5; i++) {
    if (lines[i].includes('console.log')) matches.push(`${i + 1}: ${lines[i].trim()}`);
  }
  if (matches.length === 0) return [];

  return [
    `[Hook] WARNING: console.log found in ${filePath}`,
    ...matches,
    '[Hook] Remove console.log before committing',
  ];
}

function run(data) {
  let warnings = [];
  try {
    warnings = consoleLogWarnings(JSON.parse(data).tool_input?.file_path);
  } catch {
    // Invalid input — pass through
  }

  return {
    stdout: data,
    stderr: warnings.join('\n'),
    exitCode: 0,
  };
}

// Direct CLI: unchanged from before run() existed — passes through the first 1,048,576
// UTF-16 code units (not bytes), exactly as the pre-#1319 script did.
if (require.main === module) {
  const MAX_STDIN = 1024 * 1024;
  let data = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', chunk => {
    if (data.length < MAX_STDIN) data += chunk.substring(0, MAX_STDIN - data.length);
  });
  process.stdin.on('end', () => {
    const result = run(data);
    if (result.stderr) process.stderr.write(`${result.stderr}\n`);
    process.stdout.write(result.stdout);
  });
}

module.exports = { run };