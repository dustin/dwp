#!/usr/bin/env node
// data.js's runs filter (dwp #98), on a fixture instead of the CDN:
// fetchMeta gives pages the rider's downwind runs only, { all: true }
// every run (the runs table), and a runs.csv with no downwind column at
// all counts every run (they were all downwinds before the migration).
//
//   node tests/data-test.mjs
//
// The web code runs under Node through lib/node-web.mjs.

import assert from 'node:assert';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadWeb } from '../lib/node-web.mjs';

const FIXTURE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'fixtures', 'runs.csv');
const { d3, component } = await loadWeb();
const { fetchMeta } = await component('data.js');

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
// Each activity counts its own experience (#156).
const mixed = 'id,ts,activity,downwind,distance_km,duration_sec\nr1,1762128000,sup_foil,true,10,3600\nr2,1762214400,sup,true,4,1800\nr3,1762300800,sup,true,5,1800\nr4,1762387200,sup_foil,true,12,3600\n';
const mixedRuns = await fetchMeta(() => ({ csv: ({ typed } = {}) => Promise.resolve(d3.csvParse(mixed, typed ? d3.autoType : undefined)) }));
assert.deepEqual(mixedRuns.map(r => [r.id, r.runs_before, r.sec_before]), [['r1', 0, 0], ['r2', 0, 0], ['r3', 1, 1800], ['r4', 1, 3600]]);

const old = 'id,ts,foil,distance_km,duration_sec\nr1,1762128000,ART 999,10,3600\nr2,1762214400,ART 999,5,1800\n';
const oldFile = () => ({ csv: ({ typed } = {}) => Promise.resolve(d3.csvParse(old, typed ? d3.autoType : undefined)) });
assert.equal((await fetchMeta(oldFile)).length, 2);

console.log('data-test: ok');