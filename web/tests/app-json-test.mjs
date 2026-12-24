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
// A second rider for courses (dwp #155): eleven Maliko → Kahului Harbor
// times, one a day, and an untimed run.
const SECS = [3000, 2800, 2900, 2700, 3100, 2750, 2650, 2950, 2600, 2850, 2700];
const courseRuns = path.join(tmp, 'course-runs.csv');
fs.writeFileSync(courseRuns, ['ts,id,distance_km,duration_sec,downwind,start_beach,end_beach,course_sec',
  ...SECS.map((s, i) => `${Date.UTC(2026, 10, i + 1, 18) / 1000},c${i},20,${s + 300},true,Maliko,Kahului Harbor,${s}`),
  `${Date.UTC(2026, 10, 20, 18) / 1000},u0,10,1800,true,Maliko,Kanaha,`].join('\n'));
const courseSummary = path.join(tmp, 'course-summary.json');
// The apps' summary.json fixture (dwp #155): the apps' tests read what
// publish makes from Fixtures/rider-runs.csv. UPDATE_FIXTURES=1 rewrites it.
const FIXTURES = path.join(ROOT, 'apps/apple/DwpFeed/Tests/DwpFeedTests/Fixtures');
const fixtureSummary = path.join(tmp, 'rider-summary.json');
const hubOut = path.join(tmp, 'hub.json');
fs.writeFileSync(job, JSON.stringify({
  activities: acts,
  trims: trimsFile,
  riders: [{ rider: 'dustin', max_hr: 180, runs: RUNS, summary,
             tracks: [{ id: ID, track, out }, { id: 'not-a-run', track, out: path.join(tmp, 'no.json') }] },
           { rider: 'walter', runs: courseRuns, summary: courseSummary },
           { rider: 'fixture', runs: path.join(FIXTURES, 'rider-runs.csv'), summary: fixtureSummary }],
  hub: { out: hubOut, riders: [{ rider: 'dustin', name: 'Dustin', runs: RUNS }, { rider: 'walter', name: 'Walter', runs: courseRuns }] },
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
assert.equal(sum.totals.days, 2);
assert.deepEqual(Object.keys(sum.years), ['2024', '2026']);
assert.equal(sum.years['2026'].km, 18.1);
assert.equal(sum.years['2026'].months[11], 18.1);
assert.equal(sum.years['2026'].months.length, 12);
assert.deepEqual(sum.courses, []);
// The foils and boards pages per activity (dwp #107).
assert.equal(sum.gear.length, 1);
const g = sum.gear[0];
assert.equal(g.activity, 'sup_foil');
assert.equal(g.runs, 2);
assert.equal(g.totals.sessions, 2);
assert.equal(g.totals.max_speed.id, ID);
assert.equal(g.totals.max_speed.v, 34.97);
assert.equal(g.foils.reduce((n, f) => n + f.sessions, 0) <= 2, true);
assert(g.foils.every(f => f.name && f.months && f.first <= f.last));
assert(Object.values(g.board_miles).every(pts => pts.every((p, i) => i === 0 || p[1] >= pts[i - 1][1])));
// Every gear kind (dwp #187): foils and boards as above, by kind.
assert.deepEqual(g.kinds.foil, g.foils);
assert.deepEqual(g.kinds.board ?? [], g.boards);

const cs = JSON.parse(fs.readFileSync(courseSummary, 'utf8'));
assert.equal(cs.courses.length, 1);
const c = cs.courses[0];
assert.equal(`${c.start} → ${c.end}`, 'Maliko → Kahului Harbor');
assert.equal(c.best, 2600);
assert.equal(c.median, 2800);
assert.deepEqual(c.axis, { lo: 2400, hi: 3600, step: 600 });
assert.deepEqual(c.runs.slice(0, 3), ['c8', 'c6', 'c3']);
assert.equal(c.runs.length, 11);
// The trend starts at the 8th run: the median of runs 1–8, 1–9, ...
assert.deepEqual(c.trend.map(t => t[0]), ['c7', 'c8', 'c9', 'c10']);
assert.equal(c.trend[0][1], 2850);
assert.deepEqual(cs.course_bests, ['c0', 'c1', 'c3', 'c6', 'c8']);
assert.equal(cs.years['2026'].months[10], 230);
assert.equal(cs.totals.days, 12);

// The hub front page's file (dwp #155): each rider's latest run and years,
// the runs within 91 days of the newest, and every run with wind.
const hub = JSON.parse(fs.readFileSync(hubOut, 'utf8'));
assert.deepEqual(hub.riders.map(r => r.rider), ['dustin', 'walter']);
assert.equal(hub.riders[1].latest.id, 'u0');
assert.equal(hub.riders[1].latest.end_beach, 'Kanaha');
assert.deepEqual(hub.riders[1].years, { 2026: { runs: 12, km: 230 } });
assert.deepEqual(hub.riders[0].years['2026'], { runs: 1, km: 18.1 });
// Dustin's 2026-12-15 run is the newest: Walter's November runs are within
// 91 days of it, Dustin's 2024 one isn't.
assert.equal(hub.recent[0].rider, 'dustin');
assert.equal(hub.recent.length, 13);
assert(hub.recent.every((d, i) => i === 0 || d.ts <= hub.recent[i - 1].ts));
assert(Array.isArray(hub.wind));

// The versus side (dwp #108): all-time numbers and records, which don't
// depend on the day the test runs.
const vs = cs.versus;
assert.equal(vs.total.n, 12);
assert.equal(vs.total.km, 230);
assert.equal(vs.months.length, 12);
const longest = vs.records.find(r => r.key === 'longest_run');
assert.equal(longest.value, 20);
assert.equal(longest.lower, false);
assert(vs.records.some(r => r.key === 'course' && r.lower));

// Achievements and versus are left out: they're tested above, and some of
// them depend on the day the test runs.
const made = { ...JSON.parse(fs.readFileSync(fixtureSummary, 'utf8')), achievements: [], versus: null };
const committed = path.join(FIXTURES, 'rider-summary.json');
if (process.env.UPDATE_FIXTURES) fs.writeFileSync(committed, JSON.stringify(made, null, 1) + '\n');
assert.deepEqual(JSON.parse(fs.readFileSync(committed, 'utf8')), made,
  'Fixtures/rider-summary.json is out of date: UPDATE_FIXTURES=1 node tests/app-json-test.mjs');

fs.rmSync(tmp, { recursive: true });
console.log('app-json: ok');
