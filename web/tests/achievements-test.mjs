#!/usr/bin/env node
// achievements.js per activity (dwp #122): a run is compared only with runs
// of its own activity, categories follow relevance.js's groups, and All
// keeps only the activity-neutral milestones.
//
//   node tests/achievements-test.mjs
//
// The web code runs under Node through lib/node-web.mjs.

import assert from 'node:assert';
import { loadWeb } from '../lib/node-web.mjs';

const { component } = await loadWeb();
const { computeAchievements } = await component('achievements.js');

const activities = [
  { slug: 'sup_foil', kinds: ['board', 'foil'] },
  { slug: 'sup', kinds: ['board'] },
  { slug: 'wing', kinds: ['board', 'foil', 'wing'] },
];
let day = 0;
const run = (id, activity, downwind, extra = {}) => ({
  id, activity, downwind, has_track: true, ts: new Date(Date.UTC(2026, 0, 1 + day++, 20)),
  distance_km: 10, duration_sec: 3600, max_speed_kmh: 20, max_speed_1k: 15,
  distance_on_foil: 5000, longest_segment_distance: 1000, paddle_up_count: 2,
  start_beach: 'A', end_beach: 'B', region: 'Kihei', beaches_known: true, ...extra,
});
const runs = [
  run('f1', 'sup_foil', true),
  run('w1', 'wing', false, { max_speed_kmh: 40 }),
  run('f2', 'sup_foil', true, { max_speed_kmh: 25 }),
  run('s1', 'sup', false, { max_speed_kmh: 12, distance_on_foil: 3000 }),
];
const keys = (out, id) => out.find(a => a.run.id === id)?.records.map(r => r.category.key) ?? [];

const per = computeAchievements(runs, { activities });
// The wing's 40 km/h doesn't stop the SUP foil's 25 being a record.
assert(keys(per, 'f2').includes('max_speed'), 'SUP foil top speed is its own');
// Every activity's first run sets its own records.
assert(keys(per, 'w1').includes('max_speed'));
assert(keys(per, 's1').includes('max_speed'));
assert(keys(per, 's1').includes('run_dist'), 'longest run is for every activity');
// A SUP rides no foil: no foil records, whatever distance_on_foil says.
assert(!keys(per, 's1').includes('seg_dist'));
assert(!keys(per, 's1').includes('foil_dist'));
// A wing rides one, but wasn't a downwind: foil records, no downwind ones.
assert(keys(per, 'w1').includes('seg_dist'));
assert(!keys(per, 'w1').includes('streak'));
assert(keys(per, 'w1').includes('route'), 'new routes are for every activity');
// Downwinds get the downwind streak.
assert(keys(per, 'f1').includes('streak'));
assert(!keys(per, 'f1').includes('water_streak'));
// Newest first.
assert.deepEqual(per.map(a => a.run.id), ['s1', 'f2', 'w1', 'f1']);

// All: only totals and streaks, compared across everything. Not every
// run is a downwind, so it's days on the water.
const all = computeAchievements(runs, { activities, all: true });
for (const a of all)
  for (const r of a.records)
    assert(['odometer', 'hours', 'water_streak'].includes(r.category.key), r.category.key);
assert(all.some(a => a.records.some(r => r.category.key === 'water_streak' && r.value === 4)));
// Every one a downwind: the downwind streak.
const dws = computeAchievements(runs.filter(r => r.downwind), { activities, all: true });
assert(dws.some(a => a.records.some(r => r.category.key === 'streak')));
assert(!dws.some(a => a.records.some(r => r.category.key === 'water_streak')));

// Milestones per activity: ten 10 km SUP foil runs reach 100 km, the
// wing's km don't count toward it.
day = 0;
const many = [...Array(10)].map((_, i) => run(`m${i}`, 'sup_foil', true))
  .concat([run('wx', 'wing', true, { distance_km: 95 })]);
const odo = computeAchievements(many, { activities }).filter(a => a.records.some(r => r.category.key === 'odometer'));
assert.deepEqual(odo.map(a => a.run.id), ['m9'], 'only the tenth SUP foil run passes 100 km');

console.log('achievements-test: ok');
