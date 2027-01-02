#!/usr/bin/env node
/**
 * Cost Tracker Hook (v2)
 *
 * Reads transcript_path from Stop hook stdin, sums usage across all
 * assistant turns in the session JSONL, and appends one row to
 * ~/.claude/metrics/costs.jsonl.
 *
 * Stop hook stdin payload: { session_id, transcript_path, cwd, hook_event_name, ... }
 * The Stop payload does NOT include `usage` or `model` directly. The previous
 * version of this hook expected those fields and silently produced zero-filled
 * rows (verified: 2,340 rows captured with 0.0% non-zero token rate over 52
 * days). The fix is to read the transcript file Claude Code already passes us.
 *
 * JSONL assistant entry shape (per Claude Code):
 *   { type: "assistant", message: { model, usage: { input_tokens, output_tokens,
 *     cache_creation_input_tokens, cache_read_input_tokens } } }
 *
 * Cumulative behavior: Stop fires per assistant response, not per session.
 * Each row therefore represents the cumulative session total up to that point.
 * To get per-session cost, take the last row per session_id. To get per-day
 * spend, aggregate.
 *
 * Harness-cost contract (optional, opt-in by the statusline):
 *   If the user's statusline (which receives `cost.total_cost_usd` directly
 *   from Claude Code) writes `{ts, cost_usd}` to
 *   `<os.tmpdir()>/harness-cost-<session_id>.json` on each render, this hook
 *   prefers that authoritative value over the transcript-sum estimate when
 *   the cache is fresh (≤ 300s). The transcript-sum is kept as a safe
 *   fallback because:
 *     - the hard-coded rate table cannot represent Opus 4.7's >200K-token
 *       2x tier (under-counts on long sessions);
 *     - summing the full transcript double-counts work done across
 *       `--resume` boundaries while `cost.total_cost_usd` is per-process.
 *   Absent a writer, behavior is unchanged.
 */

'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { ensureDir, appendFile, getClaudeDir } = require('../lib/utils');
const { sanitizeSessionId } = require('../lib/session-bridge');
const { scanTranscript } = require('./lib/transcript-scan');

const HARNESS_COST_MAX_AGE_SECONDS = 300;

/**
 * Read authoritative harness cost from the per-session cache file.
 * @param {string} sessionId
 * @param {number} maxAgeSeconds
 * @returns {number|null} cost in USD, or null on miss / stale / parse error
 */
function readHarnessCost(sessionId, maxAgeSeconds) {
  // Callers pass a sanitized id; checking it here too keeps the cache path inside tmpdir.
  if (!sessionId || !/^[A-Za-z0-9_-]+$/.test(String(sessionId))) return null;
  try {
    const fp = `${os.tmpdir()}${path.sep}harness-cost-${sessionId}.json`;
    const raw = readRegularFile(fp);
    if (raw === null) return null;
    const obj = JSON.parse(raw);
    const ts = Number(obj && obj.ts);
    const cost = Number(obj && obj.cost_usd);
    if (!Number.isFinite(ts) || !Number.isFinite(cost) || cost < 0) return null;
    const age = Math.floor(Date.now() / 1000) - ts;
    if (age < 0 || age > maxAgeSeconds) return null;
    return cost;
  } catch {
    return null;
  }
}

// Per-1M-token list prices (USD), by model id. Cache write = 5-minute TTL
// (1.25x input); addUsage prices 1-hour writes at 2x input. Cache-read multipliers
// differ by model, so each is listed.
// Only a fallback: the harness's own cost (readHarnessCost) wins when present.
const r = (inp, out, cacheRead) => ({ in: inp, out, cacheWrite: inp * 1.25, cacheRead });
// Ids match whole version segments (see idMatches), so 'opus-5' never claims 'opus-5-5'.
const RATE_TABLE = [
  ['fable-5-2',  r(8, 40, 0.20)],  ['mythos-5-2', r(8, 40, 0.20)],
  ['fable-5-1',  r(10, 50, 0.25)], ['mythos-5-1', r(10, 50, 0.25)],
  ['fable-5',    r(10, 50, 1.00)], ['mythos-5',   r(10, 50, 1.00)],
  ['opus-5-5',   r(4, 20, 0.20)],
  ['opus-5',     r(5, 25, 0.50)],
  ['opus-4-8',   r(5, 25, 0.50)], ['opus-4-7', r(5, 25, 0.50)],
  ['opus-4-6',   r(5, 25, 0.50)], ['opus-4-5', r(5, 25, 0.50)],
  ['opus-4-1',   r(15, 75, 1.50)], ['opus-4', r(15, 75, 1.50)],
  ['sonnet-5-5', r(2, 10, 0.10)],
  ['sonnet-5',   r(2, 10, 0.20)],
  ['sonnet-4-6', r(3, 15, 0.30)], ['sonnet-4-5', r(3, 15, 0.30)], ['sonnet-4', r(3, 15, 0.30)],
  ['haiku-5-5',  r(0.10, 0.50, 0.01)],
  ['haiku-4-5',  r(1, 5, 0.10)],
  // Claude 3.x ids put the family after the version (claude-3-5-sonnet-…).
  ['3-7-sonnet', r(3, 15, 0.30)], ['3-5-sonnet', r(3, 15, 0.30)], ['3-sonnet', r(3, 15, 0.30)],
  ['3-opus',     r(15, 75, 1.50)],
  ['3-5-haiku',  r(0.80, 4, 0.08)], ['3-haiku', r(0.25, 1.25, 0.03)]
];
// Haiku 5.5 bills a request whose prompt exceeds 100K tokens at a higher tier.
const HAIKU_5_5_LONG = r(0.50, 2.50, 0.05);
// Unknown version of a known family → that family's current model.
const FAMILY_DEFAULT = { fable: 'fable-5-2', mythos: 'mythos-5-2', opus: 'opus-5-5', sonnet: 'sonnet-5-5', haiku: 'haiku-5-5' };

// The id must not continue as another version number: 'opus-4' matches
// 'claude-opus-4-20250514' (date stamp) but not 'claude-opus-40' or 'claude-opus-4-9'.
function idMatches(model, id) {
  const at = model.indexOf(id);
  if (at < 0) return false;
  if (/[a-z0-9]/.test(model.charAt(at - 1))) return false;
  return !/^(\d|-\d{1,7}(?!\d))/.test(model.slice(at + id.length));
}

function getRates(model, promptTokens = 0) {
  const m = String(model || '').toLowerCase();
  const hit = RATE_TABLE.find(([id]) => idMatches(m, id));
  if (!hit) {
    const family = Object.keys(FAMILY_DEFAULT).find(f => m.includes(f)) || 'sonnet';
    return getRates(FAMILY_DEFAULT[family], promptTokens);
  }
  const longHaiku = hit[0] === 'haiku-5-5' && promptTokens > 100000;
  return longHaiku ? HAIKU_5_5_LONG : hit[1];
}

function toNumber(v) {
  let n;
  try { n = Number(v); } catch { return 0; }   // a value Number() cannot convert counts as 0, like NaN
  return Number.isFinite(n) ? n : 0;
}

// run() executes in-process, outside the legacy spawn's 30 s timeout, so a FIFO or device at
// the harness-cost cache must not block: open non-blocking and read only a regular file.
function readRegularFile(filePath) {
  let fd;
  try {
    fd = fs.openSync(filePath, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK || 0));
    return fs.fstatSync(fd).isFile() ? fs.readFileSync(fd, 'utf8') : null;
  } catch {
    return null;
  } finally {
    // A failed close must not discard what was read: the caller treats an exception as no transcript.
    if (fd !== undefined) try { fs.closeSync(fd); } catch { /* nothing to clean up */ }
  }
}

// The message of an assistant JSONL entry, else null.
function assistantMessage(line) {
  if (!line.trim()) return null;
  let entry;
  try { entry = JSON.parse(line); } catch { return null; }
  const msg = entry && entry.type === 'assistant' ? entry.message : null;
  return msg && typeof msg === 'object' ? msg : null;
}

// What one reply adds to the totals: input, output, cache write, cache read, USD. Priced per reply:
// a session can switch models, and a tier can depend on one request's prompt size.
function amounts([model, inp, out, cw, cr, cacheWrite1h]) {
  const rates = getRates(model, inp + cw + cr);
  const cw1h = Math.min(cw, cacheWrite1h);
  return [inp, out, cw, cr,
    (inp * rates.in + out * rates.out + (cw - cw1h) * rates.cacheWrite + cw1h * rates.in * 2 + cr * rates.cacheRead) / 1e6];
}

// The model a line names, '' when it names none. Kept as a string, since the total is cached as JSON; any other
// truthy id is converted, as getRates did before #1336. Converted before the check, so a wrapped 'unknown' or an
// empty array keeps the previous model too; an id String() cannot convert (an object whose toString is not
// callable) reads as absent.
function modelOf(msg) {
  let id = '';
  if (msg.model) try { id = String(msg.model); } catch { /* absent */ }
  return id === 'unknown' ? '' : id;
}

function replyKey(msg) {
  return typeof msg.id === 'string' && msg.id ? 'id:' + msg.id : '';   // the prefix keeps '__proto__' an ordinary key
}

// A reply's [model, ...counts] after one more line. Counts only grow while a reply streams: a field a line
// leaves out, or an earlier line replayed, changes nothing.
function grown(before, id, usage) {
  const u = usage || {};
  const seen = [u.input_tokens, u.output_tokens, u.cache_creation_input_tokens, u.cache_read_input_tokens,
    u.cache_creation?.ephemeral_1h_input_tokens];
  return [id || before[0], ...seen.map((v, i) => Math.max(before[i + 1], toNumber(v)))];
}

// Folds one transcript line into the running usage totals. A reply is written as one line per content
// block, each repeating the reply's usage, so a line adds only what its reply had not added before. All lines
// of a reply name the same model (249,272 replies measured), so a changed one is a correction. Every
// reply is remembered, so no line is ever counted twice: about 2 ms a run at 2,000 replies, about 50 ms at
// 51,000 (the most seen). Past roughly 120,000 the state outgrows the scan cache and every run rereads the file.
function addUsage(t, line) {
  const msg = assistantMessage(line);
  if (!msg) return;
  if (!msg.usage && !msg.id) return;   // with neither, a line says nothing about any reply

  const id = modelOf(msg);
  const key = replyKey(msg);
  const before = t.replies[key] || [t.model, 0, 0, 0, 0, 0];   // '' is never stored
  const after = grown(before, id, msg.usage);
  if (key) t.replies[key] = after;
  if (after.every((v, i) => v === before[i])) return;
  if (id) t.model = id;   // what a later line without a model is priced at
  const old = amounts(before);
  const add = amounts(after).map((n, i) => n - old[i]);
  t.inputTokens += add[0]; t.outputTokens += add[1]; t.cacheWriteTokens += add[2]; t.cacheReadTokens += add[3]; t.costUsd += add[4];
}

/**
 * Sum token usage across all assistant turns in the session JSONL, reading only the
 * lines appended since the last run (#1336). Returns { inputTokens, outputTokens,
 * cacheWriteTokens, cacheReadTokens, model, costUsd }, or null on read failure.
 */
function sumUsageFromTranscript(transcriptPath) {
  return scanTranscript(transcriptPath, {
    cacheDir: path.join(getClaudeDir(), 'cache', 'transcript-scan'),
    name: 'cost-tracker',
    callerFile: __filename,
    init: () => ({ inputTokens: 0, outputTokens: 0, cacheWriteTokens: 0, cacheReadTokens: 0, model: 'unknown', costUsd: 0, replies: {} }),
    reduce: addUsage
  });
}

function resolveTranscriptPath(input) {
  return (typeof input.transcript_path === 'string' && input.transcript_path)
    ? input.transcript_path
    : process.env.CLAUDE_TRANSCRIPT_PATH || null;
}

function resolveSessionId(input) {
  return sanitizeSessionId(input.session_id) ||
    sanitizeSessionId(process.env.ECC_SESSION_ID) ||
    sanitizeSessionId(process.env.CLAUDE_SESSION_ID) ||
    'default';
}

// Sums the transcript's usage and appends one row to costs.jsonl. Never throws: a Stop hook must not fail.
function track(raw) {
  try {
    const input = raw.trim() ? JSON.parse(raw) : {};
    const transcriptPath = resolveTranscriptPath(input);
    const sessionId = resolveSessionId(input);

    // Missing, unreadable or not a regular file all read as null.
    const usageTotals = transcriptPath ? sumUsageFromTranscript(transcriptPath) : null;
    const harnessCost = readHarnessCost(sessionId, HARNESS_COST_MAX_AGE_SECONDS);
    // Rows are cumulative (last row per session wins): when a named transcript cannot be read and
    // there is no fresh harness cost either, a zeroed row would erase the session's total.
    const transcriptUnreadable = transcriptPath && usageTotals === null;
    if (transcriptUnreadable && harnessCost === null) return;

    const {
      inputTokens = 0,
      outputTokens = 0,
      cacheWriteTokens = 0,
      cacheReadTokens = 0,
      model = 'unknown',
      costUsd = 0
    } = usageTotals || {};

    const transcriptCostUsd = Math.round(costUsd * 1e6) / 1e6;

    // Prefer the harness's authoritative `cost.total_cost_usd` when the
    // statusline has written it to the per-session cache (see contract in
    // the file header). The harness number reflects API-billed truth
    // (correct rates, 1h-cache 2x, >200K tier 2x) and is per-process so it
    // does not drift across `--resume`. Cache miss → transcript-sum.
    const estimatedCostUsd = harnessCost !== null
      ? Math.round(harnessCost * 1e6) / 1e6
      : transcriptCostUsd;

    const metricsDir = path.join(getClaudeDir(), 'metrics');
    ensureDir(metricsDir);

    const row = {
      timestamp:          new Date().toISOString(),
      session_id:         sessionId,
      transcript_path:    transcriptPath || '',
      model,
      input_tokens:       inputTokens,
      output_tokens:      outputTokens,
      cache_write_tokens: cacheWriteTokens,
      cache_read_tokens:  cacheReadTokens,
      estimated_cost_usd: estimatedCostUsd
    };

    appendFile(path.join(metricsDir, 'costs.jsonl'), `${JSON.stringify(row)}\n`);
  } catch {
    // Non-blocking — never fail the Stop hook.
  }
}

const TRUNCATED_NOTE = '[Hook] cost-tracker: stdin exceeded 1MB; suppressing pass-through (fail-open)';

// run-with-flags calls run() in-process (#1319) and passes whether it cut the payload at its 1MB cap.
function run(raw, ctx = {}) {
  track(raw);
  // Pass stdin through (ECC hook convention) — but never echo truncated
  // stdin: invalid JSON on stdout is reported as a Stop hook failure (#2090).
  return ctx.truncated ? { stdout: '', stderr: TRUNCATED_NOTE } : { stdout: raw };
}

// Direct CLI. 1MB, matching the other Stop hooks. The Stop payload carries
// last_assistant_message, which routinely exceeded the old 64KB cap and
// made this hook echo a JSON document cut mid-stream (#2090).
if (require.main === module) {
  const MAX_STDIN = 1024 * 1024;
  let raw = '';
  let truncated = false;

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
    const result = run(raw, { truncated });
    if (result.stderr) process.stderr.write(`${result.stderr}\n`);
    process.stdout.write(result.stdout);
  });
}

module.exports = { run };
