// scripts/hooks/ultra-oracle-child/j-send.js — spec §5 J-send. Origin and pathname are checked before any focus, insert or click.
(async () => {
  try {
    if (location.origin !== 'https://chatgpt.com') return 'ERR origin';
    if (location.pathname !== '/') return 'ERR not-home';
    const S = 'Follow the instructions in the attached file.';
    const ed = document.querySelector('.ProseMirror');
    const form = ed && ed.closest('form');
    if (!ed || !form) return 'ERR focus';
    // Every chip in the form must be the consult's own (as J-attached reads it, the page may render it more than
    // once) and nothing may still be uploading, so an operator attachment is never sent with the consult (revision 16).
    const foreign = () => {
      const chips = Array.from(form.querySelectorAll('button[aria-label^="Remove "]'), (b) => b.getAttribute('aria-label'));
      return chips.length === 0 || chips.some((l) => l !== 'Remove uora-__UORA_TAG__.txt') || !!form.querySelector('[role=progressbar]');
    };
    // textContent hides structure, so "exactly S" also means one plain paragraph (revision 16).
    const plain = () => ed.querySelectorAll('p').length === 1 && ed.querySelectorAll('*:not(p):not(br.ProseMirror-trailingBreak)').length === 0
      && String((ed.querySelector('p') || {}).textContent || '') === ed.textContent   // no text outside the paragraph
      // ProseMirror's filler break is allowed once, as the paragraph's last child; anywhere else it hides a line break.
      && !Array.from(ed.querySelectorAll('br.ProseMirror-trailingBreak')).some((b, i) => i > 0 || b.parentNode !== ed.querySelector('p') || b.nextSibling);
    // ChatGPT keeps the home composer's draft across sessions (live r1), so an earlier consult leaves exactly S
    // behind; only that sentence is ours to clear. Every editing command can run page handlers before it
    // returns, so the live editor, its form, focus, content and chips are re-checked before each one, and
    // any mismatch ends the call as ERR draft with nothing further touched (revision 16).
    const safe = (expected) => location.pathname === '/' && document.querySelector('.ProseMirror') === ed
      && document.querySelectorAll('.ProseMirror').length === 1 && ed.closest('form') === form
      && ed.textContent === expected && plain() && !foreign();
    const guard = (expected) => document.activeElement === ed && safe(expected);
    const cur = ed.textContent;
    if ((cur !== '' && cur !== S) || !safe(cur)) return 'ERR draft';

    const previousFocus = document.activeElement;
    ed.focus();
    if (document.activeElement !== ed) return document.activeElement === previousFocus && safe(cur) ? 'ERR focus' : 'ERR draft';

    // Each editing command can run page handlers before it returns, and its return value is not trusted (an
    // editor may handle the input itself): each one's outcome is checked instead. delete acts on the selection,
    // so it must still cover the whole sentence.
    const clear = () => {
      if (!guard(S)) return false;
      document.execCommand('selectAll', false);
      const sel = document.getSelection();
      if (!guard(S) || !sel || !ed.contains(sel.anchorNode) || !ed.contains(sel.focusNode) || String(sel).trim() !== S) return false;
      document.execCommand('delete', false);
      return true;
    };
    if (cur === S && !clear()) return 'ERR draft';
    if (!guard('')) return 'ERR draft';
    // Text that did not take, in a composer still ours and focused, is ERR focus; anything else is ERR draft.
    // insertText acts on the selection too, so it must sit inside the composer.
    const at = document.getSelection();
    if (!at || !ed.contains(at.anchorNode) || !ed.contains(at.focusNode)) return 'ERR draft';
    document.execCommand('insertText', false, S);
    if (!guard(S)) return document.activeElement === ed && safe(ed.textContent) ? 'ERR focus' : 'ERR draft';

    const send = form.querySelector('button[aria-label="Send"]');
    if (!send || send.disabled) return clear() && guard('') ? 'ERR send' : 'ERR draft';
    // Nothing since the guard(S) above runs page code, so the composer is still exactly the consult's.
    send.click();
    return 'SENT';
  } catch (e) {
    return 'ERR schema';
  }
})()
