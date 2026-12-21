// The fastest kilometer in a stretch of track (dwp #133): the readings
// bracketing the shortest span of it that covers at least 1000 m, and how
// long that span took, or null when the stretch never covers a kilometer.
//
// A best km is a real kilometer effort, not 60 over the fastest speed in the
// stretch: one GPS sample says nothing about a kilometer, and a 67 m paddle
// has no pace at all. The map draws the span, and the segment table reports
// the time — one definition rather than two that drift.
//
// The points arrive in track order, so distance and time both rise with the
// index and one forward scan is enough: walk j up to the first point a
// kilometer past i, and keep the quickest of those spans. j never falls back
// behind i, in case a GPS jitter makes distance dip.
export function fastestKm(data) {
  // An approximate route's even spacing would make up a "fastest" km, and so
  // would a synthesized stretch (synth_points in db/schema.sql).
  const points = data.filter(d => !d.synthetic);
  if (points.length < 2 || points[0].approximate) return null;

  let best = null;
  for (let i = 0, j = 0; i < points.length; i++) {
    if (j < i) j = i;
    while (j < points.length && points[j].distance - points[i].distance < 1000) j++;
    // Past the last point no span starting anywhere from here covers a
    // kilometer, and none later can do better.
    if (j >= points.length) break;
    const duration = points[j].tsi - points[i].tsi;
    if (best == null || duration < best.duration) {
      best = {
        start: i,
        end: j,
        duration,
        distance: points[j].distance - points[i].distance,
        startTime: points[i].ts,
        endTime: points[j].ts,
        startReading: points[i],
        endReading: points[j],
      };
    }
  }
  return best;
}