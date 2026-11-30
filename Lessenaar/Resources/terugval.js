/* Terugval op de laatste goede versie (lessenaar-ios#8). Alleen lezen: dit script verandert niets aan de pagina.
   - vraag(ms, terugval): de expressie die native in de pagina draait → JSON van oordeel(peil(...)) of null.
   - peil(g): wat de schil van buitenaf over de pagina kan zien (versie, of het opstarten klaar is, de opslag, de zelftest).
   - oordeel(peil, { ms, terugval }): 'wacht' | 'goed' | 'draait' | 'kapot', met een reden in het Nederlands.
       goed   = geladen, opslag open en de zelftest van precies deze versie heeft niets rood → deze versie bewaren.
       draait = geladen, maar niet "goed" (zelftest rood, uit of nog niet klaar na 2 min) → niets bewaren, niets aanbieden.
       kapot  = laadt niet (script start niet, wit scherm) → keuze "Vorige versie gebruiken" / "Opnieuw proberen".
       In terugvalmodus is kapot ook: een andere origin of opslag, of de oude versie kan de bibliotheek niet openen.
   - bron(html): versie en pad van pdf.js uit de HTML van de site, om alleen precies de versie te bewaren die goed draaide.
   Native roept het aan met evaluateJavaScript (pagina) en JavaScriptCore (bron). Getest in tests/terugval.test.mjs. */
(function (root) {
  'use strict';
  const ORIGIN = 'https://ricardo0h.github.io';
  const LS_PREFIX = 'lessenaar.';
  const SCRIPT_MS = 4000;    // na didFinish: zo lang mag het duren voor het script van Lessenaar er is
  const BOOT_MS = 15000;     // na didFinish: zo lang mag "Bibliotheek openen…" (of een leeg scherm) blijven staan
  const GOED_MS = 120000;    // na didFinish: zo lang wachten op de zelftest (die zelf tot ±70 s kan duren)
  const ZONDER_ZELFTEST_MS = 30000;   // zelftest uitgezet in Instellingen: goed na een geslaagde start van zoveel tijd

  const ls = k => { try { return root.localStorage.getItem(LS_PREFIX + k); } catch (e) { return null; } };
  const json = k => { try { const v = ls(k); return v == null ? null : JSON.parse(v); } catch (e) { return null; } };
  // Bij documentStart vastgelegd, vóór de pagina zelf iets in de opslag kan zetten: kent deze opslag Lessenaar al?
  const begin = (() => {
    let origin = null;
    try { origin = root.location ? root.location.origin : null; } catch (e) { /* geen */ }
    let bekend = false;
    try {
      const st = root.localStorage;
      for (let i = 0; st && i < st.length && !bekend; i++) bekend = String(st.key(i)).indexOf(LS_PREFIX) === 0;
    } catch (e) { /* geen opslag: niet bekend */ }
    return { origin, bekend };
  })();
  const fouten = [];
  if (root.addEventListener) {
    root.addEventListener('error', e => { if (fouten.length < 3) fouten.push(String((e && e.message) || 'scriptfout').slice(0, 160)); });
  }

  // Top-level const/let van de pagina (APP_VERSION, store) zijn geen eigenschap van window en eval mag niet (CSP).
  // Daarom geeft native ze mee: vraag() bouwt de expressie die native met evaluateJavaScript in de pagina draait.
  function vraag(ms, terugval) {
    return '(function(){try{var t=window.__lessenaarTerugval;if(!t)return null;' +
      // Elke naam apart: crasht het script van de pagina vóór een const, dan gooit typeof daar (TDZ).
      "var g={};try{g.versie=typeof APP_VERSION==='undefined'?undefined:APP_VERSION;}catch(e){}" +
      "try{g.store=typeof store==='undefined'?undefined:store;}catch(e){}" +
      'return JSON.stringify(t.oordeel(t.peil(g),{ms:' + Math.max(0, Math.round(Number(ms) || 0)) + ',terugval:' + (terugval ? 'true' : 'false') + '}));' +
      '}catch(e){return null;}})()';
  }

  function peil(g) {
    const doc = root.document;
    const versie = g && g.versie;
    const store = g && g.store;
    let opslag = 'nog niet';
    if (store) opslag = store.kind !== 'local' ? 'anders' : (store.idb ? 'open' : 'dicht');
    let gestart = false;
    try {
      const main = doc && doc.getElementById('main');
      const tekst = main ? String(main.textContent || '').trim() : '';
      gestart = !!main && main.childElementCount > 0 && tekst !== 'Bibliotheek openen…';
    } catch (e) { /* niet gestart */ }
    const z = json('selftest');
    const zelftest = z && typeof z === 'object' && Array.isArray(z.parts)
      ? { versie: String(z.versie), rood: z.parts.filter(p => p && p.ok === false).map(p => String(p.key)) }
      : null;
    return {
      origin: begin.origin, bekend: begin.bekend,
      versie: typeof versie === 'string' ? versie : null,
      gestart, opslag, zelftest,
      zelftestUit: json('zelftest') === false,
      fouten: fouten.slice(),
    };
  }

  function oordeel(p, opties) {
    const ms = (opties && opties.ms) || 0, terugval = !!(opties && opties.terugval);
    const uit = (staat, reden) => ({ staat, reden, versie: (p && p.versie) || null });
    if (!p) return ms >= SCRIPT_MS ? uit('kapot', 'De pagina reageert niet.') : uit('wacht', '');
    if (p.origin !== ORIGIN) return uit('kapot', 'Verkeerd adres (' + p.origin + ').');
    if (terugval && !p.bekend) return uit('kapot', 'De vorige versie ziet je opslag niet. Ze is gestopt voordat ze iets kon doen.');
    if (!p.versie) {
      if (ms < SCRIPT_MS) return uit('wacht', '');
      return uit('kapot', 'Het script van Lessenaar start niet' + (p.fouten.length ? ' (' + p.fouten[0] + ')' : '') + '.');
    }
    if (p.opslag === 'dicht') {
      return terugval
        ? uit('kapot', 'De vorige versie kan je bibliotheek niet openen.')
        : uit('draait', 'De opslag gaat niet open; Lessenaar meldt dat zelf.');
    }
    if (!p.gestart || p.opslag === 'nog niet') {
      if (ms < BOOT_MS) return uit('wacht', '');
      return uit('kapot', 'Lessenaar blijft hangen bij het opstarten' + (p.fouten.length ? ' (' + p.fouten[0] + ')' : '') + '.');
    }
    if (terugval) return uit('draait', 'Vorige versie gestart.');
    if (p.opslag !== 'open') return uit('draait', 'Geen opslag op dit toestel.');
    if (p.zelftest && p.zelftest.versie === p.versie) {
      return p.zelftest.rood.length
        ? uit('draait', 'Zelftest rood: ' + p.zelftest.rood.join(', ') + '.')
        : uit('goed', 'Zelftest goed.');
    }
    if (p.zelftestUit) return ms >= ZONDER_ZELFTEST_MS ? uit('goed', 'Gestart; zelftest staat uit.') : uit('wacht', '');
    return ms >= GOED_MS ? uit('draait', 'Geen zelftest van deze versie gezien.') : uit('wacht', '');
  }

  // Versie en pdf.js-pad uit de HTML. De versie staat er zoals de build hem zet: const APP_VERSION_RAW = '…';
  function bron(html) {
    const s = String(html || '');
    const v = /const APP_VERSION_RAW = '([^'\\\n]*)';/.exec(s);
    const p = /const PDFJS = '(vendor\/[A-Za-z0-9._\/-]*\/)';/.exec(s);
    const versie = v && v[1].indexOf('__') !== 0 ? v[1] : null;
    const pdfjs = p && p[1].indexOf('..') < 0 ? p[1] : null;
    return { versie, pdfjs };
  }

  const api = { peil, oordeel, bron, vraag, ORIGIN };
  try { Object.defineProperty(root, '__lessenaarTerugval', { value: Object.freeze(api) }); } catch (e) { /* al gezet */ }
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : globalThis);
