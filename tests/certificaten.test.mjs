// De TestFlight-build maakt op elke schone runner een nieuw ontwikkelcertificaat; het account heeft een maximum. ci/asc.py
// trekt ze daarom in: vooraf wat eerdere builds achterlieten, achteraf dat van de build zelf. Deze test bewaakt wat er
// ingetrokken mag worden (nooit distributie, nooit een certificaat dat een mens aanmaakte) en dat de workflow het doet.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const CI = fileURLToPath(new URL('../ci/', import.meta.url));
const WORKFLOW = readFileSync(new URL('../.github/workflows/ios.yml', import.meta.url), 'utf8');

function py(functie, ...args) {
  const code = 'import sys, json; sys.path.insert(0, sys.argv[1]); import asc; '
    + 'print(json.dumps([c["id"] for c in getattr(asc, sys.argv[2])(*json.loads(sys.argv[3]))]))';
  return JSON.parse(execFileSync('python3', ['-c', code, CI, functie, JSON.stringify(args)], { encoding: 'utf8' }));
}
const cert = (id, certificateType, displayName, name = displayName) => ({ id, attributes: { certificateType, displayName, name } });
const CERTS = [
  cert('a', 'DEVELOPMENT', 'Created via API'),
  cert('b', 'DEVELOPMENT', 'Iemand Anders'),
  cert('c', 'DISTRIBUTION', 'Created via API'),
  cert('d', 'IOS_DEVELOPMENT', 'x', 'Apple Development: Created via API (ABC123)'),
  cert('e', 'IOS_DISTRIBUTION', 'Iemand Anders'),
  { id: 'f', attributes: {} },
];

test('vooraf: alleen ontwikkelcertificaten die een build via de API maakte', () => {
  assert.deepEqual(py('oude_buildcerts', CERTS), ['a', 'd']);
  assert.deepEqual(py('oude_buildcerts', []), []);
});

test('achteraf: alleen ontwikkelcertificaten die er vóór het archiveren niet waren', () => {
  assert.deepEqual(py('nieuwe_buildcerts', CERTS, ['b', 'c', 'd', 'e', 'f']), ['a']);
  assert.deepEqual(py('nieuwe_buildcerts', CERTS, []), ['a', 'b', 'd'], 'ook dan nooit distributie');
  assert.deepEqual(py('nieuwe_buildcerts', CERTS, ['a', 'b', 'c', 'd', 'e', 'f']), []);
});

test('de workflow ruimt op vóór het archiveren en erna, ook na een fout, en nooit twee builds tegelijk', () => {
  const job = WORKFLOW.slice(WORKFLOW.indexOf('\n  testflight:'), WORKFLOW.indexOf('\n  melden:'));
  const voor = job.indexOf('asc.py certs-voor'), archief = job.indexOf('-quiet archive'), na = job.indexOf('asc.py certs-na');
  const sleutelWeg = job.indexOf('rm -f "$ASC_KEY_PATH"');
  assert.ok(voor > 0 && voor < archief, 'certs-voor staat vóór het archiveren');
  assert.ok(na > archief && na < sleutelWeg, 'certs-na staat na het archiveren en vóór de sleutel weg is');
  assert.match(job.slice(job.lastIndexOf('- name:', na), na), /if: always\(\)/, 'certs-na draait ook als het archiveren mislukt');
  assert.match(job, /concurrency:\n\s+group: testflight\n\s+cancel-in-progress: false/, 'één TestFlight-build tegelijk');
});
