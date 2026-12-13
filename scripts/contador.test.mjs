import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { runInNewContext } from 'node:vm';
const source = await readFile(new URL('../contador.js', import.meta.url), 'utf8');

function executar(ref) {
  const envios = [], cache = new Map(); let click;
  class Data extends Date { constructor() { super('2026-12-13T02:59:00Z'); } }
  runInNewContext(source, {
    URL, Intl, Date: Data, window: {}, location: { hostname: 'visusclipper.online', pathname: '/' },
    navigator: { webdriver: false, userAgent: 'unit-test' },
    document: { referrer: ref, addEventListener: (_, fn) => { click = fn; } },
    localStorage: { getItem: (k) => cache.get(k), setItem: (k, v) => cache.set(k, v) },
    fetch: (_, opts) => { envios.push(JSON.parse(opts.body).p_chaves); return Promise.resolve(); },
  });
  return { envios, cache, click };
}

test('origem só usa domínio real ou subdomínio; visita usa dia do Brasil', () => {
  assert(executar('https://www.google.com.br/path').envios[0].includes('o:google'));
  const outra = executar('https://google.com.br.example.test/');
  assert(outra.envios[0].includes('o:outro'));
  assert.equal(outra.cache.get('visus_contado'), '2026-12-12');
});

test('CTA nomeado registra o início do download sem depender do nome do arquivo', () => {
  const { click, envios } = executar('');
  click({ target: { closest: () => ({
    getAttribute: (k) => k === 'data-download' ? 'clipper' : '/release-v3.zip',
  }) } });
  assert.deepEqual(envios[1], ['d:clipper']);
});
