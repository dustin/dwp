#!/usr/bin/env node
// Publish's JSON for the phone apps (db/app-json.mjs, dwp #103): run it on
// the apps' runs.csv fixture and a made-up track, and check what run.json
// and summary.json hold.
//
//   node tests/app-json-test.mjs

import assert from 'node:assert';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const RUNS = path.join(ROOT, 'apps/apple/DwpFeed/Tests/DwpFeedTests/Fixtures/site-runs.csv');
const ID = '919757cb-899e-49de-afa8-300280171ef9';
const T0 = 1797377461;

// 5 minutes paddling at 5 km/h, 20 on foil at 25 km/h, 5 paddling in: 1 s apart.
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'app-json-'));
const header = 'tsi,ts,date,time,lat,lon,speed,heading,hr,distance_orig,calories,nearest_land_lat,nearest_land_lon,avg_speed_15s,avg_speed_1k,distance,synthetic,distance_to_land';
const rows = [header];
let dist = 0;
for (let i = 0; i <= 1800; i++) {
  const kmh = i < 300 || i > 1500 ? 5 : 25;
  dist += kmh / 3.6;
  const lat = 20.94 - dist / 111195;
  const hr = kmh > 10 ? 150 : 110;
  rows.push([T0 + i, '', '', '', lat.toFixed(7), -156.35, kmh, '', hr, '', '', 20.94, -156.36, kmh, kmh,
             dist.toFixed(2), 'false', 1000].join(','));
}
const track = path.join(tmp, 'data.csv');
fs.writeFileSync(track, rows.join('\n') + '\n');
const acts = path.join(tmp, 'activities.csv');
fs.writeFileSync(acts, 'slug,kinds\nsup_foil,"board,foil,tail"\nsup,board\n');
// Trimmed: a minute walking down the beach before it (about 100 m north,
// 1.67 m a second), and nothing off the end.
const head = [];
for (let i = 60; i >= 1; i--) head.push([T0 - i, +(20.94 + i * 1.67 / 111195).toFixed(6), -156.35]);
const trimsFile = path.join(tmp, 'trims.json');
fs.writeFileSync(trimsFile, JSON.stringify({ [ID]: { start_tsi: T0, end_tsi: null, auto: true, head, tail: [] } }));
const out = path.join(tmp, 'run.json');
const summary = path.join(tmp, 'summary.json');
const job = path.join(tmp, 'job.json');
fs.writeFileSync(job, JSON.stringify({
  activities: acts,
  trims: trimsFile,
  riders: [{ rider: 'dustin', max_hr: 180, runs: RUNS, summary,
             tracks: [{ id: ID, track, out }, { id: 'not-a-run', track, out: path.join(tmp, 'no.json') }] }],
}));

// One run isn't in runs.csv: it fails alone (exit 1), and the rest are made.
let code = 0;
try {
  execFileSync('node', [path.join(ROOT, 'db/app-json.mjs'), job], { stdio: ['ignore', 'ignore', 'pipe'] });
} catch (e) {
  code = e.status;
  assert.match(String(e.stderr), /not-a-run: .*not in runs.csv/);
}
assert.equal(code, 1, 'a failed run makes the exit status 1');
assert(!fs.existsSync(path.join(tmp, 'no.json')));

const run = JSON.parse(fs.readFileSync(out, 'utf8'));
assert.equal(run.v, 1);
assert.equal(run.id, ID);
assert.deepEqual(run.show, { foil: true, downwind: true, foilDownwind: true });
// The fixture run's workout zones (hr_zones) win over max_hr.
assert.equal(run.zones.from, 'workout');
assert.equal(run.zones.seconds.reduce((a, b) => a + b, 0) >= 1790, true, 'every second is in a zone');
// About 9.4 km: 9 full kilometre splits and the rest, in order.
assert(run.splits.length >= 9 && run.splits.length <= 10, `splits: ${run.splits.length}`);
assert.deepEqual(run.splits.map(s => s.split), run.splits.map((_, i) => i + 1));
assert(run.splits.every(s => s.from_tsi <= s.to_tsi));
// On foil from 5 to 25 minutes: one flight of about 20 minutes at 25 km/h.
const ups = run.segments.filter(s => s.up);
assert.equal(ups.length, 1, `flights: ${JSON.stringify(run.segments.map(s => s.label))}`);
assert(Math.abs(ups[0].duration - 1200) <= 5, `flight ${ups[0].duration} s`);
assert(Math.abs(ups[0].speed_avg - 25) < 0.5);
assert(Math.abs(run.fastest_km.kmh - 25) < 0.5, `fastest km ${run.fastest_km.kmh}`);
// Callouts carry the reading they sit on, for the apps' scrub.
assert(run.callouts.every(c => c.tsi == null || (c.tsi >= T0 && c.tsi <= T0 + 1800)));

// The trim: what it cut off, how long and far (to the track's first point).
assert.equal(run.trim.auto, true);
assert.equal(run.trim.start_tsi, T0);
assert.equal(run.trim.end_tsi, null);
assert.equal(run.trim.head.points.length, 60);
assert.equal(run.trim.head.seconds, 60, 'from the first cut point to the track');
assert(Math.abs(run.trim.head.distance - 60 * 1.67 - 5 / 3.6) < 3, `head ${run.trim.head.distance} m`);
assert.deepEqual(run.trim.tail, { seconds: 0, distance: 0, points: [] });

const sum = JSON.parse(fs.readFileSync(summary, 'utf8'));
assert.equal(sum.rider, 'dustin');
assert.equal(sum.totals.runs, 2);
assert.equal(sum.totals.km, 20.7);
assert.deepEqual(Object.keys(sum.days).sort(), ['2024-07-01', '2026-12-15']);
assert(Array.isArray(sum.achievements));

fs.rmSync(tmp, { recursive: true });
console.log('app-json: ok');
