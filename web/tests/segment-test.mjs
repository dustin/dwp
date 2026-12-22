#!/usr/bin/env node
// The run page's segments: the up/down sequence (dwp #132), a run's first
// segment paddling out and its last paddling in, and a run that never foiled
// staying "Down" rather than being both at once; and each segment's best km
// (dwp #133), the fastest km the stretch itself covers.
//
//   node tests/segment-test.mjs
//
// timeline.js imports npm:d3 and npm:@observablehq/plot, which mean
// something only to Observable Framework. The loader hook maps d3 the same
// way data-test.mjs does (DWP_D3, set by bot-env.nix; else fetched once
// from jsDelivr into ~/.cache/dwp) and stubs Plot out: segmentStats never
// reaches it, only the chart helpers in the same file do.

import assert from 'node:assert';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire, register } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const COMPONENTS = path.join(HERE, '..', 'lib', 'components');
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
  if (spec === 'npm:d3' || spec === 'npm:@observablehq/plot')
    return { url: 'dwp-shim:' + spec, shortCircuit: true };
  return next(spec, ctx);
}
export function load(url, ctx, next) {
  if (url === 'dwp-shim:npm:d3') {
    return { format: 'module', shortCircuit: true, source:
      'const d3 = globalThis.dwpD3; export const { ' + names.join(', ') + ' } = d3; export default d3;' };
  }
  if (url === 'dwp-shim:npm:@observablehq/plot') {
    return { format: 'module', shortCircuit: true, source: 'export default {};' };
  }
  return next(url, ctx);
}
`;

const d3 = (globalThis.dwpD3 = createRequire(import.meta.url)(await d3Path()));
register('data:text/javascript,' + encodeURIComponent(hooks), {
  data: { names: Object.keys(d3).filter(k => /^[A-Za-z_$][\w$]*$/.test(k)) },
});
const { computeSegments, segmentStats } = await import(
  pathToFileURL(path.join(COMPONENTS, 'timeline.js'))
);
const { fastestKm } = await import(pathToFileURL(path.join(COMPONENTS, 'fastest-km.js')));

// A stretch of the track: one point every 10 s, each on or off the foil.
// computeSegments bridges a slow stretch shorter than 15 s into the up
// around it (db/run-stats.sql's rule), so a down here is three points.
const track = (speeds, start = Date.parse('2026-06-01T18:00:00Z')) =>
  speeds.map((speed, i) => ({
    ts: new Date(start + i * 10000),
    tsi: (start + i * 10000) / 1000,
    speed,
    distance: i * 30,
    distance_to_land: 500,
    hr: 120,
  }));

const rows = speeds => segmentStats(computeSegments(track(speeds)))
  .map(s => [s.label, s.paddle]);

// Paddle out, up, down, up, paddle in. Only the middles are up or down;
// the paddles carry no color (dwp #132).
assert.deepEqual(
  rows([5, 5, 5, 15, 15, 15, 5, 5, 5, 15, 15, 15, 5, 5, 5]),
  [['Paddle out', 'out'], ['Up', null], ['Down', null], ['Up', null], ['Paddle in', 'in']]
);

// Out and in, with the up between them.
assert.deepEqual(rows([5, 5, 5, 15, 15, 15, 5, 5, 5]), [
  ['Paddle out', 'out'], ['Up', null], ['Paddle in', 'in'],
]);

// A run that never foiled: the one segment is not both the first and the
// last, so it stays Down and paddles nowhere.
assert.deepEqual(rows([5, 5, 5]), [['Down', null]]);

// Set off already foiling: the first stays Up, and a down at the end is
// still paddling in.
assert.deepEqual(rows([15, 15, 15, 5, 5, 5]), [['Up', null], ['Paddle in', 'in']]);
assert.deepEqual(rows([15, 15, 15, 5, 5, 5, 15, 15, 15]), [
  ['Up', null], ['Down', null], ['Up', null],
]);

// A drop shorter than 15 s is bridged, as the stored stats bridge it: one
// up, not up, down, up.
assert.deepEqual(rows([5, 5, 5, 15, 15, 5, 5, 15, 15, 5, 5, 5]), [
  ['Paddle out', 'out'], ['Up', null], ['Paddle in', 'in'],
]);

// An up shorter than 15 s (here two points, 10 s apart) is no row of its
// own: it folds into the downs around it.
assert.deepEqual(rows([5, 5, 5, 15, 15, 15, 5, 5, 5, 15, 15, 5, 5, 5, 15, 15, 15, 5, 5, 5]), [
  ['Paddle out', 'out'], ['Up', null], ['Down', null], ['Up', null], ['Paddle in', 'in'],
]);
// Even at the ends, where it joins the paddle out or in, and with no real
// up at all, where the run is one Down.
assert.deepEqual(rows([5, 5, 5, 15, 15, 5, 5, 5, 15, 15, 15, 5, 5, 5, 15, 5, 5, 5]), [
  ['Paddle out', 'out'], ['Up', null], ['Paddle in', 'in'],
]);
assert.deepEqual(rows([5, 5, 5, 15, 15, 5, 5, 5]), [['Down', null]]);

// Synthesized points say nothing about being on the foil.
assert.deepEqual(
  segmentStats(computeSegments(track([5, 5, 5, 15, 15, 15, 5, 5, 5]).map((d, i) => (i === 4 ? {...d, synthetic: true, speed: null} : d))))
    .map(s => s.label),
  ['Paddle out', 'Up', 'Paddle in']
);

// The best km (dwp #133), reported on each segment's row as decimal minutes
// so the table's minutes() formatter reads it: the shortest time any span
// covering at least 1000 m took, and none at all in a stretch that never
// covers one.
//
// A stretch one point per step, 100 m further along and `sec` seconds later,
// at `speed` — so a km is exactly ten points and takes ten times the step.
const spaced = steps => {
  const start = Date.parse('2026-06-01T18:00:00Z');
  let t = start;
  return steps.map(([sec, speed], i) => {
    if (i) t += sec * 1000;
    return {
      ts: new Date(t),
      tsi: t / 1000,
      speed,
      distance: i * 100,
      distance_to_land: 500,
      hr: 120,
    };
  });
};
const bestKms = steps =>
  segmentStats(computeSegments(spaced(steps))).map(s => s.best_km);

// Ten 10 s steps is a km in 100 s; at 20 s a step, in 200.
assert.deepEqual(bestKms(Array(21).fill([10, 15])), [100 / 60]);
assert.deepEqual(bestKms(Array(21).fill([20, 15])), [200 / 60]);

// The quicker of two stretches wins, whichever comes first. Eleven quick
// points are needed before a whole km fits inside the quick part.
assert.deepEqual(
  bestKms([...Array(11).fill([20, 15]), ...Array(10).fill([5, 15])]),
  [50 / 60]
);
assert.deepEqual(
  bestKms([...Array(11).fill([5, 15]), ...Array(10).fill([20, 15])]),
  [50 / 60]
);

// Nine points reach only 900 m: no km to report. Ten reach exactly 1000 m,
// which is one.
assert.deepEqual(bestKms(Array(10).fill([10, 15])), [null]);
assert.deepEqual(bestKms(Array(11).fill([10, 15])), [100 / 60]);

// A real run's shape: paddles at either end too short to hold a km of their
// own, the foiling stretch between them not.
const run = segmentStats(computeSegments(spaced([
  ...Array(6).fill([20, 5]),
  ...Array(20).fill([10, 15]),
  ...Array(5).fill([20, 5]),
])));
assert.deepEqual(run.map(s => s.label), ['Paddle out', 'Up', 'Paddle in']);
assert.deepEqual(run.map(s => s.best_km), [null, 100 / 60, null]);

// fastestKm is the map's and the table's one definition (dwp #133), so it
// reports the span itself rather than a bare time: where the km began and
// ended, and the readings there.
const points = spaced(Array(11).fill([10, 15]));
assert.equal(fastestKm(points).duration, 100);
assert.deepEqual(
  [fastestKm(points).startReading.distance, fastestKm(points).endReading.distance],
  [0, 1000]
);
assert.equal(fastestKm(points).end, 10);
assert.equal(fastestKm(spaced(Array(10).fill([10, 15]))), null);

// An approximate route's even spacing would make up a fastest km, and so
// would a synthesized stretch.
assert.equal(fastestKm([...points.slice(0, 10), { ...points[10], synthetic: true }]), null);
assert.equal(fastestKm([{ ...points[0], approximate: true }, ...points.slice(1)]), null);

console.log('segment-test: ok');