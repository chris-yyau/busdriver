// scripts/hooks/ultra-oracle-page/j-archive.js — J-archive. Re-binds; archives only a fresh consult chat.
(async () => {
  try {
    if (location.origin !== 'https://chatgpt.com') return 'ERR origin';
    // ---- uora fetch helpers (identical in j-poll, j-get, j-archive) ----
    const T0 = Date.now(), BUDGET = 12000;   // page.evaluate gives up at 15 s
    const fail = (tok) => { throw { tok }; };
    const httpErr = (s) => (s === 401 || s === 403) ? 'ERR auth ' + s : s === 404 ? 'ERR gone'
      : s === 408 ? 'ERR timeout' : s === 429 ? 'ERR rate ' + s
      : (s >= 400 && s < 500) ? 'ERR schema ' + s : (s >= 500 && s < 600) ? 'ERR server ' + s : 'ERR schema ' + s;
    const call = async (url, init, wantJson, cap) => {
      const left = BUDGET - (Date.now() - T0);
      if (left <= 0) fail('ERR timeout');
      const ac = new AbortController();
      const t = setTimeout(() => ac.abort(), Math.min(cap || left, left));
      try {
        let r;
        try { r = await fetch(url, Object.assign({ signal: ac.signal }, init)); } catch (e) { fail(ac.signal.aborted ? 'ERR timeout' : 'ERR network'); }
        if (r.status !== 200) fail(wantJson ? httpErr(r.status) : 'ERR archive ' + r.status);
        if (!wantJson) return null;
        try { return await r.json(); } catch (e) { fail(ac.signal.aborted ? 'ERR timeout' : 'ERR schema'); }
      } finally { clearTimeout(t); }
    };
    const idOf = () => { // the id J-id returned; the tab must still show that conversation
      const id = '__UORA_ID__';
      if (!/^[0-9a-f-]{36}$/.test(id) || location.pathname !== '/c/' + id) fail('ERR binding');
      return id;
    };
    const session = async () => {
      const s = await call('/api/auth/session', {}, true, 3000);
      if (!s || typeof s.accessToken !== 'string' || !s.accessToken) fail('ERR auth');
      return s.accessToken;
    };
    const tree = async (id, tok) => {
      const j = await call('/backend-api/conversation/' + id, { headers: { Authorization: 'Bearer ' + tok } }, true);
      if (!j || typeof j !== 'object' || !j.mapping || typeof j.mapping !== 'object' || typeof j.current_node !== 'string') fail('ERR schema');
      const node = j.mapping[j.current_node];
      const nm = node && node.message;
      if (!nm || typeof nm !== 'object' || !nm.author || typeof nm.author.role !== 'string'
        || !nm.content || typeof nm.content.content_type !== 'string') fail('ERR schema');
      return j;
    };
    const fin = (m) => !!m && !!m.author && m.author.role === 'assistant' && !!m.content
      && m.content.content_type === 'text' && m.status === 'finished_successfully' && m.end_turn === true;
    const visible = (m) => !!m && !!m.author && (m.author.role === 'user' || m.author.role === 'assistant') && !!m.content
      && (m.content.content_type === 'text' || m.content.content_type === 'multimodal_text')
      && !(m.metadata && m.metadata.is_visually_hidden_from_conversation === true);
    const userTurn = (j) => { // first visible user ancestor; no other visible turn above it (fresh conversation)
      const seen = new Set(); let p = j.mapping[j.current_node].parent, uid = null;
      for (;;) { // only an explicit null parent ends the walk; a missing parent is malformed, not a root
        if (p === null) break;
        if (typeof p !== 'string' || seen.has(p) || !j.mapping[p]) fail('ERR schema');
        seen.add(p);
        const m = j.mapping[p].message;
        if (uid === null) { if (visible(m) && m.author.role === 'user') uid = p; } else if (visible(m)) fail('ERR binding');
        p = j.mapping[p].parent;
      }
      if (uid === null) fail('ERR binding');
      return uid;
    };
    const attached = (j, uid, name) => {
      const a = (j.mapping[uid].message.metadata || {}).attachments || [];
      if (!Array.isArray(a)) fail('ERR schema');
      if (!a.some((x) => x && x.name === name)) fail('ERR binding');
    };
    // Pro is a *-pro model, or a gpt model run at the "ultra" effort ChatGPT's picker labels Pro (E30).
    const isPro = (md) => typeof md.model_slug === 'string' && (/^gpt-[0-9]+([.-][0-9]+)*-pro$/.test(md.model_slug)
      || (/^gpt-[0-9][a-z0-9.-]*$/.test(md.model_slug) && md.thinking_effort === 'ultra'));
    // ---- end uora fetch helpers ----
    const NAME = 'uora-__UORA_TAG__.txt';
    const id = idOf(); const tok = await session(); const j = await tree(id, tok);
    // The same binding as J-get: current_node must still be the finished Pro answer. A follow-up
    // turn at current_node means the chat was continued, and userTurn (which starts at its parent)
    // would otherwise skip the answer and bind the original user turn.
    const msg = j.mapping[j.current_node].message;
    if (!fin(msg)) fail('ERR binding');
    if (!isPro(msg.metadata || {})) fail('ERR binding');
    const uid = userTurn(j); attached(j, uid, NAME);
    await call('/backend-api/conversation/' + id, { method: 'PATCH',
      headers: { Authorization: 'Bearer ' + tok, 'Content-Type': 'application/json' },
      body: JSON.stringify({ is_archived: true }) }, false);
    return 'ARCHIVED';
  } catch (e) {
    return (e && typeof e.tok === 'string' && /^ERR [a-z0-9_-]+( [0-9]{3})?$/.test(e.tok)) ? e.tok : 'ERR schema';
  }
})()
