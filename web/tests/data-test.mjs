#!/usr/bin/env node
// data.js's runs filter (dwp #98), on a fixture instead of the CDN:
// fetchMeta gives pages the rider's downwind runs only, { all: true }
// every run (the runs table), and a runs.csv with no downwind column at
// all counts every run (they were all downwinds before the migration).
//
//   node tests/data-test.mjs
//
// The web code imports npm:d3 and observablehq:stdlib, which mean
// something only to Observable Framework, so a loader hook maps them the
// same way bot/achievements.mjs does (DWP_D3, set by bot-env.nix; else
// fetched once from jsDelivr into ~/.cache/dwp).

import assert from 'node:assert';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire, register } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

process.env.TZ ||= 'Pacific/Honolulu';
globalThis.location ??= new URL('https://dustin.downwind.pro/'); // data.js reads it

const HERE = path.dirname(fileURLToPath(import.meta.url));
const COMPONENTS = path.join(HERE, '..', 'lib', 'components');
const FIXTURE = path.join(HERE, 'fixtures', 'runs.csv');
const D3_URL = 'https://cdn.jsdelivr.net/npm/d3@7.9.0/dist/d3.min.js';

async function d3Path() {
  if (process.env.DWP_D3) return process.env.DWP_D3;
  const cached = path.join(os.homedir(), '.cache', 'dwp', 'd3-7.9.0.min.js');
  if (!fs.existsSync(cached)) {
    const res = await fetch(D3_URL);
    if (!res.ok) throw new Error(`${D3_URL}: ${res.status}`);
    fs.mkdirSync(path.dirname(cached), { recursive: true });
    fs.writeFileSync(cached, Buffer.from(await res.arrayBuffer()));
  }
  return cached;
}

const hooks = `
let names;
export function initialize(data) { names = data.names; }
export function resolve(spec, ctx, next) {
  if (spec === 'npm:d3' || spec === 'observablehq:stdlib')
    return { url: 'dwp-shim:' + spec, shortCircuit: true };
  return next(spec, ctx);
}
export function load(url, ctx, next) {
  if (url === 'dwp-shim:npm:d3') {
    return { format: 'module', shortCircuit: true, source:
      'const d3 = globalThis.dwpD3; export const { ' + names.join(', ') + ' } = d3; export default d3;' };
  }
  if (url === 'dwp-shim:observablehq:stdlib') {
    return { format: 'module', shortCircuit: true, source: 'export const FileAttachment = () => { throw new Error("no FileAttachment in node"); };' };
  }
  return next(url, ctx);
}
`;

const d3 = (globalThis.dwpD3 = createRequire(import.meta.url)(await d3Path()));
register('data:text/javascript,' + encodeURIComponent(hooks), {
  data: { names: Object.keys(d3).filter(k => /^[A-Za-z_$][\w$]*$/.test(k)) },
});
const { fetchMeta } = await import(pathToFileURL(path.join(COMPONENTS, 'data.js')));

const text = fs.readFileSync(FIXTURE, 'utf8');
const file = () => ({ csv: ({ typed } = {}) => Promise.resolve(d3.csvParse(text, typed ? d3.autoType : undefined)) });

// Downwind runs only by default.
const dw = await fetchMeta(file);
assert.deepEqual(dw.map(r => r.id), ['r1', 'r3'], 'the wing run is out of the default fetch');
assert(!dw.some(r => r.activity === 'wing'));

// Experience counts downwinds alone: r3 went in after one run, not two.
const r3 = dw.find(r => r.id === 'r3');
assert.equal(r3.runs_before, 1);
assert.equal(r3.sec_before, 3600);

// { all: true } keeps every run, for the runs table.
const all = await fetchMeta(file, { all: true });
assert.deepEqual(all.map(r => r.id), ['r1', 'r2', 'r3']);
const wing = all.find(r => r.id === 'r2');
assert.equal(wing.activity, 'wing');
assert.equal(wing.downwind, false);
// Experience still counts downwinds alone in the full list (#118).
assert.equal(all.find(r => r.id === 'r3').runs_before, 1);

// A runs.csv with no downwind column (published before the migration):
// every run in it is a downwind, so all of them count.
const old = 'id,ts,foil,distance_km,duration_sec\nr1,1762128000,ART 999,10,3600\nr2,1762214400,ART 999,5,1800\n';
const oldFile = () => ({ csv: ({ typed } = {}) => Promise.resolve(d3.csvParse(old, typed ? d3.autoType : undefined)) });
assert.equal((await fetchMeta(oldFile)).length, 2);

console.log('data-test: ok');