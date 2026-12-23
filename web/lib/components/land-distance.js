// Distance to land for the live map (#66) and testcases/land-distance.json
// (#119; the apps' Land does the same, plus the bearing). On its own, with
// no map imports, so tests can load it.

const rad = d => (d * Math.PI) / 180;

// Meters from p to the nearest coastline in rings ([[lon, lat], ...]), 0 on
// land, null with no outlines. Planar around p, fine at island scale.
export function landDistance(p, rings) {
  if (!rings?.length) return null;
  const kx = 111320 * Math.cos(rad(p.lat)), ky = 110540;
  let best = Infinity;
  for (const ring of rings) {
    let inside = false;
    for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      const ax = (ring[j][0] - p.lon) * kx, ay = (ring[j][1] - p.lat) * ky;
      const bx = (ring[i][0] - p.lon) * kx, by = (ring[i][1] - p.lat) * ky;
      if (ay > 0 !== by > 0 && 0 < ((ax - bx) * (0 - by)) / (ay - by) + bx) inside = !inside;
      const dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy;
      const t = l2 ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / l2)) : 0;
      best = Math.min(best, Math.hypot(ax + t * dx, ay + t * dy));
    }
    if (inside) return 0;
  }
  return best;
}
