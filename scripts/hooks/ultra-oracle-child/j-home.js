// scripts/hooks/ultra-oracle-child/j-home.js — spec §5 J-home (and J-recheck, revision 16). READY only on the home
// composer with Pro selected and no draft this consult did not leave.
(async () => {
  try {
    if (location.origin !== 'https://chatgpt.com') return 'ERR origin';
    // Right after navigate the model button has not rendered yet (#1086), so poll before deciding.
    const end = Date.now() + 10000;
    for (;;) {
      if (location.pathname !== '/') return 'ERR not-home';
      const b = document.querySelector('button[aria-label="Select ChatGPT model"]');
      const pro = b && String(b.textContent || '').includes('Pro');
      // The composer renders after the model button, so wait for it too: READY needs its draft checked.
      const ed = document.querySelector('.ProseMirror');
      const form = ed && ed.closest('form');
      // A second editor could hold someone's draft, editable or not, so it is checked before waiting on editability.
      if (pro && document.querySelectorAll('.ProseMirror').length > 1) return 'ERR draft';
      // So is an attachment or an upload in the form: neither waits on the editor below.
      if (pro && form && (form.querySelector('button[aria-label^="Remove "]') || form.querySelector('[role=progressbar]'))) return 'ERR draft';
      // A read-only editor cannot take the upload yet, so keep polling until it is editable.
      // An editor with no content yet may still be restoring a saved draft, so keep polling until it renders some.
      if (pro && form && ed.isContentEditable && (ed.childElementCount > 0 || String(ed.textContent || '') !== '')) {
        // Only J-send's own sentence, left by an earlier consult, is ours; any other text or chip is the operator's.
        const cur = String(ed.textContent || '');
        // textContent hides structure, so ours is also exactly one plain paragraph: any other element (a second
        // paragraph, a line break, a rule, a nested block) or any attachment, even one still loading, is someone else's.
        if ((cur !== '' && cur !== 'Follow the instructions in the attached file.')
            || document.querySelectorAll('.ProseMirror').length !== 1   // a second editor could hold someone's draft
            || ed.querySelectorAll('p').length !== 1 || ed.querySelectorAll('*:not(p):not(br)').length > 0
            || String((ed.querySelector('p') || {}).textContent || '') !== cur   // text outside the paragraph
            // One break is allowed, as the paragraph's last child; anywhere else it hides a line break. It must be ProseMirror's
            // filler unless the composer is empty, where J-send's delete leaves a classless one (E29, revision 20).
            || Array.from(ed.querySelectorAll('br')).some((b, i) => i > 0 || b.parentNode !== ed.querySelector('p') || b.nextSibling
              || (cur !== '' && !b.classList.contains('ProseMirror-trailingBreak')))
            || form.querySelector('button[aria-label^="Remove "]') || form.querySelector('[role=progressbar]')) return 'ERR draft';
        return 'READY';
      }
      if (Date.now() >= end) return pro ? 'ERR not-home' : 'ERR pro';   // no home composer: nothing to upload into
      await new Promise((r) => setTimeout(r, 250));
    }
  } catch (e) {
    return 'ERR schema';
  }
})()
