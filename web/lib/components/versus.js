// One rider's side of the versus page (dwp #108): totals all time, this
// year and lately, the average run, standing records and routes. One copy,
// used by web/hub/versus.md and by publish's summary.json for the phone
// apps (db/app-json.mjs), which show it as it is.
//
// Runs as fetchMeta gives them, SUP foil only (dwp #122): records are per
// activity, and versus compares downwinders.
import * as d3 from "npm:d3";
import {spanSpeed} from "./speeds.js";
import * as hst from "./hst.js";
import {categories, computeAchievements} from "./achievements.js";
import {DEFAULT_ACTIVITY} from "./scope.js";
import * as fmt from "./formatters.js";

export const route = d => d.end_beach && d.end_beach !== d.start_beach ? `${d.start_beach} → ${d.end_beach}` : d.start_beach;

export const versusRuns = runs => runs.filter(d => (d.activity ?? DEFAULT_ACTIVITY) === DEFAULT_ACTIVITY);

// The rider's standing best in each achievement category (the same ones the
// rider site's achievements page tracks), as {value, run}. Per-region
// categories collapse to the best anywhere; milestones and events are left
// out since they aren't bests.
export const recordCategories = categories.filter(c => !c.event && !c.allOnly && c.key !== "odometer");

// Whether lower is better in category c (heart rate, pace, course time).
export const lowerIsBetter = c => c.score(1000) < c.score(100);

function bestRecords(runs) {
  const records = computeAchievements(runs).flatMap(a => a.records).filter(r => !r.matched);
  return new Map(recordCategories.map(c => [c.key,
    d3.greatest(records.filter(r => r.category === c), r => c.score(r.value))]));
}

function averages(runs) {
  const hr = runs.filter(d => d.avg_foiling_hr > 0), minHr = runs.filter(d => d.min_foiling_hr > 0);
  const foiled = runs.filter(d => d.duration_on_foil > 0);
  return {
    speed: d3.mean(runs, d => d.avg_speed_kmh),
    foilSpeed: spanSpeed(d3.sum(foiled, d => d.distance_on_foil), d3.sum(foiled, d => d.duration_on_foil)),
    topSpeed: d3.mean(runs, d => d.max_speed_kmh),
    km: d3.mean(runs, d => d.distance_km),
    onFoil: d3.sum(runs, d => d.distance_on_foil) / 1000 / d3.sum(runs, d => d.distance_km),
    segment: d3.mean(runs, d => d.longest_segment_distance),
    paddleUps: d3.mean(runs, d => d.paddle_up_count),
    hr: d3.mean(hr, d => d.avg_foiling_hr), minHr: d3.mean(minHr, d => d.min_foiling_hr),
    wind: d3.mean(runs.filter(d => d.avg_wavg != null), d => d.avg_wavg)
  };
}

// runs: versusRuns of one rider's.
export function versusSummary(runs, now = new Date()) {
  const thisYear = hst.year(now);
  const since90 = hst.timeDay.offset(hst.timeDay(now), -90);
  const year = runs.filter(d => hst.year(d.ts) === thisYear);
  const recent = runs.filter(d => d.ts >= since90);
  const best = f => d3.greatest(runs.filter(d => d[f] != null && !isNaN(d[f])), d => d[f]);
  const spots = d3.rollups(runs, v => v.length, route).sort((a, b) => d3.descending(a[1], b[1]));
  return {
    runs, thisYear,
    first: d3.least(runs, d => d.ts), latest: d3.greatest(runs, d => d.ts),
    total: {n: runs.length, km: d3.sum(runs, d => d.distance_km), h: d3.sum(runs, d => d.duration_sec) / 3600,
      foilKm: d3.sum(runs, d => d.distance_on_foil) / 1000, foilH: d3.sum(runs, d => d.duration_on_foil) / 3600,
      paddleUps: d3.sum(runs, d => d.paddle_up_count), avgKm: d3.mean(runs, d => d.distance_km),
      onFoil: d3.sum(runs, d => d.distance_on_foil) / 1000 / d3.sum(runs, d => d.distance_km)},
    year: {n: year.length, km: d3.sum(year, d => d.distance_km), h: d3.sum(year, d => d.duration_sec) / 3600,
      foilKm: d3.sum(year, d => d.distance_on_foil) / 1000, foilH: d3.sum(year, d => d.duration_on_foil) / 3600},
    recent: {n: recent.length, km: d3.sum(recent, d => d.distance_km),
      foilKm: d3.sum(recent, d => d.distance_on_foil) / 1000, foilH: d3.sum(recent, d => d.duration_on_foil) / 3600,
      days: new Set(recent.map(d => +hst.timeDay(d.ts))).size},
    longestRun: best("distance_km"),
    records: bestRecords(runs),
    avg: averages(runs),
    spots: spots.slice(0, 5), spotCount: spots.length
  };
}

// For summary.json: plain numbers (null for none), records with the run
// that set them; months are the last 12 Hawaii months' km, oldest first.
export function versusJson(s, now = new Date()) {
  const num = v => v == null || Number.isNaN(v) || !Number.isFinite(v) ? null : Math.round(v * 1000) / 1000;
  const nums = o => Object.fromEntries(Object.entries(o).map(([k, v]) => [k, num(v)]));
  const start = hst.timeMonth.offset(hst.timeMonth(now), -11);
  const months = hst.timeMonths(start, hst.timeMonth.offset(start, 12)).map(m => {
    const next = hst.timeMonth.offset(m, 1);
    return num(d3.sum(s.runs.filter(d => d.ts >= m && d.ts < next), d => d.distance_km));
  });
  const ref = (d, value, display) => d && {id: String(d.id), ts: Math.round(+d.ts / 1000), route: route(d), value: num(value), display};
  return {
    year: s.thisYear,
    first: s.first ? Math.round(+s.first.ts / 1000) : null,
    latest: s.latest ? Math.round(+s.latest.ts / 1000) : null,
    total: nums(s.total), this_year: nums(s.year), recent: nums(s.recent), avg: nums(s.avg),
    spot_count: s.spotCount,
    months,
    records: [
      ...recordCategories.map(c => {
        const r = s.records.get(c.key);
        return {key: c.key, label: c.label, lower: lowerIsBetter(c), ...(r ? ref(r.run, r.value, c.fmt(r.value)) : {value: null})};
      }),
      {key: "longest_run", label: "Longest run", lower: false,
       ...(s.longestRun ? ref(s.longestRun, s.longestRun.distance_km, fmt.distanceKm(s.longestRun.distance_km)) : {value: null})}
    ]
  };
}
