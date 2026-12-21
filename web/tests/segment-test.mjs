#!/usr/bin/env node
// The run page's up/down sequence (dwp #132): a run's first segment is
// paddling out and its last, paddling in, and a run that never foiled is
// the one segment and stays "Down" rather than being both at once.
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

// A stretch of the track: one point every 10 s, each on or off the foil.
// computeSegments wants a change to hold for MIN_DURATION_MS (5 s), so a
// run of one speed is one point too few to confirm a segment.
const track = (speeds, start = Date.parse('2026-06-01T18:00:00Z')) =>
  speeds.map((speed, i) => ({
    ts: new Date(start + i * 10000),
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
  rows([5, 5, 15, 15, 15, 5, 5, 15, 15, 5, 5, 5]),
  [['Paddle out', 'out'], ['Up', null], ['Down', null], ['Up', null], ['Paddle in', 'in']]
);

// Out and in, with the up between them.
assert.deepEqual(rows([5, 5, 15, 15, 5, 5, 5]), [
  ['Paddle out', 'out'], ['Up', null], ['Paddle in', 'in'],
]);

// A run that never foiled: the one segment is not both the first and the
// last, so it stays Down and paddles nowhere.
assert.deepEqual(rows([5, 5, 5]), [['Down', null]]);

// Set off already foiling: the first stays Up, and a down at the end is
// still paddling in.
assert.deepEqual(rows([15, 15, 5, 5, 5]), [['Up', null], ['Paddle in', 'in']]);
assert.deepEqual(rows([15, 15, 5, 5, 5, 15, 15]), [
  ['Up', null], ['Down', null], ['Up', null],
]);

console.log('segment-test: ok');