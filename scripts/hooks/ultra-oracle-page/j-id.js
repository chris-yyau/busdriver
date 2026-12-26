// scripts/hooks/ultra-oracle-page/j-id.js — J-id. One check for /c/<uuid>; the core repeats it. It never presses anything.
(async () => {
  try {
    if (location.origin !== 'https://chatgpt.com') return 'ERR origin';
    // ---- uora notice check (identical in j-id, j-press) ----
    // Only what is on screen counts: innerText leaves hidden descendants out, textContent does not.
    const text = (e) => String((e && e.innerText) || '').trim();
    const chips = (form) => Array.from(form.querySelectorAll('button[aria-label^="Remove "]'), (b) => b.getAttribute('aria-label'));
    const OWN = 'Remove uora-__UORA_TAG__.txt', S = 'Follow the instructions in the attached file.';
    // J-send's composer rules with the sentence in place: pressing "Got it" sends whatever the composer holds.
    const ours = () => {
      const ed = document.querySelector('.ProseMirror');
      const form = ed && ed.closest('form');
      if (!form || document.querySelectorAll('.ProseMirror').length !== 1 || ed.textContent !== S) return false;
      const p = ed.querySelector('p'), c = chips(form);
      return ed.querySelectorAll('p').length === 1 && ed.querySelectorAll('*:not(p):not(br)').length === 0
        && String((p || {}).textContent || '') === S
        && !Array.from(ed.querySelectorAll('br')).some((b, i) => i > 0 || b.parentNode !== p || b.nextSibling
          || !b.classList.contains('ProseMirror-trailingBreak'))
        && c.length > 0 && c.every((l) => l === OWN) && !form.querySelector('[role=progressbar]');
    };
    // The "Got it" button of ChatGPT's usage notice, or null when it must not be pressed (E30, #1452).
    const gotIt = () => {
      if (location.pathname !== '/') return null;
      const seen = (e) => e.getClientRects().length > 0 && e.checkVisibility({ visibilityProperty: true, opacityProperty: true });
      const ds = Array.from(document.querySelectorAll('[role=dialog]')).filter((d) => seen(d) && text(d));
      if (ds.length !== 1 || !text(ds[0]).includes('Pro consumes usage faster')) return null;
      const named = (n) => Array.from(ds[0].querySelectorAll('button')).filter((b) => seen(b) && text(b) === n);
      const bs = named('Got it');
      return bs.length === 1 && !bs[0].disabled && named('Adjust effort').length === 1 && ours() ? bs[0] : null;
    };
    // ---- end uora notice check ----
    const m = /^\/c\/([0-9a-f-]{36})$/.exec(location.pathname);
    if (m) return 'UORA_ID ' + m[1];
    if (location.pathname !== '/') return 'NOID';   // such as the interim /c/local-chatgpt%3A<uuid> right after a send
    if (gotIt()) return 'NOTICE';
    const ed = document.querySelector('.ProseMirror');
    const form = ed && ed.closest('form');
    return form && chips(form).includes(OWN) ? 'HELD' : 'NOID';
  } catch (e) {
    return 'ERR schema';
  }
})()
