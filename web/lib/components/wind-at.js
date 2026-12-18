// The wind at an arbitrary moment, interpolated between the station readings
// that bracket it (dwp #115).
//
// The station reports every few minutes, so a run point almost never lands
// on a reading. Speeds interpolate linearly; direction goes the short way
// around the circle, so 350° -> 010° passes through 000° rather than 180°.
//
// Deliberately free of npm:d3 so it can be unit-tested under plain node
// (tests/wind-at-test.mjs), and so map.js and the track viewers can all
// share one copy of the arithmetic.

// A reading further than this from the moment we're asked about is a hole in
// the data, not a reading. Kīhei reports every ~5 minutes and has never gap
// more than 18 minutes in 30 days of readings, so this never trips there;
// Hoʻokipa drops out for real stretches (7.9% of its intervals are over 15
// minutes, its worst 5 hours), and 30 minutes is where interpolating across
// the hole stops being a fair guess. Interpolated wind is marked ≈ anyway.
export const MAX_WIND_GAP_MS = 30 * 60 * 1000;

// Holding the nearest reading past either end of the record is only "read",
// not ≈, while it's about as fresh as one reporting interval.
export const HELD_EXACT_MS = 5 * 60 * 1000;

const lerp = (a, b, t) => a + (b - a) * t;

// The shortest way around the circle from a to b, applied partway.
function lerpDir(a, b, t) {
  const delta = ((((b - a) % 360) + 540) % 360) - 180;
  return (a + delta * t + 360) % 360;
}

// When a row was really read. fetchWind pins its first row to the run start
// (data.js inRange) and keeps the real time in `at`: the reading before a run
// can be hours old after an outage, and pinned it would look fresh.
const readAt = r => +(r.at ?? r.ts);

// The number of readings at or before t: the index of the first one after
// it. `wind` must be sorted, which fetchWind's CSV is, and stays so by
// readAt, since the pinned first row is still read no later than the next.
function bisect(wind, t) {
  let lo = 0;
  let hi = wind.length; // readAt(wind[i]) <= t for i < lo, > t for i >= hi
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (readAt(wind[mid]) <= t) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

// A row as windAt returns it: the readings, without fetchWind's pinned ts.
const reading = (r, approx) => ({wavg: r.wavg, wgust: r.wgust, wlull: r.wlull, wdir: r.wdir, approx});

// A row, with a missing value left missing rather than turned into NaN.
function lerpRow(a, b, t) {
  const num = (x, y) => (x == null || y == null ? null : lerp(x, y, t));
  return {
    wavg: num(a.wavg, b.wavg),
    wgust: num(a.wgust, b.wgust),
    wlull: num(a.wlull, b.wlull),
    wdir: a.wdir == null || b.wdir == null ? null : lerpDir(a.wdir, b.wdir, t),
  };
}

// The wind at `ts` (a Date or epoch ms) from `wind` -- fetchWind's rows, or
// any {ts, wavg, wgust, wlull, wdir} in the same shape -- as
// {wavg, wgust, wlull, wdir, approx}, or null when there is no reading near
// enough to say anything: no wind for the run's region, no data at all, or
// the moment sitting in a gap in the station's record.
//
// `approx` is true when the reading was interpolated, or held from more than
// HELD_EXACT_MS away, rather than read, so a readout can mark it with a ≈.
export function windAt(wind, ts) {
  const t = +ts;
  if (!wind?.length || !Number.isFinite(t)) return null;
  const i = bisect(wind, t);

  // Off either end: the nearest reading, or nothing if it's too far away.
  if (i === 0 || i === wind.length) {
    const a = wind[i === 0 ? 0 : wind.length - 1];
    const away = Math.abs(readAt(a) - t);
    if (away > MAX_WIND_GAP_MS) return null;
    return reading(a, away > HELD_EXACT_MS);
  }

  const a = wind[i - 1];
  const b = wind[i];
  const ta = readAt(a);
  const tb = readAt(b);
  // Two readings further apart than usual mean the station was down;
  // interpolating across the hole would invent a wind that never was.
  if (tb - ta > MAX_WIND_GAP_MS) return null;

  if (t === ta) return reading(a, false);
  return {...lerpRow(a, b, (t - ta) / (tb - ta)), approx: true};
}

// windAt bound to one series, for a scrub callback that runs on every
// pointermove: const now = windSampler(wind); now(d.ts). Each call is a
// binary search, cheap enough at a day's few hundred readings.
export function windSampler(wind) {
  return ts => windAt(wind, ts);
}
