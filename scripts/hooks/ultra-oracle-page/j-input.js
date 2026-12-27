// scripts/hooks/ultra-oracle-page/j-input.js — J-input. J-home's rules once more, right before the upload, and the id of the
// one "Attach files" input inside the checked composer's form.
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
    if (away()) return away();
    const h = home();
    if (h.state !== 'READY') return h.state || (h.pro ? 'ERR not-home' : 'ERR pro');
    const label = (i) => String(i.getAttribute('aria-label') || (i.labels && i.labels[0] && i.labels[0].textContent) || '').trim();
    const form = document.querySelector('.ProseMirror').closest('form');
    const mine = Array.from(form.querySelectorAll('input[type=file]')).filter((i) => label(i) === 'Attach files');
    const id = mine.length === 1 ? String(mine[0].id) : '';
    // The upload finds the input again by this id, so it must be plain and unique in the document.
    if (!/^[A-Za-z0-9_:-]+$/.test(id) || document.querySelectorAll('[id="' + id + '"]').length !== 1) return 'NOREF';
    return 'REF ' + id;
  } catch (e) {
    return 'ERR schema';
  }
})()
