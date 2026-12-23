// What the foils and boards pages say about each piece of gear (dwp #107):
// the sixteen cards' numbers for all the runs in scope and for each foil
// or board. One copy, used by foils.md and boards.md and by publish's
// summary.json for the phone apps (db/app-json.mjs gearJson).
//
// Runs as fetchMeta gives them. Best-of numbers are the run that set
// them (or null), so a page can link to it.
import * as d3 from 'npm:d3';
import {spanSpeed, foilingSpeed} from './speeds.js';

// Average speed while up on foil, km/h (speeds.js): one run's, or a set of
// runs' together, all their distance on foil over all their time on it.
export const foilSpeed = d => foilingSpeed(d) ?? undefined;
export const foilSpeedOf = rows => spanSpeed(d3.sum(rows, d => d.distance_on_foil), d3.sum(rows, d => d.duration_on_foil));

// Foiling heart rate per run (db run_foiling_hr: over 15 km/h, stale
// readings left out). Runs without heart rate have none.
export const avgHr = d => d.avg_foiling_hr > 0 ? d.avg_foiling_hr : undefined;
export const minHr = d => d.min_foiling_hr > 0 ? d.min_foiling_hr : undefined;

/** The run with the highest field (null with none). */
export function bestOf(rows, field) {
  // A run without the number isn't the best at it (null > -Infinity is true).
  return rows.reduce((best, d) => (d[field] != null && d[field] > (best?.[field] ?? -Infinity) ? d : best), null);
}

/** Share of a run's distance on foil, 0..1; none for a run without on-foil numbers (data.js makes those 0). */
export const onFoilShare = d => d.distance_on_foil == null ? undefined : d.pct_dist_on_foil;

/** The run with the highest f (null with none). */
export function bestBy(rows, f) {
  return rows.reduce((best, d) => (f(d) > (best ? f(best) : -Infinity) ? d : best), null);
}

/** The run with the lowest f that has one (null with none). */
export function lowestBy(rows, f) {
  return rows.reduce((low, d) => (f(d) != null && f(d) < (low ? f(low) : Infinity) ? d : low), null);
}

/** The numbers for a set of runs: the pages' totals and each foil's or board's. */
export function statsOf(rows) {
  return {
    sessions: rows.length,
    time: d3.sum(rows, d => d.duration_sec),
    dist: d3.sum(rows, d => d.distance_km),
    paddle_ups: d3.sum(rows, d => d.paddle_up_count),
    avg_speed: d3.mean(rows, d => d.avg_speed_kmh),
    pct_dist_on_foil: d3.mean(rows, onFoilShare),
    foil_time: d3.sum(rows, d => d.duration_on_foil),
    foil_dist: d3.sum(rows, d => d.distance_on_foil) / 1000,
    foil_speed: foilSpeedOf(rows),
    best_foil_speed: bestBy(rows, foilSpeed),
    avg_hr: d3.mean(rows, avgHr),
    min_hr: lowestBy(rows, minHr),
    min_avg_hr: lowestBy(rows, avgHr),
    max_speed: bestOf(rows, "max_speed_kmh"),
    max_speed_1k: bestOf(rows, "max_speed_1k"),
    longest_seg: bestOf(rows, "longest_segment_distance"),
    longest_run: bestOf(rows, "distance_km"),
    max_dist: bestOf(rows, "max_distance"),
    first: d3.min(rows, d => d.ts),
    last: d3.max(rows, d => d.ts)
  };
}

/** Map name -> statsOf for each name in names, runs matched on key ("foil" or "board"). */
export function gearStats(rows, key, names) {
  return new Map(names.map(n => [n, statsOf(rows.filter(d => d[key] === n))]));
}

/** Each board's km by foil: [{board, foil, km}] ("unknown" for no foil). */
export function boardFoils(rows) {
  return d3.rollups(rows.filter(d => d.board),
    v => d3.sum(v, d => d.distance_km), d => d.board, d => d.foil || "unknown"
  ).flatMap(([board, fs]) => fs.map(([foil, km]) => ({ board, foil, km })));
}

/** Each board's km so far after each of its runs: [{ts, board, km}], oldest first. */
export function boardMiles(rows, boards) {
  return boards.flatMap(b => {
    let km = 0;
    return rows.filter(d => d.board === b).sort((x, y) => d3.ascending(x.ts, y.ts))
      .map(d => ({ ts: d.ts, board: b, km: (km += d.distance_km) }));
  });
}
