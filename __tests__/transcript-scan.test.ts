import { describe, it, expect, afterAll } from 'vitest';
import { spawnSync } from 'node:child_process';
import { statSync, mkdtempSync, mkdirSync, writeFileSync, appendFileSync, readFileSync, readdirSync, existsSync, renameSync, unlinkSync, symlinkSync, linkSync, utimesSync, lutimesSync, chmodSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { createHash } from 'node:crypto';
import { join, basename } from 'node:path';

// #1336: the Stop hooks read only what was appended since their last run. These tests hold the
// incremental result to the full-scan result: any difference is a bug, whatever the speed gain.
const records = (d: string) => readdirSync(d).filter(n => n.endsWith('.json'));
const ROOT = join(__dirname, '..');
const COST = join(ROOT, 'scripts', 'hooks', 'cost-tracker.js');
const SESSION_END = join(ROOT, 'scripts', 'hooks', 'session-end.js');
const SID = '0123abcd-0000-4000-8000-00000000beef';

const homes: string[] = [];
afterAll(() => { for (const h of homes) rmSync(h, { recursive: true, force: true }); });
function newHome(): string {
  const h = mkdtempSync(join(tmpdir(), 'transcript-scan-'));
  homes.push(h);
  return h;
}
const posix = process.platform !== 'win32';   // mkfifo, symlinks and mode bits

function cachePath(home: string, name: string, transcript: string): string {
  const key = createHash('sha256').update(transcript).digest('hex').slice(0, 32);
  return join(home, '.claude', 'cache', 'transcript-scan', name + '-' + key + '.json');
}

function runHook(hook: string, home: string, transcript: string) {
  const env: Record<string, string | undefined> = { ...process.env, HOME: home, USERPROFILE: home, TMPDIR: join(home, 'tmp'), ECC_AGENT_DATA_HOME: join(home, '.claude') };
  for (const k of ['ECC_HOOK_PROFILE', 'ECC_DRY_RUN', 'ECC_DISABLED_HOOKS', 'CLAUDE_TRANSCRIPT_PATH']) delete env[k];
  const input = JSON.stringify({ session_id: 's1336', transcript_path: transcript, hook_event_name: 'Stop' });
  const res = spawnSync(process.execPath, [hook], { input, env, cwd: home, encoding: 'utf8', timeout: 10000, killSignal: 'SIGKILL' });
  expect(res.error).toBeUndefined();
  expect(res.status).toBe(0);
  return res;
}

function lastCostRow(home: string) {
  const rows = readFileSync(join(home, '.claude', 'metrics', 'costs.jsonl'), 'utf8').trim().split('\n');
  // timestamp and transcript_path differ between the two homes by construction.
  const { timestamp, transcript_path, ...rest } = JSON.parse(rows[rows.length - 1]);
  return rest;
}

function summaryBlock(home: string): string {
  const dir = join(home, '.claude', 'session-data');
  const f = readdirSync(dir).find(n => n.endsWith('-0000beef-session.tmp'));
  if (!f) return '';
  const text = readFileSync(join(dir, f), 'utf8');
  const m = text.match(/<!-- ECC:SUMMARY:START -->[\s\S]*?<!-- ECC:SUMMARY:END -->/);
  return m ? m[0] : '(no summary)';
}

function cacheFiles(home: string): string[] {
  const dir = join(home, '.claude', 'cache', 'transcript-scan');
  return existsSync(dir) ? records(dir) : [];
}

// A deterministic mix of every line shape the reducers handle, including ones they must skip.
function lines(n: number, seed: number): string[] {
  let x = seed;
  const rnd = () => (x = (x * 1103515245 + 12345) % 2147483648) / 2147483648;
  const models = ['claude-opus-5-5', 'claude-haiku-5-5', 'claude-sonnet-4-6', 'unknown'];
  const out: string[] = [];
  for (let i = 0; i < n; i++) {
    const r = rnd();
    const usage = { input_tokens: Math.floor(rnd() * 200000), output_tokens: Math.floor(rnd() * 4000), cache_creation_input_tokens: Math.floor(rnd() * 5000), cache_read_input_tokens: Math.floor(rnd() * 90000) };
    const model = models[Math.floor(rnd() * models.length)];
    if (r < 0.25) out.push(JSON.stringify({ type: 'user', message: { role: 'user', content: 'task ' + seed + '-' + i + ' ünïcödé ☃' } }));
    else if (r < 0.6) out.push(JSON.stringify({ type: 'assistant', message: { id: 'msg_' + (i >> 2), model, usage, content: [{ type: 'tool_use', name: ['Edit', 'Write', 'Bash', 'T' + (i % 27)][i % 4], input: { file_path: '/f/' + (i % 41) + '.js' } }] } }));
    else if (r < 0.7) out.push(JSON.stringify({ tool_name: 'direct' + (i % 25), tool_input: { file_path: '/d/' + i + '.ts' } }));
    else if (r < 0.75) out.push('{not json');
    else if (r < 0.8) out.push('null');
    else if (r < 0.85) out.push('');
    else out.push(JSON.stringify({ type: 'assistant', message: { model, usage } }));
  }
  return out;
}

const text = (ls: string[]) => ls.map(l => l + '\n').join('');

// The hook's result on a copy of the transcript in a new home: a full scan, with no cache.
function fullScan(hook: string, read: (home: string) => unknown, transcript: string) {
  const home = newHome();
  const copy = join(home, SID + '.jsonl');
  writeFileSync(copy, readFileSync(transcript));
  runHook(hook, home, copy);
  return read(home);
}

// Each test spawns the hooks many times; the default 5 s is tight on a loaded machine.
describe('incremental Stop-hook transcript scan (#1336)', { timeout: 60000 }, () => {
  for (const [name, hook, read] of [
    ['cost-tracker', COST, lastCostRow],
    ['session-end', SESSION_END, summaryBlock],
  ] as const) {
    it(name + ': runs across appends equal one full scan, including a final line without its newline', () => {
      const inc = newHome();
      const transcript = join(inc, SID + '.jsonl');
      const all = lines(400, 7);
      writeFileSync(transcript, '');
      const steps = [0, 37, 38, 150, 151, 399, 400];
      for (let s = 1; s < steps.length; s++) {
        const chunk = text(all.slice(steps[s - 1], steps[s]));
        // Write the step's last line in two parts, the hook running on each. Odd steps cut it just
        // before its newline (a complete record not yet terminated), even ones inside the record.
        const cut = chunk.length - (s % 2 ? 1 : 7);
        appendFileSync(transcript, chunk.slice(0, cut));
        runHook(hook, inc, transcript);
        expect(read(inc)).toEqual(fullScan(hook, read, transcript));
        appendFileSync(transcript, chunk.slice(cut));
        runHook(hook, inc, transcript);

        expect(read(inc)).toEqual(fullScan(hook, read, transcript));
      }
      expect(cacheFiles(inc)).toHaveLength(1);
    });

    it(name + ': reads only what was appended, so its cached state is accepted', () => {
      const home = newHome();
      const transcript = join(home, SID + '.jsonl');
      const all = lines(400, 7);
      const fullAt = () => JSON.parse(readFileSync(cachePath(home, name, transcript), 'utf8')).fullAt;
      writeFileSync(transcript, text(all.slice(0, 390)));
      runHook(hook, home, transcript);
      const first = fullAt();
      appendFileSync(transcript, text(all.slice(390)));
      runHook(hook, home, transcript);
      expect(fullAt()).toBe(first);   // renewed by a full scan
    });

    it(name + ': rescans fully when the transcript is replaced or rewritten', () => {
      const home = newHome();
      const transcript = join(home, SID + '.jsonl');
      writeFileSync(transcript, text(lines(120, 3)));
      runHook(hook, home, transcript);

      // A new file at the same path (new inode), longer than the cached offset.
      const other = join(home, 'other.jsonl');
      writeFileSync(other, text(lines(200, 11)));
      renameSync(other, transcript);
      runHook(hook, home, transcript);
      expect(read(home)).toEqual(fullScan(hook, read, transcript));

      // The same file rewritten in place (same inode, longer): its first bytes change.
      writeFileSync(transcript, text(lines(300, 19)));
      runHook(hook, home, transcript);
      expect(read(home)).toEqual(fullScan(hook, read, transcript));

      // Rewritten in place again, keeping the first line: only the bytes before the offset change.
      const keep = lines(300, 19);
      writeFileSync(transcript, text([keep[0], ...lines(400, 23)]));
      runHook(hook, home, transcript);
      expect(read(home)).toEqual(fullScan(hook, read, transcript));
    });
  }

  it('session-end: lists what the user asked, not harness notices', () => {
    const home = newHome();
    const transcript = join(home, SID + '.jsonl');
    const user = (content: unknown, extra = {}) => JSON.stringify({ type: 'user', message: { role: 'user', content }, ...extra });
    const tool = JSON.stringify({ type: 'assistant', message: { content: [{ type: 'tool_use', name: 'Bash', input: {} }] } });
    const noise = [
      user('compacted text', { isCompactSummary: true }),
      user('skill body', { isMeta: true }),
      user('Another Claude session sent a message', { isMeta: true, promptSource: 'system', origin: { kind: 'peer' } }),
      user('<task-notification>x</task-notification>', { promptSource: 'system', origin: { kind: 'task-notification' } }),
      user('message from the coordinator', { isMeta: true, origin: { kind: 'coordinator' } }),
      ...['<local-command-stdout>x</local-command-stdout>', '<bash-stdout>x</bash-stdout><bash-stderr></bash-stderr>', '[Request interrupted by user]', '[Request interrupted by user for tool use]'].map(t => user(t)),
    ];
    writeFileSync(transcript, text([...noise, tool]));
    runHook(SESSION_END, home, transcript);
    expect(summaryBlock(home)).toMatch(/### Tasks\n\n[\s\S]*Bash/);   // nothing asked, but the tools are still recorded
    writeFileSync(transcript, text([user('<bash-input>date</bash-input>'), user('<bash-stdout>noon</bash-stdout>')]));
    runHook(SESSION_END, home, transcript);   // no source seen yet: the output is dropped once there is one
    appendFileSync(transcript, text([
      user('fix the login', { promptSource: 'typed', origin: { kind: 'human' } }), ...noise,
      user('<bash-stdout> is shown twice', { promptSource: 'typed' }),   // typed, whatever it starts with
      user([{ type: 'text', text: 'then the logout' }], { promptSource: 'queued' }),
      user('from a channel', { isMeta: true, origin: { kind: 'channel' } }),
      user('no source but human', { origin: { kind: 'human' } }),
      user('<command-name>/pr-grind</command-name>'),
      user('<bash-input>ls</bash-input>'),
    ]));
    runHook(SESSION_END, home, transcript);
    expect(summaryBlock(home)).toContain('### Tasks\n- <bash-input>date</bash-input>\n- fix the login\n- <bash-stdout> is shown twice\n- then the logout\n- from a channel\n- no source but human\n- <command-name>/pr-grind</command-name>\n- <bash-input>ls</bash-input>\n\n### Stats\n- Total user messages: 8\n');

    // Nothing is left once the first source arrives: the earlier list is replaced, not kept.
    const quiet = join(home, 'quiet', SID + '.jsonl');
    mkdirSync(join(home, 'quiet'));
    writeFileSync(quiet, text([user('[Request interrupted by user]')]));
    runHook(SESSION_END, home, quiet);
    expect(summaryBlock(home)).toContain('- [Request interrupted by user]');
    appendFileSync(quiet, text([user([{ type: 'image', source: {} }], { promptSource: 'typed' })]));   // no text of its own
    runHook(SESSION_END, home, quiet);
    expect(summaryBlock(home)).toContain('Total user messages: 0');

    // An older session resumed by a version that names sources keeps what was asked before.
    const resumed = join(home, 'resumed', SID + '.jsonl');
    mkdirSync(join(home, 'resumed'));
    writeFileSync(resumed, text([user('fix the login'), user('<bash-stdout>done</bash-stdout>')]));
    runHook(SESSION_END, home, resumed);
    appendFileSync(resumed, text([...noise, user('then the logout', { promptSource: 'typed' }), user('unmarked after a source')]));
    runHook(SESSION_END, home, resumed);
    expect(summaryBlock(home)).toContain('### Tasks\n- fix the login\n- then the logout\n\n### Stats\n- Total user messages: 2\n');

    // An older transcript names no sources: what it does not mark is kept as it is.
    const old = join(home, 'old', SID + '.jsonl');
    mkdirSync(join(home, 'old'));
    writeFileSync(old, text([user('skill body', { isMeta: true }), user('fix the login'), user('<bash-stdout>done</bash-stdout>then the logout')]));
    runHook(SESSION_END, home, old);
    expect(summaryBlock(home)).toContain('### Tasks\n- fix the login\n- <bash-stdout>done</bash-stdout>then the logout\n\n');
  });

  // Each case changes the already-read region so that exactly one cache guard can see it.
  describe('every cache guard is needed', () => {
    const pad = (c: string) => JSON.stringify({ type: 'progress', data: c.repeat(400) });
    const turn = (n: number) => JSON.stringify({ type: 'assistant', message: { model: 'claude-opus-5-5', usage: { input_tokens: n, output_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 } } });
    function check(first: string[], second: string[], replace: 'rename' | 'in-place') {
      const home = newHome();
      const transcript = join(home, SID + '.jsonl');
      writeFileSync(transcript, text(first));
      runHook(COST, home, transcript);
      if (replace === 'rename') {
        writeFileSync(join(home, 'next.jsonl'), text(second));
        renameSync(join(home, 'next.jsonl'), transcript);
      } else {
        writeFileSync(transcript, text(second));
      }
      runHook(COST, home, transcript);
      expect(lastCostRow(home).input_tokens).toBe(fullScan(COST, lastCostRow, transcript).input_tokens);
    }
    it('a new inode: same first and last bytes, different middle', () => {
      check([pad('x'), turn(1000), pad('y')], [pad('x'), turn(9000), pad('y'), turn(5)], 'rename');
    });
    it('the same inode with different bytes before the offset', () => {
      check([pad('x'), turn(1000), pad('y')], [pad('x'), turn(2000), pad('z'), turn(5)], 'in-place');
    });
    it('the same inode with different first bytes', () => {
      check([turn(1000), pad('x'), pad('y')], [turn(3000), pad('x'), pad('y'), turn(5)], 'in-place');
    });
    it('changed hook code: state from the old reducer is never reused', () => {
      // eslint-disable-next-line @typescript-eslint/no-require-imports
      const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
      const dir = newHome();
      const transcript = join(dir, 't.jsonl');
      writeFileSync(transcript, text(['a', 'b']));
      const caller = join(dir, 'caller.js');
      const opts = (weight: number) => ({ cacheDir: join(dir, 'cache'), name: 'n', callerFile: caller,
        init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n += weight; } });
      writeFileSync(caller, '// v1');
      expect(scanTranscript(transcript, opts(1)).n).toBe(2);
      appendFileSync(transcript, text(['c']));
      writeFileSync(caller, '// v2: every line now weighs 10');
      // The code hash is cached per process, so load a fresh copy of the library to see v2.
      delete require.cache[require.resolve(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'))];
      // eslint-disable-next-line @typescript-eslint/no-require-imports
      const fresh = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
      expect(fresh.scanTranscript(transcript, opts(10)).n).toBe(30);
    });
    it('moving code between the caller and a helper changes the key', () => {
      const dir = newHome();
      const transcript = join(dir, 't.jsonl');
      writeFileSync(transcript, text(['a', 'b']));
      const caller = join(dir, 'caller.js'); const helper = join(dir, 'helper.js');
      const opts = (weight: number) => ({ cacheDir: join(dir, 'cache'), name: 'n', callerFile: caller, deps: [helper],
        init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n += weight; } });
      const load = () => {
        delete require.cache[require.resolve(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'))];
        // eslint-disable-next-line @typescript-eslint/no-require-imports
        return require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
      };
      writeFileSync(caller, '// one\n// two\n'); writeFileSync(helper, '');
      expect(load().scanTranscript(transcript, opts(1)).n).toBe(2);
      appendFileSync(transcript, text(['c']));
      writeFileSync(caller, '// one\n'); writeFileSync(helper, '// two\n');   // same bytes, end to end
      expect(load().scanTranscript(transcript, opts(10)).n).toBe(30);
    });

    it('changed helper code the reducer calls (deps): old state is never reused either', () => {
      // eslint-disable-next-line @typescript-eslint/no-require-imports
      const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
      const dir = newHome();
      const transcript = join(dir, 't.jsonl');
      writeFileSync(transcript, text(['a', 'b']));
      const caller = join(dir, 'caller.js'); writeFileSync(caller, '// unchanged');
      const helper = join(dir, 'helper.js');
      const opts = (weight: number) => ({ cacheDir: join(dir, 'cache'), name: 'n', callerFile: caller, deps: [helper],
        init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n += weight; } });
      writeFileSync(helper, '// v1');
      expect(scanTranscript(transcript, opts(1)).n).toBe(2);
      appendFileSync(transcript, text(['c']));
      expect(scanTranscript(transcript, opts(10)).n).toBe(12);   // unchanged helper: cache used
      appendFileSync(transcript, text(['d']));
      writeFileSync(helper, '// v2');
      delete require.cache[require.resolve(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'))];
      // eslint-disable-next-line @typescript-eslint/no-require-imports
      const fresh = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
      expect(fresh.scanTranscript(transcript, opts(10)).n).toBe(40);
    });

  });

  describe('a damaged or hostile cache costs only a full scan', () => {
    const turn = (n: number) => JSON.stringify({ type: 'assistant', message: { model: 'claude-opus-5-5', usage: { input_tokens: n, output_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 } } });
    function setup() {
      const home = newHome();
      const transcript = join(home, SID + '.jsonl');
      writeFileSync(transcript, text([turn(1000), turn(200)]));
      runHook(COST, home, transcript);
      appendFileSync(transcript, text([turn(30)]));
      return { home, transcript, cache: cachePath(home, 'cost-tracker', transcript) };
    }
    it('a cache whose state has the wrong shape', () => {
      const { home, transcript, cache } = setup();
      const c = JSON.parse(readFileSync(cache, 'utf8'));
      // Re-summed, so only the shape check stands between this record and the totals.
      const bad = { ...c, state: {} };
      bad.sum = createHash('sha256').update(JSON.stringify([bad.code, bad.transcript, bad.dev, bad.ino, bad.size, bad.offset, bad.fullAt, bad.head, bad.tail, bad.state])).digest('hex');
      writeFileSync(cache, JSON.stringify(bad));
      runHook(COST, home, transcript);
      expect(lastCostRow(home).input_tokens).toBe(1230);
    });
    it.skipIf(!posix)('a FIFO at the cache path does not hang the hook', () => {
      const { home, transcript, cache } = setup();
      unlinkSync(cache);
      expect(spawnSync('mkfifo', [cache]).status).toBe(0);
      runHook(COST, home, transcript);   // fails on the 10 s kill if the read blocks
      expect(lastCostRow(home).input_tokens).toBe(1230);
    });
    it('a failed rename leaves no temporary copy behind', () => {
      const home = newHome();
      const transcript = join(home, SID + '.jsonl');
      writeFileSync(transcript, text([turn(4)]));
      mkdirSync(cachePath(home, 'cost-tracker', transcript), { recursive: true, mode: 0o700 });   // a directory at the cache name
      runHook(COST, home, transcript);
      runHook(COST, home, transcript);
      expect(lastCostRow(home).input_tokens).toBe(4);
      expect(readdirSync(join(home, '.claude', 'cache', 'transcript-scan')).filter(n => n.endsWith('.tmp'))).toEqual([]);
    });
    it('the cost-tracker cache keeps no transcript content', () => {
      const home = newHome();
      const transcript = join(home, SID + '.jsonl');
      writeFileSync(transcript, text([JSON.stringify({ type: 'user', message: { role: 'user', content: 'SECRET-PROMPT-TEXT' } }), turn(7)]));
      runHook(COST, home, transcript);
      const raw = readFileSync(cachePath(home, 'cost-tracker', transcript), 'utf8');
      expect(raw).not.toContain('SECRET');
      expect(raw).not.toContain(Buffer.from('SECRET-PROMPT').toString('base64').slice(0, 12));
    });
  });

  it('a complete record whose newline has not arrived yet is counted, and counted once', () => {
    const home = newHome();
    const transcript = join(home, SID + '.jsonl');
    const turn = (n: number) => JSON.stringify({ type: 'assistant', message: { model: 'claude-opus-5-5', usage: { input_tokens: n, output_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 } } });
    const user = JSON.stringify({ type: 'user', message: { role: 'user', content: 'unterminated ask' } });
    writeFileSync(transcript, turn(100) + '\n' + user + '\n' + turn(20));
    runHook(COST, home, transcript);
    runHook(SESSION_END, home, transcript);
    expect(lastCostRow(home).input_tokens).toBe(120);
    appendFileSync(transcript, '\n' + user);
    runHook(SESSION_END, home, transcript);
    expect(summaryBlock(home).match(/unterminated ask/g)).toHaveLength(2);
    appendFileSync(transcript, '\n');
    runHook(COST, home, transcript);
    runHook(SESSION_END, home, transcript);
    expect(lastCostRow(home).input_tokens).toBe(120);
    expect(summaryBlock(home).match(/unterminated ask/g)).toHaveLength(2);
  });

  it.skipIf(!posix)('pruning removes only its own old cache files, and a symlinked cache directory is never used', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const old = (p: string) => { writeFileSync(p, '{}'); utimesSync(p, new Date(2020, 0, 1), new Date(2020, 0, 1)); };
    const own = 'n-' + 'a'.repeat(32) + '.json';
    const opts = (cacheDir: string) => ({ cacheDir, name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n++; } });
    const t1 = join(dir, 't1.jsonl'); writeFileSync(t1, text(['a']));
    const t2 = join(dir, 't2.jsonl'); writeFileSync(t2, text(['b']));

    const cache = join(dir, 'cache'); mkdirSync(cache, { mode: 0o700 });   // whatever the umask
    old(join(cache, own)); old(join(cache, 'settings.json'));
    expect(scanTranscript(t1, opts(cache)).n).toBe(1);
    expect(existsSync(join(cache, own))).toBe(false);
    expect(existsSync(join(cache, 'settings.json'))).toBe(true);

    const victim = join(dir, 'victim'); mkdirSync(victim);
    old(join(victim, own));
    const linked = join(dir, 'linked'); symlinkSync(victim, linked);
    expect(scanTranscript(t2, opts(linked)).n).toBe(1);
    expect(readdirSync(victim)).toEqual([own]);   // not pruned, and no cache record written there

    const victim2 = join(dir, 'victim2'); mkdirSync(victim2);
    old(join(victim2, own));
    const linkedParent = join(dir, 'lp'); symlinkSync(victim2, linkedParent);
    expect(scanTranscript(t2, opts(join(linkedParent, 'transcript-scan'))).n).toBe(1);
    expect(readdirSync(victim2)).toEqual([own]);   // a linked parent is never written through either
  });

  it('a cache record whose transcript is gone is pruned when the next cache file is created', () => {
    const home = newHome();
    const gone = join(home, SID + '.jsonl');
    writeFileSync(gone, text([JSON.stringify({ type: 'user', message: { content: 'a private prompt' } })]));
    runHook(SESSION_END, home, gone);
    const dir = join(home, '.claude', 'cache', 'transcript-scan');
    expect(records(dir).length).toBe(1);
    unlinkSync(gone);
    const mid = join(home, 'mid.jsonl');
    writeFileSync(mid, text([JSON.stringify({ type: 'user', message: { content: 'hi' } })]));
    runHook(SESSION_END, home, mid);
    expect(records(dir).length).toBe(2);   // within the hour since the last prune: not yet
    const leftover = join(dir, basename(cachePath(home, 'session-end', gone)) + '.123.0badf00d.tmp');   // a killed writer's copy
    writeFileSync(leftover, 'a private prompt'); utimesSync(leftover, new Date(2020, 0, 1), new Date(2020, 0, 1));
    utimesSync(join(dir, '.pruned'), new Date(), new Date(Date.now() + 3600 * 1000));   // dated in the future: due all the same
    const next = join(home, 'other.jsonl');
    writeFileSync(next, text([JSON.stringify({ type: 'user', message: { content: 'hi' } })]));
    runHook(SESSION_END, home, next);
    expect(readdirSync(dir).sort()).toEqual(['.pruned', ...[mid, next].map(t => basename(cachePath(home, 'session-end', t)))].sort());
  });

  it.skipIf(!posix)('a cache directory writable by others is not used, and a malformed record costs only a full scan', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    const opts = { cacheDir, name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n++; } };
    const t = join(dir, 't.jsonl'); writeFileSync(t, text(['a']));
    mkdirSync(cacheDir, { recursive: true, mode: 0o700 }); chmodSync(cacheDir, 0o777);
    expect(scanTranscript(t, opts).n).toBe(1);
    expect(readdirSync(cacheDir)).toEqual([]);

    chmodSync(cacheDir, 0o700);
    expect(scanTranscript(t, opts).n).toBe(1);
    if (process.getuid?.() !== 0) {   // root can write a 0500 directory
      chmodSync(cacheDir, 0o500);   // a record that could not be replaced is not read either
      const seen: string[] = [];
      expect(scanTranscript(t, { ...opts, reduce: (s: { n: number }, line: string) => { s.n++; seen.push(line); } }).n).toBe(1);
      expect(seen).toEqual(['a']);
      chmodSync(cacheDir, 0o700);
    }
    const [rec] = records(cacheDir);
    const c = JSON.parse(readFileSync(join(cacheDir, rec), 'utf8'));
    // An extra state key too deep to re-serialize must not reach the caller as an error.
    writeFileSync(join(cacheDir, rec), JSON.stringify(c).replace('"state":{', '"state":{"x":' + '['.repeat(20000) + '0' + ']'.repeat(20000) + ','));
    expect(scanTranscript(t, opts)?.n).toBe(1);
  });

  it('without a cache identity it still scans; a running session prunes too, at most hourly', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    const opts = (callerFile: string) => ({ cacheDir, name: 'n', callerFile, init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n++; } });
    const t = join(dir, 't.jsonl'); writeFileSync(t, text(['a', 'b']));
    expect(scanTranscript(t, opts(join(dir, 'missing.js'))).n).toBe(2);
    expect(existsSync(cacheDir)).toBe(false);

    expect(scanTranscript(t, opts(join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'))).n).toBe(2);
    const stale = join(cacheDir, 'n-' + 'b'.repeat(32) + '.json');
    writeFileSync(stale, '{}'); utimesSync(stale, new Date(2020, 0, 1), new Date(2020, 0, 1));
    expect(scanTranscript(t, opts(join(ROOT, 'scripts', 'hooks', 'session-end.js'))).n).toBe(2);   // record replaced, within the hour
    expect(existsSync(stale)).toBe(true);
    utimesSync(join(cacheDir, '.pruned'), new Date(2020, 0, 1), new Date(2020, 0, 1));
    expect(scanTranscript(t, opts(join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'))).n).toBe(2);   // replaced again, an hour on
    expect(existsSync(stale)).toBe(false);

    if (!posix) return;   // links and FIFOs below
    // The stamp is replaced, never written through a link or opened as a FIFO.
    const victim = join(dir, 'victim.txt'); writeFileSync(victim, 'keep');
    unlinkSync(join(cacheDir, '.pruned')); symlinkSync(victim, join(cacheDir, '.pruned'));
    lutimesSync(join(cacheDir, '.pruned'), new Date(2020, 0, 1), new Date(2020, 0, 1));
    expect(scanTranscript(t, opts(join(ROOT, 'scripts', 'hooks', 'session-end.js'))).n).toBe(2);
    expect(readFileSync(victim, 'utf8')).toBe('keep');
    unlinkSync(join(cacheDir, '.pruned'));
    linkSync(victim, join(cacheDir, '.pruned'));   // a hard link is replaced, not truncated
    utimesSync(join(cacheDir, '.pruned'), new Date(2020, 0, 1), new Date(2020, 0, 1));
    expect(scanTranscript(t, opts(join(ROOT, 'scripts', 'hooks', 'session-end.js'))).n).toBe(2);
    expect(readFileSync(victim, 'utf8')).toBe('keep');
    unlinkSync(join(cacheDir, '.pruned'));
    expect(spawnSync('mkfifo', [join(cacheDir, '.pruned')]).status).toBe(0);
    lutimesSync(join(cacheDir, '.pruned'), new Date(2020, 0, 1), new Date(2020, 0, 1));
    // In a child with a deadline, so a blocking open fails the test instead of hanging the worker.
    const child = spawnSync(process.execPath, ['-e', `const { scanTranscript } = require(${JSON.stringify(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'))});
      const s = scanTranscript(${JSON.stringify(t)}, { cacheDir: ${JSON.stringify(cacheDir)}, name: 'n', callerFile: ${JSON.stringify(join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'))}, init: () => ({ n: 0 }), reduce: s => { s.n++; } });
      process.stdout.write(String(s.n));`], { encoding: 'utf8', timeout: 10000, killSignal: 'SIGKILL' });
    expect(child.error).toBeUndefined();
    expect(child.stdout).toBe('2');
  });

  it('a record over the size cap is never written or left behind, and an unreadable one is pruned', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    const opts = { cacheDir, name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ s: '' }), reduce: (st: { s: string }, line: string) => { st.s += line; } };
    const big = join(dir, 'big.jsonl'); writeFileSync(big, text(['x']));
    expect(scanTranscript(big, opts).s).toBe('x');
    const [rec] = records(cacheDir);
    const MB = 1024 * 1024;
    appendFileSync(big, text(['y'.repeat(4 * MB)]));
    expect(scanTranscript(big, opts).s.length).toBe(1 + 4 * MB);
    expect(JSON.parse(readFileSync(join(cacheDir, rec), 'utf8')).state.s.length).toBe(1 + 4 * MB);   // a very long session's record is kept (#1737)
    appendFileSync(big, text(['y'.repeat(5 * MB)]));
    expect(scanTranscript(big, opts).s.length).toBe(1 + 9 * MB);
    expect(readFileSync(join(cacheDir, rec), 'utf8')).toBe('{"oversized":true}');   // the old record is not left to reuse
    appendFileSync(big, text(['z']));
    expect(scanTranscript(big, opts).s.length).toBe(2 + 9 * MB);

    const junk = join(cacheDir, 'n-' + 'c'.repeat(32) + '.json'); writeFileSync(junk, 'not json');
    utimesSync(join(cacheDir, '.pruned'), new Date(2020, 0, 1), new Date(2020, 0, 1));
    const small = join(dir, 'small.jsonl'); writeFileSync(small, text(['a']));
    expect(scanTranscript(small, opts).s).toBe('a');
    expect(existsSync(junk)).toBe(false);
  });

  it('the prune reads only the start of a large record', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const nodeFs = require('fs');
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    const opts = { cacheDir, name: 'n', callerFile: COST, init: () => ({ s: '' }), reduce: (st: { s: string }, line: string) => { st.s += line; } };
    const MB = 1024 * 1024;
    const big = join(dir, posix ? 'big "é" \\ .jsonl' : 'big.jsonl'); writeFileSync(big, text(['y'.repeat(4 * MB)]));   // a path JSON must escape
    scanTranscript(big, opts);
    const [rec] = records(cacheDir);
    const sweep = (name: string) => {
      const t = join(dir, name); writeFileSync(t, text(['a']));
      utimesSync(join(cacheDir, '.pruned'), new Date(2020, 0, 1), new Date(2020, 0, 1));
      scanTranscript(t, opts);
    };
    const readSync = nodeFs.readSync;
    let bytes = 0;
    nodeFs.readSync = (...a: unknown[]) => { const n = readSync(...a); bytes += n; return n; };
    try { sweep('one.jsonl'); } finally { nodeFs.readSync = readSync; }
    expect(bytes).toBeGreaterThan(0);
    expect(bytes).toBeLessThan(MB);
    expect(existsSync(join(cacheDir, rec))).toBe(true);
    unlinkSync(big);
    sweep('two.jsonl');
    expect(existsSync(join(cacheDir, rec))).toBe(false);
  });

  it('an over-long model id is priced as before', () => {
    const home = newHome();
    const transcript = join(home, SID + '.jsonl');
    const turn = (model: string) => JSON.stringify({ type: 'assistant', message: { model, usage: { input_tokens: 1000000, output_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 } } });
    const long = 'x'.repeat(5000) + '/claude-haiku-5-5';
    writeFileSync(transcript, text([turn(long)]));
    runHook(COST, home, transcript);
    const viaLong = lastCostRow(home);
    const home2 = newHome();
    const t2 = join(home2, SID + '.jsonl');
    writeFileSync(t2, text([turn('claude-haiku-5-5')]));
    runHook(COST, home2, t2);
    expect(viaLong.model).toBe(long);
    expect(viaLong.estimated_cost_usd).toBe(lastCostRow(home2).estimated_cost_usd);
  });

  it('a model id that is not a string is priced as its string, as before', () => {
    const turn = (model: unknown) => JSON.stringify({ type: 'assistant', message: { model, usage: { input_tokens: 1000000, output_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 } } });
    const cost = (models: unknown[]) => {
      const home = newHome();
      const transcript = join(home, SID + '.jsonl');
      writeFileSync(transcript, text(models.map(turn)));
      runHook(COST, home, transcript);
      return lastCostRow(home).estimated_cost_usd;
    };
    expect(cost(['claude-opus-5-5', ['claude-haiku-5-5']])).toBe(cost(['claude-opus-5-5', 'claude-haiku-5-5']));
    // An id String() cannot convert still leaves a priced row, at the previous turn's model.
    expect(cost(['claude-opus-5-5', { toString: 1 }])).toBe(cost(['claude-opus-5-5', 'claude-opus-5-5']));
    // A wrapped 'unknown' or an empty array keeps the previous model, as 'unknown' and '' do.
    expect(cost(['claude-opus-5-5', ['unknown']])).toBe(cost(['claude-opus-5-5', 'claude-opus-5-5']));
    expect(cost(['claude-opus-5-5', []])).toBe(cost(['claude-opus-5-5', 'claude-opus-5-5']));
  });

  it('a token count Number() cannot convert counts as zero and still leaves a row', () => {
    const home = newHome();
    const transcript = join(home, SID + '.jsonl');
    const turn = (input: unknown, output: number) => JSON.stringify({ type: 'assistant', message: { model: 'claude-opus-5-5', usage: { input_tokens: input, output_tokens: output, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 } } });
    writeFileSync(transcript, text([turn(1000000, 0), turn({ toString: 1 }, 1000)]));
    runHook(COST, home, transcript);
    // The second turn still counts: its output tokens are summed, its unconvertible input as zero.
    const row = lastCostRow(home);
    expect([row.input_tokens, row.output_tokens]).toEqual([1000000, 1000]);
  });

  it('a reducer exception reaches the caller instead of reading as an unreadable transcript', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const opts = { cacheDir: join(dir, 'cache'), name: 'n', callerFile: COST, init: () => ({ s: '' }), reduce: () => { throw new Error('reducer'); } };
    const t = join(dir, 't.jsonl');
    writeFileSync(t, text(['a']));
    expect(() => scanTranscript(t, opts)).toThrow('reducer');
    writeFileSync(t, 'a');   // the unterminated final line goes through the reducer too
    expect(() => scanTranscript(t, opts)).toThrow('reducer');
    expect(scanTranscript(join(dir, 'missing.jsonl'), opts)).toBeNull();
  });

  it('a tool name or path that is not a string costs nothing else from the summary', () => {
    const home = newHome();
    const transcript = join(home, SID + '.jsonl');
    const deep = '['.repeat(20000) + '0' + ']'.repeat(20000);
    writeFileSync(transcript, text([
      JSON.stringify({ type: 'user', message: { content: 'keep this request' } }),
      '{"type":"assistant","message":{"content":[{"type":"tool_use","name":' + deep + ',"input":{"file_path":' + deep + '}}]}}',
      '{"type":"tool_use","tool_name":"Edit","tool_input":{"file_path":' + deep + '}}',
    ]));
    runHook(SESSION_END, home, transcript);
    runHook(SESSION_END, home, transcript);
    expect(summaryBlock(home)).toContain('keep this request');
  });

  it('any appends, cut at any byte, give the result of one full scan', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const opts = (cacheDir: string) => ({ cacheDir, name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ lines: [] as string[] }), reduce: (s: { lines: string[] }, line: string) => { s.lines.push(line); } });
    const all = Buffer.from(text(lines(40, 7)));
    let seed = 12345;
    const rnd = (n: number) => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed % n; };
    for (let round = 0; round < 20; round++) {
      const t = join(dir, 'p' + round + '.jsonl');
      const cacheDir = join(dir, 'c' + round, 'transcript-scan');
      writeFileSync(t, '');
      let at = 0;
      while (at < all.length) {
        const step = 1 + rnd(Math.max(1, Math.floor(all.length / 6)));
        appendFileSync(t, all.subarray(at, at + step));
        at += step;
        expect(scanTranscript(t, opts(cacheDir))).toEqual(scanTranscript(t, opts(join(dir, 'fresh' + round + '-' + at))));
      }
    }
  });

  it('a relative transcript path is scanned without a cache', () => {
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    writeFileSync(join(dir, 't.jsonl'), text(['a', 'b']));
    const r = spawnSync(process.execPath, ['-e', `const { scanTranscript } = require(${JSON.stringify(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'))});
      const s = scanTranscript('t.jsonl', { cacheDir: ${JSON.stringify(cacheDir)}, name: 'n', callerFile: ${JSON.stringify(join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'))}, init: () => ({ n: 0 }), reduce: s => { s.n++; } });
      process.stdout.write(String(s.n));`], { cwd: dir, encoding: 'utf8' });
    expect(r.stdout).toBe('2');
    expect(existsSync(cacheDir)).toBe(false);
  });

  it('one prune reads a bounded number of records, and successive prunes cover them all', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    mkdirSync(cacheDir, { recursive: true, mode: 0o700 });
    const t = join(dir, 't.jsonl'); writeFileSync(t, text(['a']));
    const entry = (i: number) => join(cacheDir, 'm-' + i.toString(16).padStart(32, '0') + '.json');
    for (let i = 0; i < 100; i++) writeFileSync(entry(i), JSON.stringify({ transcript: t }));   // live: kept
    for (let i = 100; i < 200; i++) {   // gone: pruned, but only once a sweep reaches them
      writeFileSync(entry(i), '{}'); utimesSync(entry(i), new Date(2020, 0, 1), new Date(2020, 0, 1));
    }
    const scan = () => scanTranscript(t, { cacheDir, name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n++; } });
    scan();
    expect(records(cacheDir).length).toBe(201);   // the first 64 were all live
    for (let sweep = 2; sweep <= 4; sweep++) {   // ceil(200 / 64)
      utimesSync(join(cacheDir, '.pruned'), new Date(2020, 0, 1), new Date(2020, 0, 1));
      appendFileSync(t, text(['x']));
      scan();
    }
    expect(records(cacheDir).length).toBe(101);   // the live ones and t's own record
  });

  it('a failed cache write drops the old record', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const fs = require('node:fs');
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    const opts = { cacheDir, name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n++; } };
    const t = join(dir, 't.jsonl'); writeFileSync(t, text(['a']));
    scanTranscript(t, opts);
    expect(records(cacheDir).length).toBe(1);
    const rename = fs.renameSync;
    fs.renameSync = () => { throw new Error('ENOSPC'); };   // say, a full disk
    try {
      appendFileSync(t, text(['b']));
      expect(scanTranscript(t, opts).n).toBe(2);
    } finally {
      fs.renameSync = rename;
    }
    expect(records(cacheDir)).toEqual([]);
    expect(readdirSync(cacheDir).filter(n => n.endsWith('.tmp'))).toEqual([]);
  });

  it('a cache record edited after it was written is not used', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    const opts = { cacheDir, name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ n: 0 }), reduce: (s: { n: number }) => { s.n++; } };
    const t = join(dir, 't.jsonl'); writeFileSync(t, text(['a', 'b', 'c']));
    expect(scanTranscript(t, opts).n).toBe(3);
    const [rec] = records(cacheDir);
    const c = JSON.parse(readFileSync(join(cacheDir, rec), 'utf8'));
    c.state.n = 1;
    writeFileSync(join(cacheDir, rec), JSON.stringify(c));
    appendFileSync(t, text(['d']));
    expect(scanTranscript(t, opts).n).toBe(4);
  });

  it('a rewrite without growth is caught, even with the old modification time put back', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const opts = { cacheDir: join(dir, 'cache', 'transcript-scan'), name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ sum: 0 }), reduce: (s: { sum: number }, line: string) => { s.sum += Number(line) || 0; } };
    const pad = 'x'.repeat(300);
    const t = join(dir, 't.jsonl'); writeFileSync(t, text([pad, '1000', pad]));
    expect(scanTranscript(t, opts).sum).toBe(1000);
    const { atime, mtime } = statSync(t);
    writeFileSync(t, readFileSync(t, 'utf8').replace('1000', '9000'));   // same inode, length, fingerprints
    utimesSync(t, atime, mtime);   // and the modification time it had
    expect(scanTranscript(t, opts).sum).toBe(9000);
  });

  it('a rewrite without growth is caught by the modification time too', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const opts = { cacheDir: join(dir, 'cache', 'transcript-scan'), name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ sum: 0 }), reduce: (s: { sum: number }, line: string) => { s.sum += Number(line) || 0; } };
    const pad = 'x'.repeat(300);
    const t = join(dir, 't.jsonl'); writeFileSync(t, text([pad, '1000', pad]));
    expect(scanTranscript(t, opts).sum).toBe(1000);
    writeFileSync(t, readFileSync(t, 'utf8').replace('1000', '9000'));   // same inode, length, fingerprints
    utimesSync(t, new Date(), new Date(Date.now() + 5000));   // a later mtime, whatever the clock resolution
    expect(scanTranscript(t, opts).sum).toBe(9000);

    // A partial line in one run, then a same-size rewrite in the next: still caught.
    appendFileSync(t, '5');
    expect(scanTranscript(t, opts).sum).toBe(9005);
    writeFileSync(t, readFileSync(t, 'utf8').replace('9000', '7000'));
    utimesSync(t, new Date(), new Date(Date.now() + 10000));
    expect(scanTranscript(t, opts).sum).toBe(7005);
  });

  it('a record whose last full scan is too old, or in the future, is not used', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const cacheDir = join(dir, 'cache', 'transcript-scan');
    const seen: string[] = [];
    const opts = { cacheDir, name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ n: 0 }), reduce: (s: { n: number }, line: string) => { s.n++; seen.push(line); } };
    const t = join(dir, 't.jsonl'); writeFileSync(t, text(['a']));
    scanTranscript(t, opts);
    const [rec] = records(cacheDir);
    const setFullAt = (ms: number) => {
      const c = JSON.parse(readFileSync(join(cacheDir, rec), 'utf8'));
      c.fullAt = ms;
      c.sum = createHash('sha256').update(JSON.stringify([c.code, c.transcript, c.dev, c.ino, c.size, c.offset, c.fullAt, c.head, c.tail, c.state])).digest('hex');
      writeFileSync(join(cacheDir, rec), JSON.stringify(c));
    };
    const step = (line: string) => { appendFileSync(t, text([line])); seen.length = 0; return scanTranscript(t, opts).n; };
    const nineAgo = Date.now() - 9 * 60 * 1000;
    setFullAt(nineAgo);
    expect(step('b')).toBe(2); expect(seen).toEqual(['b']);   // recent enough: incremental
    expect(JSON.parse(readFileSync(join(cacheDir, rec), 'utf8')).fullAt).toBe(nineAgo);   // carried, not renewed
    setFullAt(Date.now() - 11 * 60 * 1000);
    expect(step('c')).toBe(3); expect(seen).toEqual(['a', 'b', 'c']);   // too old: full scan
    setFullAt(Date.now() + 60 * 1000);
    expect(step('d')).toBe(4); expect(seen).toEqual(['a', 'b', 'c', 'd']);   // in the future: full scan
  });

  it('reads only the appended lines', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    const seen: string[] = [];
    const opts = { cacheDir: join(dir, 'cache', 'transcript-scan'), name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ n: 0 }), reduce: (s: { n: number }, line: string) => { s.n++; seen.push(line); } };
    const t = join(dir, 't.jsonl'); writeFileSync(t, text(['a', 'b', 'c']));
    expect(scanTranscript(t, opts).n).toBe(3);
    seen.length = 0;
    appendFileSync(t, text(['d']));
    expect(scanTranscript(t, opts).n).toBe(4);
    expect(seen).toEqual(['d']);
  });

  // #1737: Node refuses a string over about 512 MB. A lower limit stands in for it here.
  it('reads a transcript larger than the longest string Node allows', () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const { scanTranscript } = require(join(ROOT, 'scripts', 'hooks', 'lib', 'transcript-scan.js'));
    const dir = newHome();
    let seen: string[] = [];
    const opts = { cacheDir: join(dir, 'cache', 'transcript-scan'), name: 'n', callerFile: join(ROOT, 'scripts', 'hooks', 'cost-tracker.js'), init: () => ({ n: 0 }), reduce: (s: { n: number }, line: string) => { s.n++; seen.push(line); } };
    const MB = 1024 * 1024;
    const all = Array.from({ length: 5000 }, (_, i) => i + ' ☃ ' + 'é'.repeat(i % 900));
    all.splice(2500, 0, '', 'L'.repeat(1.5 * MB), '');   // one line longer than a piece, between empty ones
    const t = join(dir, 't.jsonl'); writeFileSync(t, text(all));
    expect(statSync(t).size).toBeGreaterThan(5 * MB);
    const tooLong = 'X'.repeat(3 * MB);   // a single line over the limit
    const u = join(dir, 'u.jsonl'); writeFileSync(u, text(['before', tooLong, 'after']));

    const toString = Buffer.prototype.toString;
    Buffer.prototype.toString = function (this: Buffer, ...a: Parameters<Buffer['toString']>) {
      if (this.length > 2 * MB) throw Object.assign(new Error('Cannot create a string longer than the limit'), { code: 'ERR_STRING_TOO_LONG' });
      return toString.apply(this, a);
    };
    try {
      expect(scanTranscript(t, opts)).toEqual({ n: all.length });
      expect(seen.length).toBe(all.length);
      expect(seen.every((line, i) => line === all[i])).toBe(true);
      seen = [];
      appendFileSync(t, text(['next']));
      expect(scanTranscript(t, opts).n).toBe(all.length + 1);
      expect(seen).toEqual(['next']);   // the offset reached was right

      // A line over the limit costs only itself, complete or not.
      seen = [];
      scanTranscript(u, opts);
      expect(seen).toEqual(['before', 'after']);
      seen = [];
      appendFileSync(u, 'last\n' + tooLong);
      expect(scanTranscript(u, opts)).not.toBeNull();
      expect(seen.filter(Boolean)).toEqual(['last']);
    } finally {
      Buffer.prototype.toString = toString;
    }
  });
});
