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
 *  pace (km/h around it), times (top over pace)}. */
export function findWaves(data) {
  const points = data.filter(d => !d.synthetic && Number.isFinite(d.speed) && Number.isFinite(d.tsi));
  if (points.length < 3 || points[0].approximate) return [];
  const pace = paceAround(points);
  const fast = points.map((d, i) => pace[i] >= MIN_PACE && d.speed >= Math.max(pace[i] * FACTOR, pace[i] + LIFT));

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
  }).filter(w => w.sec >= MIN_SEC);
}

/** A run's waves in one line: "7 waves · longest 14 s, 62 m · fastest 19.3 km/h". */
export function wavesSummary(waves) {
  if (!waves.length) return 'No waves';
  const longest = waves.reduce((a, b) => (b.sec > a.sec ? b : a));
  const fastest = waves.reduce((a, b) => (b.top > a.top ? b : a));
  return `${waves.length} wave${waves.length === 1 ? '' : 's'} · longest ${longest.sec} s, ${Math.round(longest.meters)} m · fastest ${fastest.top.toFixed(1)} km/h`;
}
