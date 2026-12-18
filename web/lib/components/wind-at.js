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

const lerp = (a, b, t) => a + (b - a) * t;

// The shortest way around the circle from a to b, applied partway.
function lerpDir(a, b, t) {
  const delta = ((((b - a) % 360) + 540) % 360) - 180;
  return (a + delta * t + 360) % 360;
}

// The index of the last reading at or before ts, or 0 when ts precedes all
// of them. `wind` must be sorted by ts, which fetchWind's CSV is.
function bisect(wind, ts) {
  let lo = 0;
  let hi = wind.length; // wind[i].ts <= ts for i < lo, > ts for i >= hi
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (+wind[mid].ts <= +ts) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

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
// `approx` is true when the reading was interpolated rather than read, so a
// readout can mark it with a ≈.
export function windAt(wind, ts) {
  if (!wind?.length) return null;
  const t = +ts;
  const i = bisect(wind, ts);

  // Off either end: the nearest reading, or nothing if it's too far away.
  if (i === 0 || i === wind.length) {
    const a = wind[i === 0 ? 0 : wind.length - 1];
    if (Math.abs(+a.ts - t) > MAX_WIND_GAP_MS) return null;
    return {...a, approx: false};
  }

  const a = wind[i - 1];
  const b = wind[i];
  // Two readings further apart than usual mean the station was down;
  // interpolating across the hole would invent a wind that never was.
  if (+b.ts - +a.ts > MAX_WIND_GAP_MS) return null;

  if (t === +a.ts) return {...a, approx: false};
  return {...lerpRow(a, b, (t - +a.ts) / (+b.ts - +a.ts)), approx: true};
}

// windAt with the lookup hoisted out of the call, for a scrub callback that
// runs on every pointermove: const now = windSampler(wind); now(d.ts).
export function windSampler(wind) {
  return ts => windAt(wind, ts);
}