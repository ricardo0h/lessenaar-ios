// De webview is alleen in een ontwikkelbuild te inspecteren. In een Release-build (TestFlight) zou de Web Inspector van
// een gekoppelde Mac de opslag van de pagina kunnen uitlezen, ook het sync-token. Swift kan hier niet draaien: de test
// leest de bron en eist dat elke `isInspectable = true` binnen `#if DEBUG … #endif` staat, en dat de archiefbuild in de
// CI Release is (anders zegt DEBUG niets).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';

const MAP = new URL('../Lessenaar/', import.meta.url);
const WORKFLOW = readFileSync(new URL('../.github/workflows/ios.yml', import.meta.url), 'utf8');

// Per regel: sta ik binnen een #if DEBUG (en niet in de #else-tak ervan)?
function buitenDebug(bron) {
  const stapel = [], fout = [];
  bron.split('\n').forEach((regel, i) => {
    const r = regel.trim();
    if (/^#if\b/.test(r)) stapel.push(/^#if\s+DEBUG\s*$/.test(r));
    else if (/^#(else|elseif)\b/.test(r)) { if (stapel.length) stapel[stapel.length - 1] = false; }
    else if (/^#endif\b/.test(r)) stapel.pop();
    else if (/isInspectable\s*=\s*true/.test(r.replace(/\/\/.*$/, '')) && !stapel.some(Boolean)) fout.push(i + 1);
  });
  return fout;
}

test('de controle zelf: herkent binnen en buiten #if DEBUG', () => {
  assert.deepEqual(buitenDebug('a\nwebView.isInspectable = true\n'), [2]);
  assert.deepEqual(buitenDebug('#if DEBUG\nwebView.isInspectable = true\n#endif\n'), []);
  assert.deepEqual(buitenDebug('#if DEBUG\n#else\nwebView.isInspectable = true\n#endif\n'), [3]);
  assert.deepEqual(buitenDebug('#if !DEBUG\nwebView.isInspectable = true\n#endif\n'), [2]);
  assert.deepEqual(buitenDebug('#if DEBUG\n#endif\nwebView.isInspectable = true\n'), [3]);
  assert.deepEqual(buitenDebug('// webView.isInspectable = true\n'), []);
});

test('de webview is alleen in een DEBUG-build inspecteerbaar', () => {
  const swift = readdirSync(MAP).filter(n => n.endsWith('.swift'));
  assert.ok(swift.length > 0, 'geen Swift-bestanden gevonden');
  for (const naam of swift) {
    const regels = buitenDebug(readFileSync(new URL(naam, MAP), 'utf8'));
    assert.deepEqual(regels, [], `${naam}: isInspectable = true buiten #if DEBUG op regel ${regels.join(', ')}`);
  }
});

test('de build voor TestFlight is een Release-build', () => {
  const archief = WORKFLOW.split('\n').findIndex(r => /\barchive\b/.test(r) && !/exportArchive/.test(r));
  assert.ok(archief >= 0, 'geen archive-stap gevonden in ios.yml');
  const stap = WORKFLOW.split('\n').slice(Math.max(0, archief - 6), archief + 3).join('\n');
  assert.match(stap, /-configuration Release\b/, 'de archiefbuild moet Release zijn: alleen dan staat DEBUG uit');
});
