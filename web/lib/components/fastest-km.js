// The fastest kilometer in a stretch of track (dwp #133): the readings
// bracketing it, its speed, and the time a kilometer took at that speed,
// or null when the stretch never covers a kilometer.
//
// A best km is a real kilometer effort, not 60 over the fastest speed in the
// stretch: one GPS sample says nothing about a kilometer, and a 67 m paddle
// has no pace at all. For each reading, the span back to the latest reading
// at least 1000 m before it, distance over time; the fastest such span wins.
// db/run-stats.sql computes dwlist.max_speed_1k (the Best km cards, records,
// achievements, bot) the same way, so the map's highlight, the segment
// table and the cards all report the same kilometer.
//
// A span with a GPS jump in it doesn't count (dwp #246): a step from one
// reading to the next covering more than JUMP_M + JUMP_MPS of its seconds,
// hundreds of meters in a second or two, which nobody on the water covers.
//
// The points arrive in track order, so distance and time both rise with the
// index and one forward scan is enough: walk i up while the reading after it
// is still a kilometer or more behind j. Of readings at one distance
// (stopped), the start is the last of them.
export const JUMP_M = 50;
export const JUMP_MPS = 30;

export function fastestKm(data) {
  // An approximate route's even spacing would make up a "fastest" km, and so
  // would a synthesized stretch (synth_points in db/schema.sql).
  const points = data.filter(d => !d.synthetic);
  if (points.length < 2 || points[0].approximate) return null;
  // jumps[k]: how many jumps came before reading k.
  const jumps = [0];
  for (let k = 1; k < points.length; k++) {
    const step = points[k].distance - points[k - 1].distance;
    jumps.push(jumps[k - 1] + (step > JUMP_M + JUMP_MPS * (points[k].tsi - points[k - 1].tsi) ? 1 : 0));
  }

  let best = null;
  for (let i = 0, j = 1; j < points.length; j++) {
    const end = points[j].distance;
    if (end - points[0].distance < 1000) continue;
    while (i + 1 < j && end - points[i + 1].distance >= 1000) i++;
    const distance = end - points[i].distance;
    const elapsed = points[j].tsi - points[i].tsi;
    if (!(elapsed > 0) || jumps[j] !== jumps[i]) continue;
    const kmh = 3.6 * distance / elapsed;
    if (best == null || kmh > best.kmh) {
      best = {
        start: i,
        end: j,
        kmh,
        // Seconds a kilometer took at this speed: the span itself runs a
        // little past 1000 m.
        duration: 3600 / kmh,
        distance,
        startTime: points[i].ts,
        endTime: points[j].ts,
        startReading: points[i],
        endReading: points[j],
      };
    }
  }
  return best;
}
