#!/usr/bin/env node
// testcases/ (dwp #151): the cases db/run-stats.sql, the apps and the web
// all run, so the copies of each rule can't drift apart. Here, the run
// page's segments (timeline.js computeSegments) against
// testcases/foil-islands.json.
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

const doc = JSON.parse(fs.readFileSync(path.join(CASES, 'foil-islands.json'), 'utf8'));
assert.equal(doc.rule.foil_kmh, FOIL_THRESHOLD_KPH);
const T0 = Date.parse('2026-06-01T18:00:00Z');
for (const c of doc.cases) {
  const data = c.points.map(([t, speed, distance]) => ({ts: new Date(T0 + t * 1000), speed, distance}));
  const got = computeSegments(data).map(s => [(+s.start - T0) / 1000, (+s.end - T0) / 1000, s.onFoil]);
  assert.deepEqual(got, c.expect.segments, c.name);
}
console.log(`ok: ${doc.cases.length} foil-islands cases`);
