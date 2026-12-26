// scripts/hooks/ultra-oracle-page/step.js — one step of a consult, run inside ego lite's Node runtime by
// scripts/lib/ultra-oracle-ego.sh (docs/specs/2026-12-26-ultraoracle-ego-transport-design.md, "One call").
// That runtime is shared by every ego-browser session and outlives the CLI, so each call is short, writes
// its result file last, and lets every throw through: no result file means the call is lost.
async function uoraStep(cfg, env) {
  const fs = env.fs, NAME = 'uora ' + cfg.tag;
  const put = (name, text) => {
    const f = cfg.rd + '/c/' + name;
    fs.writeFileSync(f + '.tmp', text, { mode: 0o600, flag: 'wx' });
    fs.renameSync(f + '.tmp', f);
  };
  const done = (line) => {
    if (typeof line !== 'string' || line.includes('\n')) throw new Error('uora: not one result line');
    put('r.' + cfg.n, line + '\n');
  };
  // Checked right before anything that changes ego lite or ChatGPT; a cancelled consult has no permit.
  const permit = () => fs.existsSync(cfg.rd + '/permit');
  const listed = async () => (await env.listTaskSpaces()).find((s) => s.name === NAME);
  // This consult's page, or null when the operator has control. useTaskSpace must not be called then:
  // it ends the script with "do not retry", past any try.
  const page = async () => {
    const s = await listed();
    if (!s) throw new Error('uora: the task space is gone');
    return s.ownership === 'agent' ? (await env.useTaskSpace(NAME)).page(cfg.page) : null;
  };

  if (cfg.op === 'ping') return done('PONG');

  if (cfg.op === 'open') {
    for (const s of await env.listTaskSpaces()) {
      // Only a space whose run dir is beside ours: the lock we hold covers those runs. Another HOME has its own lock.
      const m = /^uora ([0-9a-f]{16})$/.exec(s.name);
      if (s.ownership !== 'agent' || !m || !fs.existsSync(cfg.rd + '/../run-' + m[1])) continue;
      if (!permit()) return done('STOPPED');
      // A leftover that will not close is not this consult's failure; the next consult tries again.
      try {
        fs.utimesSync(cfg.rd + '/../run-' + m[1], new Date(), new Date());   // keeps its run dir from the sweep, for that next try
        const old = await env.useTaskSpace(s.name);
        if (!permit()) return done('STOPPED');
        await old.finish({ keep: [] });
      } catch (e) {
        console.error('uora: leftover space: ' + (e && e.name));
      }
    }
    if (!permit()) return done('STOPPED');
    const task = await env.createTaskSpace(NAME);
    if (!permit()) { await task.finish({ keep: [] }); return done('STOPPED'); }
    const p = await task.newPage();   // the first page can refuse goto (citrolabs/ego-lite issue 914)
    if (!permit()) { await task.finish({ keep: [] }); return done('STOPPED'); }
    await p.goto('https://chatgpt.com/', { timeout: 30000 });
    return done('PAGE ' + p.label);
  }

  if (cfg.op === 'close') {
    const s = await listed();
    if (!s) return done('ABSENT');
    if (s.ownership === 'user') return done('CLOSED');   // already finished; what is left is the operator's own tab
    if (s.ownership !== 'agent') return done('HANDED');
    await (await env.useTaskSpace(NAME)).finish({ keep: [] });
    return done('CLOSED');
  }

  const p = await page();
  if (!p) return done('HANDED');

  if (cfg.op === 'eval') {
    if (['j-send', 'j-press', 'j-archive'].includes(cfg.snippet) && !permit()) return done('STOPPED');
    return done(await p.evaluate(cfg.js));
  }

  if (cfg.op === 'upload') {
    if (!permit()) return done('STOPPED');
    const r = await p.evaluate(cfg.js);
    if (!/^REF [A-Za-z0-9_:-]+$/.test(r)) return done(r);
    if (!permit()) return done('STOPPED');
    await p.setInputFiles('[id="' + r.slice(4) + '"]', [cfg.staged]);
    return done('UPLOADED');
  }

  if (cfg.op === 'get') {
    const r = await p.evaluate(cfg.js), i = typeof r === 'string' ? r.indexOf('\n') : -1;
    if (i < 0) return done(r);
    put('answer.' + cfg.n + '.json', r.slice(i + 1));
    return done(r.slice(0, i));
  }

  throw new Error('uora: unknown op');
}
