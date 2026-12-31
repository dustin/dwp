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
const { d3, component } = await loadWeb();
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

// Best km (dwp #246): fastest-km.js against testcases/best-km.json, as
// db/test_sql.py runs run-stats.sql on them.
const { fastestKm, JUMP_M, JUMP_MPS } = await component('fastest-km.js');
const bk = JSON.parse(fs.readFileSync(path.join(CASES, 'best-km.json'), 'utf8'));
assert.deepEqual(bk.rule, { km_m: 1000, jump_m: JUMP_M, jump_mps: JUMP_MPS });
for (const c of bk.cases) {
  const got = fastestKm(c.points.map(([t, distance]) => ({ tsi: T0 / 1000 + t, ts: new Date(T0 + t * 1000), distance })));
  if (c.expect_kmh == null) assert.equal(got, null, c.name);
  else assert(Math.abs(got?.kmh - c.expect_kmh) < 1e-5, `${c.name}: ${got?.kmh} != ${c.expect_kmh}`);
}
console.log(`ok: ${bk.cases.length} best-km cases`);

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

// Private destination overrides (#136): dest-override.js, as the live map uses it.
const dest = await component('dest-override.js');
const od = JSON.parse(fs.readFileSync(path.join(CASES, 'destination-override.json'), 'utf8'));
assert.deepEqual(od.rule, { window_s: dest.WINDOW_S, min_span_s: dest.MIN_SPAN_S, closing_ms: dest.CLOSING_MS, keep_s: dest.KEEP_S });
for (const c of od.cases) {
  const points = c.points.map(([t, lat, lon]) => ({ t, lat, lon }));
  assert.deepEqual(dest.seen(c.session, points, c.overrides, od.now), c.expect, c.name);
}
console.log(`ok: ${od.cases.length} destination-override cases`);

// Meters to land (#119): the live map's landDistance (land-distance.js); the apps' Land does
// the same and adds the bearing. The apps bundle the site's outlines.
const { landDistance } = await component('land-distance.js');
const land = JSON.parse(fs.readFileSync(path.join(CASES, 'land-distance.json'), 'utf8'));
for (const c of land.cases) {
  const got = landDistance({lat: c.lat, lon: c.lon}, land.rings);
  assert(Math.abs(got - c.expect.meters) <= land.rule.tolerance_m, `${c.name}: ${got} != ${c.expect.meters}`);
}
const ROOT = path.join(CASES, '..');
assert(fs.readFileSync(path.join(ROOT, 'web/lib/data/islands.json')).equals(
  fs.readFileSync(path.join(ROOT, 'apps/apple/DwpFeed/Sources/DwpFeed/Resources/islands.json'))),
  'apps islands.json differs from the site\'s: rerun db/islands/islands-geojson.py');
console.log(`ok: ${land.cases.length} land-distance cases`);

// Tide heights between NOAA's turns (#109): tides.js; the apps' TideCurve does
// the same, and their tides page lists tides.js's spots and stations.
const tides = await component('tides.js');
const tide = JSON.parse(fs.readFileSync(path.join(CASES, 'tide-curve.json'), 'utf8'));
assert.deepEqual(tide.spots, tides.SPOTS);
assert.deepEqual(tide.stations, tides.STATIONS);
const turns = tide.extremes.map(([t, height, high]) => ({time: new Date(t * 1000), height, high}));
const near = (a, b) => a == null ? b == null : b != null && Math.abs(a - b) < 1e-3;
for (const [t, ft] of tide.heights) assert(near(tides.heightAt(turns, new Date(t * 1000)), ft), `height at ${t}`);
for (const l of tide.levels) {
  const xs = tides.crossings(turns, l.level);
  assert.equal(xs.length, l.crossings.length, `crossings of ${l.level}`);
  xs.forEach((x, i) => assert(near(+x.time / 1000, l.crossings[i][0]) && x.rising === l.crossings[i][1], `crossing ${i} of ${l.level}`));
  const spans = tides.enoughSpans(turns, l.level, new Date(tide.span[0] * 1000), new Date(tide.span[1] * 1000));
  assert.deepEqual(spans.map(s => [+s.start / 1000, +s.end / 1000]).map(s => s.map(v => Math.round(v * 1000) / 1000)), l.spans, `spans over ${l.level}`);
}
console.log(`ok: ${tide.heights.length} tide heights, ${tide.levels.length} levels`);

// testcases/gear-stats.json: the foils and boards pages' numbers
// (gear-stats.js statsOf), which the phone gear pages also work out.
{
  const { statsOf, foilSpeed } = await component('gear-stats.js');
  const { fetchMeta } = await component('data.js');
  const gear = JSON.parse(fs.readFileSync(path.join(CASES, 'gear-stats.json'), 'utf8'));
  const runs = await fetchMeta(() => ({ csv: () => Promise.resolve(d3.csvParse(gear.runs_csv, d3.autoType)) }), { all: true });
  const num = v => (v == null || Number.isNaN(v)) ? null : v;
  const best = (r, v) => r ? [v, String(r.id)] : null;
  for (const c of gear.cases) {
    const s = statsOf(runs.filter(r => c.ids.includes(String(r.id))));
    const got = {
      sessions: s.sessions, time: s.time, dist: s.dist, paddle_ups: s.paddle_ups, pct_on_foil: num(s.pct_dist_on_foil),
      foil_time: s.foil_time, foil_dist: s.foil_dist, foil_speed: num(s.foil_speed), avg_hr: num(s.avg_hr),
      first: s.first == null ? null : +s.first / 1000, last: s.last == null ? null : +s.last / 1000,
    };
    for (const [k, v] of Object.entries(got)) assert(close(v, c.expect[k]), `${c.name}: ${k} ${v} != ${c.expect[k]}`);
    const bests = {
      best_foil_speed: best(s.best_foil_speed, s.best_foil_speed && foilSpeed(s.best_foil_speed)),
      min_hr: best(s.min_hr, s.min_hr?.min_foiling_hr), min_avg_hr: best(s.min_avg_hr, s.min_avg_hr?.avg_foiling_hr),
      max_speed: best(s.max_speed, s.max_speed?.max_speed_kmh), best_km: best(s.max_speed_1k, s.max_speed_1k?.max_speed_1k),
      longest_seg: best(s.longest_seg, s.longest_seg?.longest_segment_distance),
      longest_run: best(s.longest_run, s.longest_run?.distance_km), max_dist: best(s.max_dist, s.max_dist?.max_distance),
    };
    for (const [k, v] of Object.entries(c.expect.bests)) {
      const g = bests[k];
      assert(v == null ? g == null : g != null && close(g[0], v[0]) && g[1] === v[1], `${c.name}: ${k} ${JSON.stringify(g)} != ${JSON.stringify(v)}`);
    }
  }
  console.log(`ok: ${gear.cases.length} gear-stats cases`);
}

// pin-edits.json icons (pin-icon.js): what counts as one emoji.
{
  const { pinIcon } = await import('../lib/components/pin-icon.js');
  const pins = JSON.parse(fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../../testcases/pin-edits.json'), 'utf8'));
  for (const c of pins.icons) {
    assert.strictEqual(pinIcon(c.icon), c.refused ? undefined : c.ok, `pin icon ${JSON.stringify(c.icon)}`);
  }
  console.log(`ok: ${pins.icons.length} pin icon cases`);
}

// Who's ahead on one clock (whos-ahead.js): the compare and together pages;
// the apps' RunsOnOneClock does the same.
{
  const wa = await component('whos-ahead.js');
  const doc = JSON.parse(fs.readFileSync(path.join(CASES, 'whos-ahead.json'), 'utf8'));
  assert.equal(doc.rule.loop_m, wa.LOOP_M);
  const tol = doc.rule.tolerance_m;
  const near = (a, b) => (a == null ? b == null : b != null && Math.abs(a - b) <= tol);
  let n = 0;
  for (const g of doc.groups) {
    const clock = wa.onOneClock(g.tracks.map(t => t.points.map(([t, lat, lon, distance]) => ({t, lat, lon, distance}))), {together: g.together});
    assert.equal(clock.line == null, g.loop, `${g.name}: loop`);
    for (const c of g.cases) {
      const at = `${g.name} at ${c.c}`;
      c.progress.forEach((p, i) => assert(near(wa.progress(clock, i, c.c), p), `${at}: progress ${i}`));
      assert(near(wa.ahead(clock, c.c), c.ahead), `${at}: ahead`);
      const l = wa.leader(clock, c.c);
      assert.equal(l?.index ?? null, c.leader, `${at}: leader`);
      assert(near(l?.by ?? null, c.by), `${at}: by`);
      n++;
    }
  }
  console.log(`ok: ${n} whos-ahead times in ${doc.groups.length} groups`);
}

// edit-rows.json (edit-rows.js): the Edits list's outcomes and "Use mine".
{
  const rows = await import('../lib/components/edit-rows.js');
  const doc = JSON.parse(fs.readFileSync(path.join(CASES, 'edit-rows.json'), 'utf8'));
  for (const c of doc.cases) {
    const got = c.rows.map(e => ({ outcome: rows.outcome(e, c.rows), again: rows.again(e, c.rows) != null }));
    assert.deepStrictEqual(got, c.expect, c.name);
  }
  console.log(`ok: ${doc.cases.length} edit-rows cases`);
}

// Display units (#255): units.js, which formatters.js reads, against
// testcases/units.json, as the apps' Units run them.
const U = await component('units.js');
const uc = JSON.parse(fs.readFileSync(path.join(CASES, 'units.json'), 'utf8'));
assert.deepEqual(uc.rule.choices, U.CHOICES);
assert.deepEqual(uc.rule.defaults, U.DEFAULTS);
assert.deepEqual(uc.rule.wind_per_kn, U.WIND_PER_KN);
assert.deepEqual(uc.rule.speed_per_kmh, U.SPEED_PER_KMH);
assert.deepEqual(uc.rule.distance_unit_m, U.DISTANCE_UNIT_M);
assert.deepEqual(uc.rule.height_per_ft, U.HEIGHT_PER_FT);
assert.deepEqual(uc.rule.labels, U.LABELS);
for (const c of uc.cases) {
  const u = U.makeUnits(c.prefs);
  const args = ['clock', 'date'].includes(c.fn) ? [new Date(c.input[0] * 1000)] : c.input;
  assert.equal(u[c.fn](...args), c.expect, c.name);
}
console.log(`ok: ${uc.cases.length} units cases`);
