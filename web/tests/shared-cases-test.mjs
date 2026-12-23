#!/usr/bin/env node
// testcases/ (dwp #151): the cases db/run-stats.sql, the apps and the web
// all run, so the copies of each rule can't drift apart. Here, the run
// page's segments (timeline.js computeSegments) against
// testcases/foil-islands.json, and the wind at a moment (wind-at.js
// windAt) against testcases/wind-at.json.
//
//   node tests/shared-cases-test.mjs

import assert from 'node:assert';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadWeb } from '../lib/node-web.mjs';

const CASES = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'testcases');
const { component } = await loadWeb();
const { computeSegments } = await component('timeline.js');
const { FOIL_THRESHOLD_KPH } = await component('color.js');
const { windAt, MAX_WIND_GAP_MS, HELD_EXACT_MS } = await component('wind-at.js');

const doc = JSON.parse(fs.readFileSync(path.join(CASES, 'foil-islands.json'), 'utf8'));
assert.equal(doc.rule.foil_kmh, FOIL_THRESHOLD_KPH);
const T0 = Date.parse('2026-06-01T18:00:00Z');
for (const c of doc.cases) {
  const data = c.points.map(([t, speed, distance]) => ({ts: new Date(T0 + t * 1000), speed, distance}));
  const got = computeSegments(data).map(s => [(+s.start - T0) / 1000, (+s.end - T0) / 1000, s.onFoil]);
  assert.deepEqual(got, c.expect.segments, c.name);
}
console.log(`ok: ${doc.cases.length} foil-islands cases`);

const wind = JSON.parse(fs.readFileSync(path.join(CASES, 'wind-at.json'), 'utf8'));
assert.deepEqual(wind.rule, {max_gap_s: MAX_WIND_GAP_MS / 1000, held_exact_s: HELD_EXACT_MS / 1000});
const rows = wind.readings.map(([t, wavg, wgust, wlull, wdir]) => ({ts: new Date(t * 1000), wavg, wgust, wlull, wdir}));
const close = (a, b) => a == null ? b == null : b != null && Math.abs(a - b) < 1e-6;
for (const c of wind.cases) {
  const got = windAt(rows, c.t * 1000);
  if (c.expect == null) { assert.equal(got, null, c.name); continue; }
  assert(got, c.name);
  for (const k of ['wavg', 'wgust', 'wlull', 'wdir']) assert(close(got[k], c.expect[k]), `${c.name}: ${k} ${got[k]} != ${c.expect[k]}`);
  assert.equal(got.approx, c.expect.approx, c.name);
}
console.log(`ok: ${wind.cases.length} wind-at cases`);
