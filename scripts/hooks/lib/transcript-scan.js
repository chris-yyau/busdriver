'use strict';
/**
 * Incremental transcript scan for Stop hooks (#1336).
 *
 * A Stop hook runs after every response, and the session transcript only grows, so
 * rereading and reparsing all of it each time costs CPU that grows with the session
 * (about 0.4 s per hook on an 82 MB transcript). scanTranscript() reduces only the
 * complete lines appended since the previous run, from a cache that holds the byte
 * offset reached and the reducer's state at that offset.
 *
 * The cache is used only when everything still matches; anything else is a full scan:
 *   - the same file (device and inode), grown since the record was written (every
 *     response appends, so a file of the same size or smaller may have been rewritten);
 *   - the same first bytes, and the same bytes just before the offset;
 *   - the same hook code (the caller, the helpers it names as deps, and this file), so a
 *     change to the reducer, or to the prices it applies, never mixes with old state;
 *   - a last full scan less than FULL_SCAN_MAX_AGE_MS ago (the record carries its time).
 * Not caught: a rewrite inside the already-read region that comes with an append and
 * keeps the inode and both fingerprints. It shows up at the next full scan; cost rows
 * written before then stay as they were written. Claude Code appends to transcripts; it
 * does not rewrite them.
 * It sits under scripts/hooks/ so that gate-integrity's lock covers it like the hooks.
 */

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const FINGERPRINT_BYTES = 256;
const FULL_SCAN_MAX_AGE_MS = 10 * 60 * 1000;
const CACHE_MAX_BYTES = 8 * 1024 * 1024;   // the largest record seen is 3.5 MB, for an 800 MB transcript (#1737)
const NAME_RE = /^[a-z][a-z0-9-]*$/;
const CACHE_MAX_AGE_MS = 14 * 24 * 3600 * 1000;
const NEWLINE = 0x0a;
const PIECE_BYTES = 1024 * 1024;
const TRANSCRIPT_OPEN_FLAGS = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK || 0);

// The caller, the helpers its reducer calls (deps), and this file.
const codeHashes = new Map();
function codeHash(files) {
  const key = files.join('\0');
  if (!codeHashes.has(key)) {
    const h = crypto.createHash('sha256');
    // Each file hashed apart, with its path, so moving code between them changes the key.
    for (const f of files) h.update(`${f}\0${sha(fs.readFileSync(f))}\0`);
    codeHashes.set(key, h.digest('hex'));
  }
  return codeHashes.get(key);
}

function readAt(fd, start, length) {
  const buf = Buffer.alloc(length);
  let got = 0;
  while (got < length) {
    const n = fs.readSync(fd, buf, got, length - got, start + got);
    if (n === 0) break;
    got += n;
  }
  return got === length ? buf : buf.subarray(0, got);
}

// Fingerprints are hashes, so the cache holds no transcript bytes of its own; what a hook's
// state keeps (session-end's summary excerpts) stays until the record is pruned.
const sha = buf => crypto.createHash('sha256').update(buf).digest('hex');

function closeQuietly(fd) {
  if (fd !== undefined) try { fs.closeSync(fd); } catch { /* nothing to clean up */ }
}

// Opened non-blocking and without following a symlink, and read only if it is a small regular
// file: a FIFO or device planted at the cache path must not hang the hook.
function readCacheFile(cacheFile, limit = CACHE_MAX_BYTES) {
  let fd;
  try {
    fd = fs.openSync(cacheFile, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK || 0) | (fs.constants.O_NOFOLLOW || 0));
    const st = fs.fstatSync(fd);
    if (!st.isFile() || st.size > CACHE_MAX_BYTES) return null;
    return readAt(fd, 0, Math.min(st.size, limit)).toString('utf8');   // never past the size checked, even if it grows
  } catch {
    return null;
  } finally {
    closeQuietly(fd);
  }
}

const isStringArray = v => Array.isArray(v) && v.every(x => typeof x === 'string');

function sameKind(v, f) {
  if (Array.isArray(f)) return isStringArray(v);
  if (typeof f === 'number') return Number.isFinite(v);
  return typeof v === typeof f;
}

// The cached state must have the shape of a fresh one: same keys, same kinds, finite numbers.
function sameShape(state, fresh) {
  const isObject = state !== null && typeof state === 'object' && !Array.isArray(state);
  return isObject && Object.keys(fresh).every(k => sameKind(state[k], fresh[k]));
}

// Catches a record edited or damaged after it was written. Not a signature: a writer able to
// recompute it can also edit the hooks' own outputs in the same home.
const recordSum = c => sha(JSON.stringify([c.code, c.transcript, c.dev, c.ino, c.size, c.offset, c.fullAt, c.head, c.tail, c.state]));

const sameFile = (c, ctx) => c.code === ctx.code && c.dev === ctx.st.dev && c.ino === ctx.st.ino;

// Grown since the record was written. One of the same size or smaller may have been rewritten
// in place, whatever its modification time says, so it is a full scan.
const grewSince = (c, st) => Number.isSafeInteger(c.size) && c.size < st.size;

const offsetWithin = (offset, size) => Number.isSafeInteger(offset) && offset >= 0 && offset <= size;

// A last full scan in the future (a skewed clock) does not count as recent either.
function recentFullScan(fullAt, now) {
  if (!Number.isFinite(fullAt) || fullAt > now) return false;
  return now - fullAt < FULL_SCAN_MAX_AGE_MS;
}

function recordMatches(c, ctx) {
  const checks = [
    () => sameFile(c, ctx),
    () => grewSince(c, ctx.st),
    () => offsetWithin(c.offset, c.size),
    () => recentFullScan(c.fullAt, ctx.now),
    () => sameShape(c.state, ctx.fresh),
    () => c.sum === recordSum(c),
  ];
  return checks.every(check => check());
}

// Any failure here, however the record is malformed, means a full scan, never a lost result.
// ctx: { st, fd, code, fresh, now }. The tail is checked by the caller, against the bytes it reduces.
function loadCache(cacheFile, ctx) {
  try {
    const c = JSON.parse(readCacheFile(cacheFile));
    if (!c || !recordMatches(c, ctx)) return null;
    return sha(readAt(ctx.fd, 0, Math.min(FINGERPRINT_BYTES, c.offset))) === c.head ? c : null;
  } catch {
    return null;
  }
}

const CACHE_NAME_RE = /^[a-z][a-z0-9-]*-[0-9a-f]{32}\.json$/;
const TMP_NAME_RE = /^[a-z][a-z0-9-]*-[0-9a-f]{32}\.json\.\d+\.[0-9a-f]{8}\.tmp$/;
const PRUNE_EVERY_MS = 3600 * 1000;
const PRUNE_MAX_ENTRIES = 64;
const TMP_MAX_AGE_MS = 60 * 1000;
const STAMP_CLOCK_SLACK_MS = 60 * 1000;

// A real directory (not a symlink), created if missing, owned by this user and writable by no
// one else. Windows reports no uid and synthesizes mode bits, so neither is checked there.
function ownDirectory(d, uid) {
  let st;
  try { st = fs.lstatSync(d); } catch { fs.mkdirSync(d, { recursive: true, mode: 0o700 }); st = fs.lstatSync(d); }
  if (!st.isDirectory()) return false;
  return uid === null || (st.uid === uid && (st.mode & 0o022) === 0);
}

// The cache directory and its parent must both be own directories, so no read, write or prune
// is redirected through a link planted in them and no other account can replace a record.
// Accepted residual: the data home above them may itself be a link (a dotfiles setup), and
// it is the user's own.
function cacheDirUsable(dir) {
  const uid = typeof process.getuid === 'function' ? process.getuid() : null;
  try {
    // Parent first: never create inside a link.
    if (!ownDirectory(path.dirname(dir), uid) || !ownDirectory(dir, uid)) return false;
    // A record this run could not replace must not be read again either.
    fs.accessSync(dir, fs.constants.W_OK | fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

// Due an hour after the last sweep. A stamp dated well in the future (a clock set back) is due
// too; the slack covers file times that run slightly ahead of Date.now().
function sweepDue(stamp) {
  let age;
  try { age = Date.now() - fs.lstatSync(stamp).mtimeMs; } catch { return true; }
  return age <= -STAMP_CLOCK_SLACK_MS || age >= PRUNE_EVERY_MS;
}

const ownName = n => CACHE_NAME_RE.test(n) || TMP_NAME_RE.test(n);

// The PRUNE_MAX_ENTRIES smallest own names after the cursor, without holding the whole listing.
function nextBatch(dir, cursor) {
  const names = [];
  let more = false;
  const d = fs.opendirSync(dir);
  try {
    for (let e; (e = d.readSync()) !== null;) {
      if (e.name > cursor && ownName(e.name)) names.push(e.name);
      if (names.length > 2 * PRUNE_MAX_ENTRIES) { names.sort(); names.length = PRUNE_MAX_ENTRIES; more = true; }
    }
  } finally {
    d.closeSync();
  }
  names.sort();
  if (names.length > PRUNE_MAX_ENTRIES) { names.length = PRUNE_MAX_ENTRIES; more = true; }
  return { names, more };
}

// Replaced, never written through: a link at the stamp's name is swapped out, not followed.
function writeStamp(stamp, cursor) {
  const tmp = `${stamp}.${process.pid}.${crypto.randomBytes(4).toString('hex')}`;
  try {
    fs.writeFileSync(tmp, cursor, { mode: 0o600, flag: 'wx' });
    fs.renameSync(tmp, stamp);
  } catch (err) {
    try { fs.unlinkSync(tmp); } catch { /* already gone */ }
    throw err;
  }
}

// How makeRecord's JSON starts. A sweep reads only this much of each record, since one can be
// 8 MB; the longest path, escaped, fits.
const RECORD_START_BYTES = 64 * 1024;
const RECORD_START_RE = /^\{(?:"code":"[0-9a-f]+",)?"transcript":("(?:[^"\\]|\\.)*")/;

// A record whose transcript is gone, or whose start cannot be read, is no use to any session.
function orphaned(p) {
  let t = null;
  try { t = JSON.parse(RECORD_START_RE.exec(readCacheFile(p, RECORD_START_BYTES))[1]); } catch { /* unreadable */ }
  return typeof t !== 'string' || !fs.existsSync(t);
}

function pruneEntry(p, isTmp, now) {
  const st = fs.lstatSync(p);
  if (!st.isFile()) return;
  const stale = isTmp ? st.mtimeMs < now - TMP_MAX_AGE_MS : st.mtimeMs < now - CACHE_MAX_AGE_MS || orphaned(p);
  if (stale) fs.unlinkSync(p);
}

// Drops this module's own cache files untouched for two weeks or whose transcript is gone,
// and temporary copies a killed writer left behind. A sweep runs on a cache write at most once
// an hour and reads at most PRUNE_MAX_ENTRIES records, continuing in name order from where the
// previous sweep stopped (the cursor is kept in the stamp), so one Stop never pays for the
// whole directory beyond listing it, and every record is checked once every ceil(N / 64)
// sweeps for N records. Never deletes a symlink's target.
function pruneOld(dir) {
  const stamp = dir + path.sep + '.pruned';
  if (!sweepDue(stamp)) return;
  let cursor = readCacheFile(stamp) || '';
  if (!ownName(cursor)) cursor = '';
  let batch;
  try {
    batch = nextBatch(dir, cursor);
    writeStamp(stamp, batch.more ? batch.names[batch.names.length - 1] : '');
  } catch {
    return;
  }
  const now = Date.now();
  for (const n of batch.names) {
    try { pruneEntry(dir + path.sep + n, TMP_NAME_RE.test(n), now); } catch { /* best effort */ }
  }
}

function saveCache(dir, cacheFile, record) {
  pruneOld(dir);
  const tmp = `${cacheFile}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.tmp`;
  try {
    record.sum = recordSum(record);
    const json = JSON.stringify(record);
    // A record the reader would refuse is replaced by a stub no run accepts, so an older
    // record cannot be picked up again after this run found it out of date.
    const out = Buffer.byteLength(json) > CACHE_MAX_BYTES ? '{"oversized":true}' : json;
    fs.writeFileSync(tmp, out, { mode: 0o600, flag: 'wx' });
    fs.renameSync(tmp, cacheFile);
  } catch {
    // Never leave the copy, and never leave the old record either: this run may have found it
    // out of date. At worst a concurrent run's fresh record goes too, which costs one full scan.
    try { fs.unlinkSync(tmp); } catch { /* already gone */ }
    try { fs.unlinkSync(cacheFile); } catch { /* none */ }
  }
}

// The cache key for this transcript and caller, and whether a cache may be used at all.
function cacheIdentity(transcriptPath, opts) {
  let code = null;
  try { code = codeHash([opts.callerFile, ...(opts.deps || []), __filename]); } catch { /* no cache identity: scan without a cache */ }
  // Claude Code passes an absolute transcript path; the key only has to be stable for it.
  const key = crypto.createHash('sha256').update(String(transcriptPath)).digest('hex').slice(0, 32);
  // A relative path names a different file from another project's directory, so only an
  // absolute one (what Claude Code passes) is cached and checked by the prune.
  const usable = code !== null && path.isAbsolute(String(transcriptPath)) && cacheDirUsable(opts.cacheDir);
  return { code, usable, cacheFile: `${opts.cacheDir}${path.sep}${opts.name}-${key}.json` };
}

// One read covers the cached tail and everything after it, so the tail check, the reduction
// and the new fingerprints all come from the same bytes. A changed tail drops the record.
function readFrom(fd, size, cached) {
  if (cached) {
    const start = cached.offset - Math.min(FINGERPRINT_BYTES, cached.offset);
    const buf = readAt(fd, start, size - start);
    if (sha(buf.subarray(0, cached.offset - start)) === cached.tail) return { cached, start, buf };
  }
  return { cached: null, start: 0, buf: readAt(fd, 0, size) };
}

// Where the piece starting at start ends: after the last newline within PIECE_BYTES, or after the
// first one when a single line is longer than that. data ends in a newline.
function pieceEnd(data, start) {
  const last = data.lastIndexOf(NEWLINE, start + PIECE_BYTES - 1);
  return (last >= start ? last : data.indexOf(NEWLINE, start)) + 1;
}

// The text of bytes, or '' for a single line too long for a Node string: it can never be parsed, so
// it is skipped, as an unparsable line is, instead of costing the whole scan.
function textOf(bytes) {
  try {
    return bytes.toString('utf8');
  } catch (err) {
    if (err.code !== 'ERR_STRING_TOO_LONG') throw err;
    return '';
  }
}

// Reduces the complete lines in data; returns the byte length they cover. In pieces, since Node
// refuses a string over about 512 MB and some transcripts are larger (#1737).
// shortcut: the file is still read into one buffer, and a read over 2 GB fails; read it in pieces
// too if transcripts come near that (the largest seen is about 1 GB).
function reduceComplete(data, state, reduce) {
  const end = data.lastIndexOf(NEWLINE) + 1;
  const whole = data.subarray(0, end);
  for (let start = 0, next; start < end; start = next) {
    next = pieceEnd(whole, start);
    // A newline byte never occurs inside a multi-byte UTF-8 sequence, so splitting here is safe.
    const complete = textOf(whole.subarray(start, next)).split('\n');
    complete.pop();   // the empty string after the final newline
    for (const line of complete) reduce(state, line);
  }
  return end;
}

// Also when only the size moved (a partial line), so the next run compares against it.
const needsSave = (cached, size, newOffset) => !cached || newOffset !== cached.offset || size !== cached.size;

// Where the reduction resumes: the cached offset and state, or the start with a fresh state.
const resumePoint = (read, fresh) => (read.cached ? read.cached : { offset: 0, state: fresh });

// The record is written only for a usable cache, and only when this run moved it.
function persist(opts, r) {
  if (!r.id.usable || !needsSave(r.read.cached, r.st.size, r.newOffset)) return;
  saveCache(opts.cacheDir, r.id.cacheFile, makeRecord(r));
}

// code, then transcript, come first: RECORD_START_RE reads them there.
function makeRecord(r) {
  const len = Math.min(FINGERPRINT_BYTES, r.newOffset);
  // A head shorter than FINGERPRINT_BYTES grows with the offset; buf starts at 0 whenever it can.
  const head = r.read.start === 0 ? sha(r.read.buf.subarray(0, len)) : r.read.cached.head;
  const tail = sha(r.read.buf.subarray(r.newOffset - len - r.read.start, r.newOffset - r.read.start));
  // Carried forward, so overlapping runs cannot extend it.
  const fullAt = r.read.cached ? r.read.cached.fullAt : r.now;
  return { code: r.id.code, transcript: String(r.transcriptPath), dev: r.st.dev, ino: r.st.ino, size: r.st.size, offset: r.newOffset, fullAt, head, tail, state: r.state };
}

const loadUsableCache = (id, ctx) => (id.usable ? loadCache(id.cacheFile, ctx) : null);

/**
 * Reduce a transcript's lines into a state, reading only what was appended since the
 * cached run. Returns the state, or null when the transcript is missing, unreadable or
 * not a regular file. It is opened non-blocking, so a FIFO cannot hang the caller.
 *
 * opts.cacheDir   directory for cache files (the user's own data dir, never a shared tmp)
 * opts.name       the caller's name, part of the cache file name; must match /^[a-z][a-z0-9-]*$/
 * opts.callerFile the caller's __filename, hashed with this file to key the cache
 * opts.deps       optional files of helpers the reducer calls, hashed too
 * opts.init()     a fresh state of numbers, strings and string arrays (a cached state must match its shape)
 * opts.reduce(state, line)  folds one line (without its newline) into state, in place
 *
 * A final line without its newline is reduced into the state after it is cached, so it
 * counts in this result only, as a full read would, and is read again once complete.
 *
 * An exception from opts.reduce is thrown to the caller: it is not an unreadable transcript.
 */
function scanTranscript(transcriptPath, opts) {
  let fd;
  let reducing = false;
  const reduce = (state, line) => { reducing = true; opts.reduce(state, line); reducing = false; };
  try {
    fd = fs.openSync(transcriptPath, TRANSCRIPT_OPEN_FLAGS);
    const st = fs.fstatSync(fd);
    if (!st.isFile() || !NAME_RE.test(opts.name)) return null;
    const id = cacheIdentity(transcriptPath, opts);
    const now = Date.now();
    const fresh = opts.init();
    const loaded = loadUsableCache(id, { st, fd, code: id.code, fresh, now });
    const read = readFrom(fd, st.size, loaded);
    const { offset, state } = resumePoint(read, fresh);
    const data = read.buf.subarray(offset - read.start);
    const end = reduceComplete(data, state, reduce);
    persist(opts, { id, transcriptPath, st, read, newOffset: offset + end, now, state });
    // The state is already saved, so the unterminated last line can go straight into it.
    if (end < data.length) reduce(state, textOf(data.subarray(end)));
    return state;
  } catch (err) {
    if (reducing) throw err;
    return null;
  } finally {
    closeQuietly(fd);
  }
}

module.exports = { scanTranscript };
