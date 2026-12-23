#!/usr/bin/env node
// The phone apps' precomputed JSON (dwp #103), worked out by the web's own
// code (web/lib/components, through web/lib/node-web.mjs) so the apps
// show the site's numbers without a Swift and a Kotlin copy of its math.
//
//   node app-json.mjs JOB.json
//
// JOB.json, written by publish (dwp_publish.py app_json):
//   {"activities": "activities.csv or null",
//    "trims": "trims.json or null": {id: {start_tsi, end_tsi, auto, head, tail}},
//      head and tail [[tsi, lat, lon]] (dwp_publish.py app_json),
//    "dropped": "dropped.json or null": {id: [[tsi, speed]]},
//    "riders": [{"rider": "dustin", "max_hr": 180, "runs": "runs.csv",
//                "summary": "summary.json out, or null",
//                "tracks": [{"id": "...", "track": "data.csv", "out": "run.json"}]}],
//    "hub": null or {"out": "hub.json", "riders": [{"rider", "name", "runs": "runs.csv"}]}}
//
// hub.json, runs/hub.json on the CDN: the hub front page's riders and
// recent runs (hubSummary in web/lib/components/hub-summary.js, dwp #155).
//
// run.json, beside each run's data.csv on the CDN (APP_JSON_VERSION):
//   {v, id, show: {foil, downwind, foilDownwind},
//    zones: {bounds, from: "workout" | "max_hr", seconds} | null,
//    splits: [{split, from_tsi, to_tsi, min_speed, avg_speed, max_speed,
//              avg_pace, min_hr, avg_hr, max_hr}],
//    segments: [{label, up, paddle, from_tsi, to_tsi, duration, distance,
//                speed_avg, speed_max, pace_avg, best_km, hr_min, hr_avg,
//                hr_max, land_min, land_avg, land_max}],
//    fastest_km: {from_tsi, to_tsi, kmh, duration, distance} | null,
//    callouts: [{tsi, lat, lon, icon, text}],
//    trim: {auto, start_tsi, end_tsi,
//           head: {seconds, distance, points: [[tsi, lat, lon]]},
//           tail: {...}} | null,
//    dropped: [[tsi, speed]]}
// trim (dwp #142) is null for a run never trimmed. Its head and tail are
// the recorded points it leaves off each end (not in data.csv), and how
// long and far they go; an undone trim has neither end and nothing cut.
// auto: trimmed on import (where it starts or ends on land), not by hand.
// dropped (dwp #112): the readings left out of the top speed (!glitch),
// in time order; [] when none.
// Speeds are km/h, paces minutes per km, distances m, durations s, tsi
// epoch seconds (data.csv's), HR bpm.
//
// summary.json, beside the rider's runs.csv:
//   {v, rider, totals: {runs, km, hours, foil_km, foil_hours, days},
//    years: {"YYYY": {runs, km, hours, foil_km, foil_hours, days,
//                     months: [12 km, January first]}},
//    days: {"YYYY-MM-DD": {runs, km}} (Hawaii days),
//    achievements: [...], (achievementsJson in achievements.js)
//    courses: [{start, end, best, median, axis: {lo, hi, step},
//               runs: [id, fastest first], trend: [[id, sec]]}],
//    course_bests: [id]}
// Totals, years, days and achievements are downwinds only, as everywhere
// on the site (dwp #98); totals.days and a year's days count Hawaii days
// with a downwind. Courses (courses.js) are every timed run, most ridden
// first: axis is the graph's (courseAxis), trend its rolling median
// (rollingMedian), course_bests the runs that were their course's best
// when ridden. The apps show these as they are (dwp #155), so the sums
// and course rules live only in the web's code.

import fs from 'node:fs';
import { loadWeb } from '../web/lib/node-web.mjs';

export const APP_JSON_VERSION = 1;

const job = JSON.parse(fs.readFileSync(process.argv[2] ?? usage(), 'utf8'));

function usage() {
  console.error('usage: app-json.mjs JOB.json');
  process.exit(2);
}

const { d3, component } = await loadWeb();
const { fetchMeta, trackPoints } = await component('data.js');
const { computeSplits, computeSegments, segmentStats } = await component('timeline.js');
const { fastestKm } = await component('fastest-km.js');
const { findCallouts } = await component('callouts.js');
const { workoutBounds, zoneBounds, timeInZones } = await component('hr-zones.js');
const { runRelevance } = await component('relevance.js');
const { computeAchievements, achievementsJson } = await component('achievements.js');
const { courses, courseAxis, rollingMedian, bestsWhenRidden } = await component('courses.js');
const { hubSummary } = await component('hub-summary.js');

const trims = job.trims ? JSON.parse(fs.readFileSync(job.trims, 'utf8')) : {};
const dropped = job.dropped ? JSON.parse(fs.readFileSync(job.dropped, 'utf8')) : {};
const csv = file => d3.csvParse(fs.readFileSync(file, 'utf8'), d3.autoType);
const activities = job.activities
  ? csv(job.activities).map(r => ({ slug: r.slug, kinds: String(r.kinds ?? '').split(',').filter(Boolean) }))
  : [];
// Keep numbers short: the files are for display.
const round = (v, n = 2) => (v == null || Number.isNaN(v) ? null : +(+v).toFixed(n));
const tsi = ts => ts.getTime() / 1000;
const hstDay = d3.timeFormat('%Y-%m-%d'); // TZ is Pacific/Honolulu (node-web.mjs)

const EARTH_M = 6371008.8;
const metres = (a, b) => d3.geoDistance([a[2], a[1]], [b[2], b[1]]) * EARTH_M;

// What a trim cut off one end, and the time and distance from its far end
// to the kept track's edge point.
function cut(points, edge, head) {
  if (!points?.length || !edge) return { seconds: 0, distance: 0, points: [] };
  const path = head ? [...points, edge] : [edge, ...points];
  let distance = 0;
  for (let i = 1; i < path.length; i++) distance += metres(path[i - 1], path[i]);
  return { seconds: round(path.at(-1)[0] - path[0][0], 0), distance: round(distance, 0), points };
}

function trimJson(id, recorded) {
  const t = trims[id];
  if (!t) return null;
  const at = d => d && [d.tsi, d.lat, d.lon];
  const kept = recorded.filter(d => d.lat != null && d.lon != null);
  return {
    auto: !!t.auto,
    start_tsi: t.start_tsi ?? null,
    end_tsi: t.end_tsi ?? null,
    head: cut(t.head, at(kept[0]), true),
    tail: cut(t.tail, at(kept.at(-1)), false),
  };
}

function runJson(meta, rows, maxHr) {
  const points = trackPoints(meta, rows);
  // As on the run page (run.md): a synthesized stretch has no speed or HR.
  const recorded = points.filter(d => !d.synthetic);
  const show = runRelevance(meta, activities);
  const fastest = fastestKm(recorded);
  const workout = workoutBounds(meta.hr_zones);
  const bounds = workout ?? (maxHr ? zoneBounds(maxHr) : null);
  const hasHr = recorded.some(d => d.hr != null);
  return {
    v: APP_JSON_VERSION,
    id: String(meta.id),
    show,
    zones: bounds && hasHr
      ? { bounds, from: workout ? 'workout' : 'max_hr', seconds: timeInZones(recorded, bounds).map(s => round(s, 0)) }
      : null,
    splits: computeSplits(recorded).map(s => ({
      split: s.split,
      from_tsi: s.data[0].tsi,
      to_tsi: s.data.at(-1).tsi,
      min_speed: round(s.min_speed),
      avg_speed: round(s.avg_speed),
      max_speed: round(s.max_speed),
      avg_pace: round(s.avg_pace, 3),
      min_hr: s.min_hr ?? null,
      avg_hr: round(s.avg_hr, 0),
      max_hr: s.max_hr ?? null,
    })),
    segments: segmentStats(computeSegments(recorded)).map(s => ({
      label: s.label,
      up: !!s.up,
      paddle: s.paddle,
      from_tsi: tsi(s.start),
      to_tsi: tsi(s.end),
      duration: round(s.duration / 1000, 0),
      distance: round(s.distance, 0),
      speed_avg: round(s.speed_avg),
      speed_max: round(s.speed_max),
      pace_avg: round(s.pace_avg, 3),
      best_km: round(s.best_km, 3),
      hr_min: s.hr_min ?? null,
      hr_avg: round(s.hr_avg, 0),
      hr_max: s.hr_max ?? null,
      land_min: round(s.land_min, 0),
      land_avg: round(s.land_avg, 0),
      land_max: round(s.land_max, 0),
    })),
    fastest_km: fastest && {
      from_tsi: fastest.startReading.tsi,
      to_tsi: fastest.endReading.tsi,
      kmh: round(fastest.kmh),
      duration: round(fastest.duration, 1),
      distance: round(fastest.distance, 0),
    },
    // The callouts carry a place, not a reading: find each one's reading
    // so the apps can put it on the scrub too.
    callouts: findCallouts(meta, recorded, [fastest], { foiling: show.foilDownwind }).map(c => {
      const at = recorded.find(d => d.lat === c.lat && d.lon === c.lon);
      return { tsi: at?.tsi ?? null, lat: c.lat, lon: c.lon, icon: c.icon, text: c.text };
    }),
    trim: trimJson(String(meta.id), recorded),
    dropped: dropped[String(meta.id)] ?? [],
  };
}

// Runs, km, hours and Hawaii days of some downwinds.
function totalsOf(rows) {
  return {
    runs: rows.length,
    km: round(d3.sum(rows, r => r.distance_km), 1),
    hours: round(d3.sum(rows, r => r.duration_sec) / 3600, 1),
    foil_km: round(d3.sum(rows, r => r.distance_on_foil) / 1000, 1),
    foil_hours: round(d3.sum(rows, r => r.duration_on_foil) / 3600, 1),
    days: new Set(rows.map(r => hstDay(r.ts))).size,
  };
}

const hstYear = d3.timeFormat('%Y');
const hstMonth = d => +d3.timeFormat('%m')(d) - 1;

function summaryJson(rider, runs) {
  const downwinds = runs.filter(r => r.downwind !== false);
  const days = {};
  for (const r of downwinds) {
    const d = (days[hstDay(r.ts)] ??= { runs: 0, km: 0 });
    d.runs++;
    d.km = round(d.km + (r.distance_km || 0));
  }
  const years = {};
  for (const [y, rows] of d3.groups(downwinds, r => hstYear(r.ts)).sort((a, b) => d3.ascending(a[0], b[0]))) {
    const months = Array(12).fill(0);
    for (const r of rows) months[hstMonth(r.ts)] += r.distance_km || 0;
    years[y] = { ...totalsOf(rows), months: months.map(km => round(km, 1)) };
  }
  return {
    v: APP_JSON_VERSION,
    rider,
    totals: totalsOf(downwinds),
    years,
    days,
    // Per activity (dwp #122): each activity's downwinds keep their own records.
    achievements: achievementsJson(computeAchievements(downwinds, { activities })),
    courses: courses(runs).map(c => ({
      start: c.start,
      end: c.end,
      // To the ms, as runs.csv has them: rounded to 0.1 s here, a best of
      // 2683.45 showed as 44:44 on the list but 44:43 on its run.
      best: round(c.best, 3),
      median: round(c.median, 3),
      axis: courseAxis(c.best, c.median),
      runs: c.runs.map(r => String(r.id)),
      trend: rollingMedian(c.byDate).map(t => [String(t.run.id), round(t.sec, 3)]),
    })),
    course_bests: [...bestsWhenRidden(runs)].map(String),
  };
}

let failed = 0;
for (const r of job.riders) {
  const text = fs.readFileSync(r.runs, 'utf8');
  // Every run, as the run page reads them ({all: true}): experience only
  // counts downwinds either way.
  const runs = await fetchMeta(() => ({ csv: () => Promise.resolve(d3.csvParse(text, d3.autoType)) }), { all: true });
  const byId = new Map(runs.map(m => [String(m.id), m]));
  for (const t of r.tracks ?? []) {
    const meta = byId.get(String(t.id));
    try {
      if (!meta) throw new Error('not in runs.csv');
      fs.writeFileSync(t.out, JSON.stringify(runJson(meta, csv(t.track), r.max_hr)));
    } catch (e) {
      // One bad run doesn't stop the rest; publish leaves it unrecorded.
      console.error(`app-json: ${r.rider} ${t.id}: ${e.stack ?? e}`);
      failed++;
    }
  }
  if (r.summary) fs.writeFileSync(r.summary, JSON.stringify(summaryJson(r.rider, runs)));
}
if (job.hub) {
  try {
    // Downwinds only, as the hub has always counted them.
    const riders = await Promise.all(job.hub.riders.map(async r => {
      const text = fs.readFileSync(r.runs, 'utf8');
      return { rider: r.rider, name: r.name,
               runs: await fetchMeta(() => ({ csv: () => Promise.resolve(d3.csvParse(text, d3.autoType)) })) };
    }));
    fs.writeFileSync(job.hub.out, JSON.stringify(hubSummary(riders)));
  } catch (e) {
    console.error(`app-json: hub: ${e.stack ?? e}`);
    failed++;
  }
}
process.exit(failed ? 1 : 0);
