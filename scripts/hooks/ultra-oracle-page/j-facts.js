// scripts/hooks/ultra-oracle-page/j-facts.js — J-facts. What the page shows after a held send, as one JSON line for record.json.
(async () => {
  try {
    if (location.origin !== 'https://chatgpt.com') return 'ERR origin';
    const ed = document.querySelector('.ProseMirror');
    const form = ed && ed.closest('form');
    const ds = Array.from(document.querySelectorAll('[role=dialog]'))
      .filter((d) => d.getClientRects().length > 0 && d.checkVisibility({ visibilityProperty: true, opacityProperty: true }) && String(d.innerText || '').trim());
    const h = ds.length ? ds[0].querySelector('h1, h2') : null;
    const title = ds.length ? String((h && h.innerText) || ds[0].getAttribute('aria-label') || '') : '';
    return JSON.stringify({ dialogs: ds.length, chips: form ? form.querySelectorAll('button[aria-label^="Remove "]').length : 0,
      sentence: !!ed && String(ed.textContent || '').includes('Follow the instructions in the attached file.'),
      title: title.replace(/[^A-Za-z0-9 ,.'?!-]/g, '').slice(0, 80) });
  } catch (e) {
    return 'ERR schema';
  }
})()
