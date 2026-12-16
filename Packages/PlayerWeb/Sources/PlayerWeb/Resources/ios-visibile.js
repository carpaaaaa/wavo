// Solo su iPhone e iPad. La pagina crede di essere sempre in primo piano: il lettore del sito, quando la pagina si
// nasconde (app in secondo piano, schermo bloccato), stacca la sorgente del brano (`removeAttribute('src')` e `load()`,
// visto l'11 dic 2026 nel lettore del sito). È il blocco dell'ascolto in secondo piano del sito, aggirato per scelta
// di carpa («Anche a schermo spento», 11 dic 2026), come la pubblicità sul Mac. Un aggiornamento del sito può romperlo.
(() => {
  try {
    Object.defineProperty(Document.prototype, 'hidden', { get() { return false; }, configurable: true });
    Object.defineProperty(Document.prototype, 'visibilityState', { get() { return 'visible'; }, configurable: true });
    Object.defineProperty(Document.prototype, 'webkitHidden', { get() { return false; }, configurable: true });
    Object.defineProperty(Document.prototype, 'webkitVisibilityState', { get() { return 'visible'; }, configurable: true });
  } catch (e) {}
  // il «blur» si ferma solo per la finestra e la pagina: quello dei campi (accesso, consenso) deve passare
  const ferma = (e) => { if (e.type !== 'blur' || e.target === window || e.target === document) e.stopImmediatePropagation(); };
  for (const t of ['visibilitychange', 'webkitvisibilitychange', 'pagehide', 'freeze', 'blur']) { window.addEventListener(t, ferma, true); document.addEventListener(t, ferma, true); }
})();
