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
 *   - the same file (device and inode), either grown since the record was written or
 *     the same size with the same modification time;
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
const CACHE_MAX_BYTES = 1024 * 1024;
const NAME_RE = /^[a-z][a-z0-9-]*$/;
const CACHE_MAX_AGE_MS = 14 * 24 * 3600 * 1000;
const NEWLINE = 0x0a;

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

// Opened non-blocking and without following a symlink, and read only if it is a small regular
// file: a FIFO or device planted at the cache path must not hang the hook.
function readCacheFile(cacheFile) {
  let fd;
  try {
    fd = fs.openSync(cacheFile, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK || 0) | (fs.constants.O_NOFOLLOW || 0));
    const st = fs.fstatSync(fd);
    if (!st.isFile() || st.size > CACHE_MAX_BYTES) return null;
    return readAt(fd, 0, st.size).toString('utf8');   // never past the size checked, even if it grows
  } catch {
    return null;
  } finally {
    if (fd !== undefined) try { fs.closeSync(fd); } catch { /* nothing to clean up */ }
  }
}

// The cached state must have the shape of a fresh one: same keys, same kinds, finite numbers.
function sameShape(state, fresh) {
  if (!state || typeof state !== 'object' || Array.isArray(state)) return false;
  return Object.keys(fresh).every(k => {
    const v = state[k], f = fresh[k];
    if (Array.isArray(f)) return Array.isArray(v) && v.every(x => typeof x === 'string');
    if (typeof f === 'number') return Number.isFinite(v);
    return typeof v === typeof f;
  });
}

// Catches a record edited or damaged after it was written. Not a signature: a writer able to
// recompute it can also edit the hooks' own outputs in the same home.
const recordSum = c => sha(JSON.stringify([c.code, c.transcript, c.dev, c.ino, c.size, c.mtimeMs, c.offset, c.fullAt, c.head, c.tail, c.state]));

// Any failure here, however the record is malformed, means a full scan, never a lost result.
function loadCache(cacheFile, st, fd, code, fresh, now) {
  try {
    const c = JSON.parse(readCacheFile(cacheFile));
    if (!c || c.code !== code || c.dev !== st.dev || c.ino !== st.ino) return null;
    if (!Number.isSafeInteger(c.offset) || c.offset < 0 || c.offset > st.size) return null;
    // Shrunk, or rewritten in place without growing: the modification time tells.
    if (!Number.isSafeInteger(c.size) || c.size > st.size) return null;
    if (c.size === st.size && c.mtimeMs !== st.mtimeMs) return null;
    // Also a time in the future, so a skewed clock cannot keep a record forever.
    if (!Number.isFinite(c.fullAt) || c.fullAt > now || now - c.fullAt >= FULL_SCAN_MAX_AGE_MS) return null;
    if (!sameShape(c.state, fresh) || c.sum !== recordSum(c)) return null;
    // The tail is checked by the caller, against the same buffer it reduces.
    return sha(readAt(fd, 0, Math.min(FINGERPRINT_BYTES, c.offset))) === c.head ? c : null;
  } catch {
    return null;
  }
}

const CACHE_NAME_RE = /^[a-z][a-z0-9-]*-[0-9a-f]{32}\.json$/;
const TMP_NAME_RE = /^[a-z][a-z0-9-]*-[0-9a-f]{32}\.json\.\d+\.[0-9a-f]{8}\.tmp$/;
const PRUNE_EVERY_MS = 3600 * 1000;
const PRUNE_MAX_ENTRIES = 64;
const TMP_MAX_AGE_MS = 60 * 1000;

// The cache directory and its parent are used only when both are real directories (not
// symlinks) owned by this user and writable by no one else, so no read, write or prune is
// redirected through a link planted in them and no other account can replace a record.
// Accepted residual: the data home above them may itself be a link (a dotfiles setup), and
// it is the user's own.
function cacheDirUsable(dir) {
  const uid = typeof process.getuid === 'function' ? process.getuid() : null;
  try {
    for (const d of [path.dirname(dir), dir]) {   // parent first: never create inside a link
      let st;
      try { st = fs.lstatSync(d); } catch { fs.mkdirSync(d, { recursive: true, mode: 0o700 }); st = fs.lstatSync(d); }
      // Windows reports no uid and synthesizes mode bits, so neither is checked there.
      if (!st.isDirectory() || (uid !== null && (st.uid !== uid || (st.mode & 0o022)))) return false;
    }
    // A record this run could not replace (say, after a full scan that corrected it) must not
    // be read again either.
    fs.accessSync(dir, fs.constants.W_OK | fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

// Drops this module's own cache files untouched for two weeks or whose transcript is gone,
// and temporary copies a killed writer left behind. A sweep runs on a cache write at most once
// an hour and reads at most PRUNE_MAX_ENTRIES records, continuing in name order from where the
// previous sweep stopped (the cursor is kept in the stamp), so one Stop never pays for the
// whole directory beyond listing it, and every record is checked once every ceil(N / 64)
// sweeps for N records. Never deletes a symlink's target.
function pruneOld(dir) {
  const stamp = dir + path.sep + '.pruned';
  try {
    // A stamp dated well in the future (a clock set back) does not hold the sweep off either;
    // a minute of slack covers file times that run slightly ahead of Date.now().
    const age = Date.now() - fs.lstatSync(stamp).mtimeMs;
    if (age > -60 * 1000 && age < PRUNE_EVERY_MS) return;
  } catch { /* never pruned */ }
  let cursor = readCacheFile(stamp) || '';
  if (!CACHE_NAME_RE.test(cursor) && !TMP_NAME_RE.test(cursor)) cursor = '';
  // The PRUNE_MAX_ENTRIES smallest names after the cursor, without holding the whole listing.
  let names = [], more = false, d;
  try {
    d = fs.opendirSync(dir);
    for (let e; (e = d.readSync()) !== null;) {
      const n = e.name;
      if (n <= cursor || !(CACHE_NAME_RE.test(n) || TMP_NAME_RE.test(n))) continue;
      names.push(n);
      if (names.length > 2 * PRUNE_MAX_ENTRIES) { names.sort(); names.length = PRUNE_MAX_ENTRIES; more = true; }
    }
    names.sort();
    if (names.length > PRUNE_MAX_ENTRIES) { names.length = PRUNE_MAX_ENTRIES; more = true; }
    // Replaced, never written through: a link at the stamp's name is swapped out, not followed.
    const tmp = `${stamp}.${process.pid}.${crypto.randomBytes(4).toString('hex')}`;
    try {
      fs.writeFileSync(tmp, more ? names[names.length - 1] : '', { mode: 0o600, flag: 'wx' });
      fs.renameSync(tmp, stamp);
    } catch (err) {
      try { fs.unlinkSync(tmp); } catch { /* already gone */ }
      throw err;
    }
  } catch {
    return;
  } finally {
    if (d) try { d.closeSync(); } catch { /* nothing to clean up */ }
  }
  const now = Date.now();
  const cutoff = now - CACHE_MAX_AGE_MS;
  for (const n of names) {
    const tmp = TMP_NAME_RE.test(n);
    const p = dir + path.sep + n;
    try {
      const st = fs.lstatSync(p);
      if (!st.isFile()) continue;
      if (tmp) {
        if (st.mtimeMs < now - TMP_MAX_AGE_MS) fs.unlinkSync(p);
        continue;
      }
      let orphan = false;
      if (st.mtimeMs >= cutoff) {
        // A record that cannot be read is no use to any session and is dropped too.
        let t = null;
        try { t = JSON.parse(readCacheFile(p)).transcript; } catch { /* unreadable */ }
        orphan = typeof t !== 'string' || !fs.existsSync(t);
      }
      if (st.mtimeMs < cutoff || orphan) fs.unlinkSync(p);
    } catch { /* best effort */ }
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

/**
 * Reduce a transcript's lines into a state, reading only what was appended since the
 * cached run. Returns the state, or null when the transcript is missing, unreadable or
 * not a regular file. It is opened non-blocking, so a FIFO cannot hang the caller.
 *
 * opts.cacheDir   directory for cache files (the user's own data dir, never a shared tmp)
 * opts.name       the caller's name, part of the cache file name
 * opts.callerFile the caller's __filename, hashed with this file to key the cache
 * opts.deps       optional files of helpers the reducer calls, hashed too
 * opts.name       must match /^[a-z][a-z0-9-]*$/
 * opts.init()     a fresh state of numbers, strings and string arrays (a cached state must match its shape)
 * opts.reduce(state, line)  folds one line (without its newline) into state, in place
 *
 * A final line without its newline is reduced into the state after it is cached, so it
 * counts in this result only, as a full read would, and is read again once complete.
 */
function scanTranscript(transcriptPath, opts) {
  let fd;
  try {
    fd = fs.openSync(transcriptPath, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK || 0));
    const st = fs.fstatSync(fd);
    if (!st.isFile()) return null;

    if (!NAME_RE.test(opts.name)) return null;
    let code = null;
    try { code = codeHash([opts.callerFile, ...(opts.deps || []), __filename]); } catch { /* no cache identity: scan without a cache */ }
    // Claude Code passes an absolute transcript path; the key only has to be stable for it.
    const key = crypto.createHash('sha256').update(String(transcriptPath)).digest('hex').slice(0, 32);
    const cacheFile = `${opts.cacheDir}${path.sep}${opts.name}-${key}.json`;
    const fresh = opts.init();
    // A relative path names a different file from another project's directory, so only an
    // absolute one (what Claude Code passes) is cached and checked by the prune.
    const usable = code !== null && path.isAbsolute(String(transcriptPath)) && cacheDirUsable(opts.cacheDir);
    const now = Date.now();
    let cached = usable ? loadCache(cacheFile, st, fd, code, fresh, now) : null;
    // One read covers the cached tail and everything after it, so the tail check, the reduction
    // and the new fingerprints all come from the same bytes.
    let start = cached ? cached.offset - Math.min(FINGERPRINT_BYTES, cached.offset) : 0;
    let buf = readAt(fd, start, st.size - start);
    if (cached && sha(buf.subarray(0, cached.offset - start)) !== cached.tail) {
      cached = null;
      start = 0;
      buf = readAt(fd, 0, st.size);
    }
    const offset = cached ? cached.offset : 0;
    const state = cached ? cached.state : fresh;

    const data = buf.subarray(offset - start);
    const end = data.lastIndexOf(NEWLINE) + 1;   // bytes up to the last complete line
    // A newline byte never occurs inside a multi-byte UTF-8 sequence, so splitting here is safe.
    const complete = data.subarray(0, end).toString('utf8').split('\n');
    complete.pop();   // the empty string after the final newline
    for (const line of complete) opts.reduce(state, line);
    const newOffset = offset + end;

    // Also when only the size or modification time moved (a partial line), so the next run
    // compares against what this one saw.
    if (usable && (!cached || newOffset !== offset || st.size !== cached.size || st.mtimeMs !== cached.mtimeMs)) {
      const len = Math.min(FINGERPRINT_BYTES, newOffset);
      // A head shorter than FINGERPRINT_BYTES grows with the offset; buf starts at 0 whenever it can.
      const head = start === 0 ? sha(buf.subarray(0, len)) : cached.head;
      const tail = sha(buf.subarray(newOffset - len - start, newOffset - start));
      const fullAt = cached ? cached.fullAt : now;   // carried forward, so overlapping runs cannot extend it
      saveCache(opts.cacheDir, cacheFile, { code, transcript: String(transcriptPath), dev: st.dev, ino: st.ino, size: st.size, mtimeMs: st.mtimeMs, offset: newOffset, fullAt, head, tail, state });
    }

    // The state is already saved, so the unterminated last line can go straight into it.
    if (end < data.length) opts.reduce(state, data.subarray(end).toString('utf8'));
    return state;
  } catch {
    return null;
  } finally {
    if (fd !== undefined) try { fs.closeSync(fd); } catch { /* nothing to clean up */ }
  }
}

module.exports = { scanTranscript };
