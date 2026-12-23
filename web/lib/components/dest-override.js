// Private destination overrides (#136): someone watching a live run can say
// where they think a rider is going, on their own device. It changes only
// what that person sees (the destination, distance to go and ETA); the rider
// and everyone else keep the rider's own destination. An override belongs to
// one session, so the rider's next run starts without it, and it's dropped
// after KEEP_S either way.
//
// The ETA is worked out here from the trail the same way dwp-api's etaOver
// does for the feed (api/src/Live/Feed.hs), rounded the same. Mirrors
// apps/apple/DwpFeed/Sources/DwpFeed/DestinationOverride.swift and
// apps/android/shared/.../feed/DestinationOverride.kt; the cases all three
// run are testcases/destination-override.json.

/** Seconds of track the closing speed comes from. */
export const WINDOW_S = 30;
/** Less track than this: distance only. */
export const MIN_SPAN_S = 15;
/** m/s: closing slower than this gets no minutes. */
export const CLOSING_MS = 0.3;
/** An override older than this is gone. */
export const KEEP_S = 24 * 3600;

const STORE = 'dest-overrides';

function haversine(aLat, aLon, bLat, bLon) {
  const r = Math.PI / 180;
  const h = Math.sin((bLat - aLat) * r / 2) ** 2
    + Math.cos(aLat * r) * Math.cos(bLat * r) * Math.sin((bLon - aLon) * r / 2) ** 2;
  return 2 * 6371e3 * Math.asin(Math.min(1, Math.sqrt(h)));
}

const round = (x, places) => Math.round(x * 10 ** places) / 10 ** places;

/** The feed's eta ({km, kmh, minutes}) for points [{t, lat, lon}] oldest
 * first, or null with no points. */
export function etaFor(points, dest) {
  const last = points.at(-1);
  if (!dest || !last) return null;
  let i = points.length - 1;
  while (i > 0 && points[i - 1].t >= last.t - WINDOW_S) i--;
  const first = points[i];
  const toGo = haversine(last.lat, last.lon, dest.lat, dest.lon);
  const span = last.t - first.t;
  const closing = (haversine(first.lat, first.lon, dest.lat, dest.lon) - toGo) / span;
  return {
    km: round(toGo / 1000, 2),
    kmh: span >= MIN_SPAN_S ? round(closing * 3.6, 1) : null,
    minutes: span >= MIN_SPAN_S && closing > CLOSING_MS ? Math.round(toGo / closing / 60) : null,
  };
}

function bearing(aLat, aLon, bLat, bLon) {
  const r = Math.PI / 180;
  const y = Math.sin((bLon - aLon) * r) * Math.cos(bLat * r);
  const x = Math.cos(aLat * r) * Math.sin(bLat * r) - Math.sin(aLat * r) * Math.cos(bLat * r) * Math.cos((bLon - aLon) * r);
  return (Math.atan2(y, x) / r + 360) % 360;
}

/** What the picker lists: beaches ({name, lat, lon}) within `within` m of
 * the rider's last point, those ahead (within 90° of their course over the
 * last half minute) first, each part nearest first: [{beach, meters, ahead}]. */
export function choices(points, beaches, within = 30e3) {
  const b = points.at(-1);
  if (!b) return [];
  const a = points.findLast(p => b.t - p.t >= 30) ?? points[0];
  const course = haversine(a.lat, a.lon, b.lat, b.lon) > 30 ? bearing(a.lat, a.lon, b.lat, b.lon) : null;
  return beaches.map(beach => {
    const meters = haversine(b.lat, b.lon, beach.lat, beach.lon);
    const ahead = course == null
      || Math.abs(((bearing(b.lat, b.lon, beach.lat, beach.lon) - course + 540) % 360) - 180) <= 90;
    return { beach, meters, ahead };
  }).filter(c => c.meters <= within).sort((x, y) => (x.ahead === y.ahead ? x.meters - y.meters : x.ahead ? -1 : 1));
}

/** The override that applies to this session now, if any. */
export function overrideFor(overrides, rider, session, now) {
  const o = overrides?.[rider];
  return o && o.session === session && now - o.t < KEEP_S ? o : null;
}

/** What this viewer sees for a session: {destination, eta, overridden}.
 * s: {rider, session, state, destination, eta}; points oldest first. */
export function seen(s, points, overrides, now) {
  const o = overrideFor(overrides, s.rider, s.session, now);
  if (!o) return { destination: s.destination ?? null, eta: s.eta ?? null, overridden: false };
  return { destination: o.to, eta: s.state === 'live' ? etaFor(points, o.to) : null, overridden: true };
}

/** This browser's overrides, old ones dropped. */
export function loadOverrides(now = Date.now() / 1000) {
  let all = {};
  try { all = JSON.parse(localStorage.getItem(STORE) ?? '{}') ?? {}; } catch {}
  return Object.fromEntries(Object.entries(all).filter(([, o]) => now - o.t < KEEP_S));
}

/** Set (to: {name, lat, lon}) or clear (to: null) this browser's pick for a
 * rider's session; returns the new overrides. */
export function setOverride(rider, session, to, now = Date.now() / 1000) {
  const all = loadOverrides(now);
  if (to) all[rider] = { session, to: { name: to.name, lat: to.lat, lon: to.lon }, t: now };
  else delete all[rider];
  try { localStorage.setItem(STORE, JSON.stringify(all)); } catch {}
  return all;
}
