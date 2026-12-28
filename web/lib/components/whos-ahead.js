// Who's ahead when runs are on one clock: rode together (the time of day)
// or compared (each from its own start). The web's compare and together
// pages and the apps' Compare (Versus.swift / Versus.kt RunsOnOneClock)
// all follow this one rule, checked by testcases/whos-ahead.json:
//
// - Where a run was at clock c: between its two points around it,
//   linearly; its first point before it starts, its last after it ends.
//   Synthetic points and points without a position don't count.
// - Progress is that position projected onto the first run's
//   start-to-finish line (111320 × cos(start lat) by 110540 m a degree),
//   so devices that measure distance differently (a watch that reads
//   short) don't decide who's ahead.
// - On a loop, where that line is under LOOP_M long, there's no direction
//   to project on, so progress is the distance the run's device covered.
// - The leader has the most progress (the earlier run on a tie).
//
// Tracks are arrays of {t (epoch seconds), lat, lon, distance (m)}.

export const LOOP_M = 1000;
const KY = 110540;

export function onOneClock(tracks, {together}) {
  const ts = tracks.map(tr => tr.filter(p => !p.synthetic && p.lat != null && p.lon != null));
  const offsets = ts.map(tr => (together ? 0 : tr[0]?.t ?? 0));
  const starts = ts.flatMap((tr, i) => (tr.length ? [tr[0].t - offsets[i]] : []));
  const ends = ts.flatMap((tr, i) => (tr.length ? [tr[tr.length - 1].t - offsets[i]] : []));
  const start = starts.length ? Math.min(...starts) : 0;
  const end = Math.max(ends.length ? Math.max(...ends) : 0, start);
  return {tracks: ts, offsets, start, end, line: lineOf(ts[0] ?? [])};
}

function lineOf(pts) {
  if (pts.length < 2) return null;
  const s0 = pts[0], s1 = pts[pts.length - 1];
  const kx = 111320 * Math.cos(s0.lat * Math.PI / 180);
  const ux = (s1.lon - s0.lon) * kx, uy = (s1.lat - s0.lat) * KY;
  const len = Math.hypot(ux, uy);
  return len < LOOP_M ? null : {s0, kx, ux: ux / len, uy: uy / len};
}

/** Where track i was at clock c. */
export function at(clock, i, c) {
  const pts = clock.tracks[i];
  if (!pts?.length) return null;
  const t = c + clock.offsets[i];
  const first = pts[0], last = pts[pts.length - 1];
  if (t <= first.t) return first;
  if (t >= last.t) return last;
  let lo = 0, hi = pts.length - 1;
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    if (pts[mid].t <= t) lo = mid; else hi = mid;
  }
  const a = pts[lo], b = pts[hi];
  const f = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0;
  return {
    t, lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f,
    distance: a.distance + (b.distance - a.distance) * f,
  };
}

/** Meters of progress track i had made at clock c (see the rule above). */
export function progress(clock, i, c) {
  const p = at(clock, i, c);
  if (!p) return null;
  const l = clock.line;
  if (!l) return p.distance;
  return (p.lon - l.s0.lon) * l.kx * l.ux + (p.lat - l.s0.lat) * KY * l.uy;
}

/** Meters track 0 was ahead of track 1 at clock c (negative: behind). */
export function ahead(clock, c) {
  if (clock.tracks.length < 2) return null;
  const a = progress(clock, 0, c), b = progress(clock, 1, c);
  return a == null || b == null ? null : a - b;
}

/** The track leading at clock c and by how many meters over the next; null with fewer than two. */
export function leader(clock, c) {
  const ps = clock.tracks.map((_, i) => [i, progress(clock, i, c)]).filter(([, p]) => p != null);
  if (ps.length < 2) return null;
  ps.sort((x, y) => y[1] - x[1] || x[0] - y[0]);
  return {index: ps[0][0], by: ps[0][1] - ps[1][1]};
}
