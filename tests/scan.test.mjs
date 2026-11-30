// schil.js: de brug window.lessenaarSchil.scan() die de webapp later gebruikt (lessenaar-ios#8).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const SCRIPT = readFileSync(new URL('../Lessenaar/Resources/schil.js', import.meta.url), 'utf8');

function sandbox({ native = true } = {}) {
  const sent = [];
  const ctx = { Promise, Map, Error, Object, String, Number };
  if (native) ctx.webkit = { messageHandlers: { lessenaarSchil: { postMessage: m => sent.push(m) } } };
  ctx.window = ctx;
  vm.createContext(ctx);
  vm.runInContext(SCRIPT, ctx);
  return { ctx, sent, native: ctx.__lessenaarSchil };
}

test('zonder schil geen brug: de webapp toont dan geen knop', () => {
  const { ctx } = sandbox({ native: false });
  assert.equal(ctx.lessenaarSchil, undefined);
});

test('de brug is er, met precies scan(), en is niet te overschrijven', () => {
  const { ctx } = sandbox();
  assert.equal(typeof ctx.lessenaarSchil.scan, 'function');
  assert.deepEqual(Object.keys(ctx.lessenaarSchil), ['scan']);
  assert.ok(Object.isFrozen(ctx.lessenaarSchil));
  vm.runInContext('window.lessenaarSchil = 1', ctx);
  assert.equal(typeof ctx.lessenaarSchil.scan, 'function');
});

test('bewaard: de belofte geeft naam en aantal pagina\'s', async () => {
  const { ctx, sent, native } = sandbox();
  const p = ctx.lessenaarSchil.scan({ naam: 'Etude' });
  assert.deepEqual(JSON.parse(JSON.stringify(sent)), [{ type: 'scan', id: 1, naam: 'Etude' }]);
  native.done(1, { bewaard: true, naam: 'Etude.pdf', paginas: 3 });
  assert.deepEqual({ ...(await p) }, { bewaard: true, naam: 'Etude.pdf', paginas: 3 });
});

test('gestopt in de scanner of de bestandskiezer: resolve met bewaard false, geen fout', async () => {
  const { ctx, native } = sandbox();
  const p = ctx.lessenaarSchil.scan();
  native.done(1, { bewaard: false, paginas: 2 });
  assert.deepEqual({ ...(await p) }, { bewaard: false, paginas: 2 });
});

test('een fout van native wordt een afgewezen belofte met de reden', async () => {
  const { ctx, native } = sandbox();
  const p = ctx.lessenaarSchil.scan();
  native.fail(1, 'Geen toegang tot de camera');
  await assert.rejects(p, e => e.message === 'Geen toegang tot de camera');
});

test('één scan tegelijk; daarna kan de volgende', async () => {
  const { ctx, sent, native } = sandbox();
  const p = ctx.lessenaarSchil.scan();
  await assert.rejects(ctx.lessenaarSchil.scan(), e => e.message === 'bezig');
  assert.equal(sent.length, 1);
  native.done(1, { bewaard: false });
  await p;
  const q = ctx.lessenaarSchil.scan();
  assert.equal(sent[1].id, 2);
  native.done(2, { bewaard: true, naam: 'x.pdf', paginas: 1 });
  assert.equal((await q).bewaard, true);
});

test('antwoorden voor een onbekende of afgehandelde scan doen niets', async () => {
  const { ctx, native } = sandbox();
  native.done(99, { bewaard: true });
  native.fail(99, 'x');
  const p = ctx.lessenaarSchil.scan();
  native.done(1, { bewaard: true, naam: 'a.pdf', paginas: 1 });
  native.fail(1, 'te laat');
  assert.equal((await p).naam, 'a.pdf');
});

test('de voorgestelde naam is veilig als bestandsnaam', () => {
  const { ctx, sent } = sandbox();
  ctx.lessenaarSchil.scan({ naam: '  a/b\\c:d\n e  ' + 'x'.repeat(200) });
  assert.equal(sent[0].naam, ('a b c d e ' + 'x'.repeat(200)).slice(0, 80));
  ctx.__lessenaarSchil.done(1, {});
  ctx.lessenaarSchil.scan({ naam: 42 });
  assert.equal(sent[1].naam, '');
});
