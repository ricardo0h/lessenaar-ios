// terugval.js: wanneer de schil een versie "goed" noemt, wanneer "kapot", en wat hij uit de HTML leest (lessenaar-ios#8).
// Het contract met de webapp (namen en vormen die terugval.js leest) wordt tegen de gepubliceerde site gecontroleerd.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const SCRIPT = readFileSync(new URL('../Lessenaar/Resources/terugval.js', import.meta.url), 'utf8');
const SITE = 'https://ricardo0h.github.io/lessenaar/';
const ORIGIN = 'https://ricardo0h.github.io';

async function pageSource() {
  if (process.env.LESSENAAR_HTML) return readFileSync(process.env.LESSENAAR_HTML, 'utf8');
  const r = await fetch(SITE);
  assert.equal(r.status, 200, 'gepubliceerde site niet bereikbaar');
  return r.text();
}

// Een nagebootste pagina: localStorage, #main, en de top-level bindingen van Lessenaar als echte const/let.
function page({ origin = ORIGIN, ls = {}, main = null, globals = '' } = {}) {
  const store = new Map(Object.entries(ls));
  const localStorage = { getItem: k => (store.has(k) ? store.get(k) : null), setItem: (k, v) => store.set(k, String(v)),
    key: i => [...store.keys()][i] ?? null, get length() { return store.size; } };
  const listeners = {};
  const ctx = {
    location: { origin }, localStorage, JSON, Math, Number, String, Array, Object,
    document: { getElementById: id => (id === 'main' ? main : null) },
    addEventListener: (t, f) => { (listeners[t] = listeners[t] || []).push(f); },
  };
  ctx.window = ctx;
  vm.createContext(ctx);
  vm.runInContext(SCRIPT, ctx);
  if (globals) vm.runInContext(globals, ctx);
  const ask = (ms, terugval) => {
    const out = vm.runInContext(ctx.__lessenaarTerugval.vraag(ms, terugval), ctx);
    return out == null ? null : JSON.parse(out);
  };
  return { ctx, ask, ls: store, fire: (t, e) => (listeners[t] || []).forEach(f => f(e)) };
}
const opened = { childElementCount: 3, textContent: 'Vandaag' };
const booting = { childElementCount: 1, textContent: 'Bibliotheek openen…' };
const zelftest = (versie, rood = []) => JSON.stringify({ versie, at: 1, parts: [
  { key: 'opslag', ok: true }, { key: 'sync', ok: null }, ...rood.map(key => ({ key, ok: false }))] });
const lessenaar = (versie, idb = true) => `const APP_VERSION = ${JSON.stringify(versie)}; let store = { kind: 'local', idb: ${idb ? '{}' : 'null'} };`;
const bekend = { 'lessenaar.selftestVer': '"v1"' };

test('goed: geladen, opslag open en de zelftest van precies deze versie zonder rood', () => {
  const p = page({ main: opened, ls: { ...bekend, 'lessenaar.selftest': zelftest('v1') }, globals: lessenaar('v1') });
  assert.deepEqual(p.ask(5000, false), { staat: 'goed', reden: 'Zelftest goed.', versie: 'v1' });
});

test('niet goed: zelftest rood, of van een andere versie (wacht dan, en na 2 min draait hij zonder bewaren)', () => {
  const rood = page({ main: opened, ls: { 'lessenaar.selftest': zelftest('v1', ['laden']) }, globals: lessenaar('v1') });
  assert.equal(rood.ask(5000, false).staat, 'draait');
  assert.match(rood.ask(5000, false).reden, /laden/);
  const oud = page({ main: opened, ls: { 'lessenaar.selftest': zelftest('v0') }, globals: lessenaar('v1') });
  assert.equal(oud.ask(60000, false).staat, 'wacht');
  assert.equal(oud.ask(120000, false).staat, 'draait');
});

test('zelftest uitgezet: goed na 30 s geslaagde start', () => {
  const p = page({ main: opened, ls: { 'lessenaar.zelftest': 'false' }, globals: lessenaar('v1') });
  assert.equal(p.ask(10000, false).staat, 'wacht');
  assert.equal(p.ask(30000, false).staat, 'goed');
});

test('kapot: het script van Lessenaar start niet (na 4 s), met de eerste scriptfout als reden', () => {
  const p = page({ main: null });
  assert.equal(p.ask(1000, false).staat, 'wacht');
  p.fire('error', { message: 'SyntaxError: Unexpected token' });
  const o = p.ask(4000, false);
  assert.equal(o.staat, 'kapot');
  assert.match(o.reden, /start niet \(SyntaxError/);
});

test('kapot: blijft hangen op "Bibliotheek openen…" of een leeg scherm (na 15 s)', () => {
  const p = page({ main: booting, globals: lessenaar('v1') });
  assert.equal(p.ask(10000, false).staat, 'wacht');
  assert.equal(p.ask(15000, false).staat, 'kapot');
  const leeg = page({ main: { childElementCount: 0, textContent: '' }, globals: lessenaar('v1') });
  assert.equal(leeg.ask(15000, false).staat, 'kapot');
});

test('nieuwe versie met een dichte opslag: draait (geen terugval, geen bewaren); de webapp meldt het zelf', () => {
  const p = page({ main: opened, ls: { 'lessenaar.selftest': zelftest('v1') }, globals: lessenaar('v1', false) });
  assert.equal(p.ask(5000, false).staat, 'draait');
});

test('terugval: dezelfde origin en een opslag die Lessenaar al kent, anders meteen kapot', () => {
  const ok = page({ main: opened, ls: bekend, globals: lessenaar('v0') });
  assert.equal(ok.ask(2000, true).staat, 'draait');
  const anders = page({ origin: 'null', main: opened, ls: bekend, globals: lessenaar('v0') });
  assert.equal(anders.ask(0, true).staat, 'kapot');
  const leeg = page({ main: opened, ls: { 'iets.anders': '1' }, globals: lessenaar('v0') });
  assert.equal(leeg.ask(0, true).staat, 'kapot');
  const zonderZelftest = page({ main: opened, ls: { 'lessenaar.zelftest': 'false' }, globals: lessenaar('v0') });
  assert.equal(zonderZelftest.ask(2000, true).staat, 'draait');
  assert.match(leeg.ask(0, true).reden, /ziet je opslag niet/);
});

test('terugval: "bekend" is vastgelegd vóór de pagina zelf iets in localStorage zette', () => {
  const p = page({ main: opened, ls: {}, globals: lessenaar('v0') });
  p.ls.set('lessenaar.selftestVer', '"v0"');   // de oude pagina schrijft hem bij het opstarten
  assert.equal(p.ask(0, true).staat, 'kapot');
});

test('terugval: de oude versie kan de bibliotheek niet openen → kapot (stoppen)', () => {
  const p = page({ main: opened, ls: bekend, globals: lessenaar('v0', false) });
  assert.equal(p.ask(2000, true).staat, 'kapot');
  assert.match(p.ask(2000, true).reden, /bibliotheek niet openen/);
});

test('terugval bewaart nooit: ook met een groene zelftest is het oordeel draait', () => {
  const p = page({ main: opened, ls: { ...bekend, 'lessenaar.selftest': zelftest('v0') }, globals: lessenaar('v0') });
  assert.equal(p.ask(5000, true).staat, 'draait');
});

test('zonder terugval.js geeft de vraag null (native rekent dat als "pagina reageert niet")', () => {
  const ctx = { window: {} }; vm.createContext(ctx);
  const src = (await_ => { const c = { window: null }; c.window = c; vm.createContext(c); vm.runInContext(SCRIPT, c); return c.__lessenaarTerugval.vraag(1, false); })();
  assert.equal(vm.runInContext(src, ctx), null);
});

test('bron: versie en pdf.js-pad uit de HTML; een niet-gebouwde pagina of een vreemd pad geeft null', () => {
  const c = { window: null }; c.window = c; vm.createContext(c); vm.runInContext(SCRIPT, c);
  const { bron } = c.__lessenaarTerugval;
  assert.deepEqual({ ...bron("const APP_VERSION_RAW = '2026-11-30 · abc1234';\nconst PDFJS = 'vendor/pdfjs-3.11.174/';") },
    { versie: '2026-11-30 · abc1234', pdfjs: 'vendor/pdfjs-3.11.174/' });
  assert.equal(bron("const APP_VERSION_RAW = '__LESSENAAR_VERSIE__';").versie, null);
  assert.equal(bron("const PDFJS = 'vendor/../x/';").pdfjs, null);
  assert.equal(bron("const PDFJS = 'https://cdn.example/';").pdfjs, null);
});

test('live site: wat terugval.js leest, bestaat zo in Lessenaar', async () => {
  const src = await pageSource();
  const c = { window: null }; c.window = c; vm.createContext(c); vm.runInContext(SCRIPT, c);
  const b = c.__lessenaarTerugval.bron(src);
  assert.ok(b.versie, 'APP_VERSION_RAW niet gevonden of niet gebouwd');
  assert.ok(b.pdfjs, 'const PDFJS niet gevonden');
  assert.ok(src.includes("const APP_VERSION = APP_VERSION_RAW"), 'APP_VERSION');
  assert.match(src, /\nlet store\b/, 'top-level let store');
  assert.ok(src.includes("this.kind = 'local'") && src.includes('this.idb = null'), 'LocalStore.kind/idb');
  assert.ok(src.includes("localStorage.getItem('lessenaar.' + k)"), 'LS-prefix lessenaar.');
  assert.ok(src.includes("LS.set('selftest', res)") && src.includes("LS.set('selftestVer', APP_VERSION)"), 'zelftest in localStorage');
  assert.ok(src.includes('const res = { versie: APP_VERSION, at: Date.now(), parts }'), 'vorm van het zelftestresultaat');
  assert.ok(src.includes("filter(p => p.ok === false)"), 'rood = ok === false');
  assert.ok(src.includes("LS.get('zelftest', true) === false"), 'zelftest uit');
  assert.ok(src.includes("'Bibliotheek openen…'") && src.includes('id="main"'), '#main en de opstarttekst');
});

test('regels voor terugvalmodus (Terugval.swift): geldige JSON, GitHub-API dicht, regex zonder | (WebKit kent dat niet)', () => {
  const swift = readFileSync(new URL('../Lessenaar/Terugval.swift', import.meta.url), 'utf8');
  const start = swift.indexOf('static let regels');
  const end = swift.indexOf('\n\n', start);
  const json = [...swift.slice(start, end).matchAll(/#"(.*?)"#/g)].map(m => m[1]).join('');
  const rules = JSON.parse(json);
  const filters = rules.map(r => (assert.equal(r.action.type, 'block'), r.trigger['url-filter']));
  for (const f of filters) assert.ok(!f.includes('|'), f);
  const blocked = url => filters.some(f => new RegExp(f).test(url));
  assert.ok(blocked('https://api.github.com/repos/x/y/contents/backup/lessenaar.json'));
  assert.ok(blocked('https://fonts.googleapis.com/css2?family=x'));
  assert.ok(!blocked('https://ricardo0h.github.io/lessenaar/vendor/pdfjs-3.11.174/pdf.min.js'));
});
