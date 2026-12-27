// scripts/hooks/ultra-oracle-page/j-home.js — J-home. READY only on the home composer with Pro selected and no draft
// this consult did not leave (docs/specs/2026-12-26-ultraoracle-ego-transport-design.md).
(async () => {
  try {
    if (location.origin !== 'https://chatgpt.com') return 'ERR origin';
    // ---- uora home check (identical in j-home, j-input) ----
    // READY, ERR draft, or '' while the page is still rendering; pro says whether Pro is selected.
    const away = () => (/^\/auth(\/|$)/.test(location.pathname) ? 'ERR signed-out' : location.pathname !== '/' ? 'ERR not-home' : '');
    const home = () => {
      const b = document.querySelector('button[aria-label="Select ChatGPT model"]');
      const pro = !!b && String(b.textContent || '').includes('Pro');
      const ed = document.querySelector('.ProseMirror');
      const form = ed && ed.closest('form');
      if (!pro) return { pro, state: '' };
      // A second editor could hold someone's draft, editable or not, so it is checked before waiting on editability.
      if (document.querySelectorAll('.ProseMirror').length > 1) return { pro, state: 'ERR draft' };
      // So is an attachment or an upload in the form: neither waits on the editor below.
      if (form && (form.querySelector('button[aria-label^="Remove "]') || form.querySelector('[role=progressbar]'))) return { pro, state: 'ERR draft' };
      // A read-only editor cannot take the upload yet, and one with no content may still be restoring a saved draft.
      if (!form || !ed.isContentEditable || !(ed.childElementCount > 0 || String(ed.textContent || '') !== '')) return { pro, state: '' };
      // Only J-send's own sentence, left by an earlier consult, is ours; any other text or chip is the operator's.
      const cur = String(ed.textContent || '');
      const p = ed.querySelector('p');
      // textContent hides structure, so ours is also exactly one plain paragraph: any other element (a second
      // paragraph, a line break, a rule, a nested block) is someone else's.
      const foreign = (cur !== '' && cur !== 'Follow the instructions in the attached file.')
        || ed.querySelectorAll('p').length !== 1 || ed.querySelectorAll('*:not(p):not(br)').length > 0
        || String((p || {}).textContent || '') !== cur   // text outside the paragraph
        // One break is allowed, as the paragraph's last child; anywhere else it hides a line break. It must be ProseMirror's
        // filler unless the composer is empty, where J-send's delete leaves a classless one (E29).
        || Array.from(ed.querySelectorAll('br')).some((b2, i) => i > 0 || b2.parentNode !== p || b2.nextSibling
          || (cur !== '' && !b2.classList.contains('ProseMirror-trailingBreak')));
      return { pro, state: foreign ? 'ERR draft' : 'READY' };
    };
    // ---- end uora home check ----
    // Right after the load the model button has not rendered yet (#1086), so poll before deciding.
    const end = Date.now() + 10000;
    for (;;) {
      if (away()) return away();
      const h = home();
      if (h.state) return h.state;
      if (Date.now() >= end) return h.pro ? 'ERR not-home' : 'ERR pro';   // no home composer: nothing to upload into
      await new Promise((r) => setTimeout(r, 250));
    }
  } catch (e) {
    return 'ERR schema';
  }
})()
