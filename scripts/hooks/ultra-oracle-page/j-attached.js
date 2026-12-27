// scripts/hooks/ultra-oracle-page/j-attached.js — J-attached. One check of the composer form; the core repeats it.
(async () => {
  try {
    if (location.origin !== 'https://chatgpt.com') return 'ERR origin';
    const name = 'uora-__UORA_TAG__.txt';
    const ed = document.querySelector('.ProseMirror');
    const form = ed && ed.closest('form');
    if (!form) return 'PENDING';
    const labels = Array.from(form.querySelectorAll('button[aria-label^="Remove "]'), (b) => b.getAttribute('aria-label'));
    if (labels.some((l) => l !== 'Remove ' + name)) return 'ERR upload';
    const send = form.querySelector('button[aria-label="Send"]');
    return labels.length > 0 && send && !send.disabled && !form.querySelector('[role=progressbar]') ? 'ATTACHED' : 'PENDING';
  } catch (e) {
    return 'ERR schema';
  }
})()
