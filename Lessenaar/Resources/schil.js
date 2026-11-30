/* Bladmuziek scannen vanuit de iOS-schil (lessenaar-ios#8).
   De schil biedt de pagina één brug aan: window.lessenaarSchil.scan(opties) → Promise.
   Native opent de documentscanner van iOS (VisionKit, meerdere pagina's), maakt er één PDF van en opent de
   bestandskiezer om hem te bewaren (bijv. de NAS-map `bladmuziek` via SMB in Bestanden). De PDF gaat niet naar de
   pagina en niet naar het netwerk: alleen naar de plek die Ricardo kiest.
   De webapp toont een knop alleen als de brug er is: `window.lessenaarSchil && typeof window.lessenaarSchil.scan === 'function'`.

   scan({ naam }) — naam (optioneel): voorstel voor de bestandsnaam, zonder .pdf; Ricardo kan hem nog aanpassen.
     → resolve { bewaard: true, naam: 'Scan 2026-11-30 14.05.pdf', paginas: 3 }   bewaard in de gekozen map
     → resolve { bewaard: false, paginas: 0 | n }                                  gestopt (scanner of bestandskiezer)
     → reject Error   'bezig' (er loopt al een scan), of de reden waarom het niet lukte (geen camera, geen toestemming…)
   Berichten naar native: { type: 'scan', id, naam }. Native antwoordt met __lessenaarSchil.done(id, res) of .fail(id, reden). */
(function (root) {
  'use strict';
  const wk = root.webkit && root.webkit.messageHandlers && root.webkit.messageHandlers.lessenaarSchil;
  if (!wk || root.lessenaarSchil) return;

  const pending = new Map();
  let next = 0;

  function scan(opties) {
    if (pending.size) return Promise.reject(new Error('bezig'));
    const raw = opties && typeof opties.naam === 'string' ? opties.naam : '';
    const naam = raw.replace(/[\u0000-\u001f\u007f/\\:]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 80);
    const id = ++next;
    return new Promise((resolve, reject) => {
      pending.set(id, { resolve, reject });
      try { wk.postMessage({ type: 'scan', id, naam }); } catch (e) { pending.delete(id); reject(new Error('schil niet bereikbaar')); }
    });
  }

  function done(id, res) {
    const p = pending.get(id); if (!p) return;
    pending.delete(id);
    const r = res || {};
    p.resolve(r.bewaard === true
      ? { bewaard: true, naam: String(r.naam || ''), paginas: Number(r.paginas) || 0 }
      : { bewaard: false, paginas: Number(r.paginas) || 0 });
  }
  function fail(id, reden) {
    const p = pending.get(id); if (!p) return;
    pending.delete(id);
    p.reject(new Error(String(reden || 'scannen lukte niet')));
  }

  Object.defineProperty(root, 'lessenaarSchil', { value: Object.freeze({ scan }), enumerable: true });
  Object.defineProperty(root, '__lessenaarSchil', { value: Object.freeze({ done, fail }) });
})(typeof window !== 'undefined' ? window : globalThis);
