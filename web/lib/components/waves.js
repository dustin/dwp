import {FOIL_THRESHOLD_KPH} from "./color.js";

// Waves ridden on a run that isn't on a foil (dwp #215): a SUP or prone
// rider catching a wave goes much faster than they were paddling for a few
// seconds. Each ride is a stretch where the speed is well over the rider's
// own pace around it, held a few seconds.
//
// The pace around it is the median speed over the WINDOW seconds either
// side: a ride lasts seconds, so a two-minute median stays at the
// paddling pace. Fast means at least FACTOR times that and at least LIFT
// km/h over it; a dip of GAP seconds or less inside a ride doesn't end it.

export const WINDOW = 60;     // s each side for the pace around a point
export const FACTOR = 1.5;    // times that pace
export const LIFT = 3;        // km/h over it, at least
export const MIN_SEC = 3;     // a ride lasts this long at least
export const GAP = 2;         // s below the line inside one ride
export const MIN_PACE = 1;    // km/h: below this the rider is stopped, no wave to catch
// And a ride has to be a ride, not a few strong strokes (Dustin
// 2026-12-26: 7.6 km/h from 2.8 for 5 s isn't a wave): its top speed at
// least TOP_TIMES its pace and at least TOP_KMH.
export const TOP_TIMES = 2;
export const TOP_KMH = 10;

// On a foil (a SUP foil session that isn't a downwind, Dustin 2026-12-27)
// a wave is a ride up on the foil: over FOIL_THRESHOLD_KPH for MIN_SEC.
// Pace doesn't work there: a long ride or a pump back between waves lifts
// the two-minute median to foiling speed, so the best rides went missing.

const median = xs => {
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};

/** The pace around each point (km/h): the median speed within WINDOW s. */
export function paceAround(points) {
  const out = new Array(points.length);
  for (let i = 0, lo = 0, hi = 0; i < points.length; i++) {
    const t = points[i].tsi;
    while (points[lo].tsi < t - WINDOW) lo++;
    while (hi < points.length && points[hi].tsi <= t + WINDOW) hi++;
    out[i] = median(points.slice(lo, hi).map(d => d.speed));
  }
  return out;
}

/** The waves on a track (data.csv rows: tsi, speed km/h, distance m), in
 *  time order: {start, end (indices), t, sec, meters, top, avg (km/h),
 *  pace (km/h around it), times (top over pace)}. With {foil: true}, a
 *  wave is a stretch up on the foil instead (see FOIL_THRESHOLD_KPH). */
export function findWaves(data, {foil = false} = {}) {
  const points = data.filter(d => !d.synthetic && Number.isFinite(d.speed) && Number.isFinite(d.tsi));
  if (points.length < 3 || points[0].approximate) return [];
  const pace = paceAround(points);
  const fast = points.map((d, i) => foil ? d.speed > FOIL_THRESHOLD_KPH
    : pace[i] >= MIN_PACE && d.speed >= Math.max(pace[i] * FACTOR, pace[i] + LIFT));

  // Runs of fast points, joined across short dips.
  const spans = [];
  for (let i = 0; i < points.length; i++) {
    if (!fast[i]) continue;
    let j = i;
    while (j + 1 < points.length && fast[j + 1]) j++;
    const last = spans.at(-1);
    if (last && points[i].tsi - points[last.end].tsi <= GAP + 1) last.end = j;
    else spans.push({start: i, end: j});
    i = j;
  }

  return spans.map(({start, end}) => {
    const s = points.slice(start, end + 1);
    const sec = points[end].tsi - points[start].tsi;
    const meters = points[end].distance - points[start].distance;
    const top = Math.max(...s.map(d => d.speed));
    const around = median(pace.slice(start, end + 1));
    return {
      start: data.indexOf(points[start]), end: data.indexOf(points[end]),
      t: points[start].tsi, sec, meters, top,
      avg: sec > 0 && Number.isFinite(meters) ? 3.6 * meters / sec : top,
      pace: around, times: top / around,
    };
  }).filter(w => w.sec >= MIN_SEC && (foil || w.top >= TOP_KMH && w.top >= TOP_TIMES * w.pace));
}
