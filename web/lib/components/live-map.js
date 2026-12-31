// Live tracking: everyone recording a run with the Downwind Pro watch app,
// on one map (hub live.html). The watch posts its points to dwp-api every
// 10 s (dwp-api, api/src/API/Live.hs); this follows GET /public/live/stream (Server-Sent
// Events: each batch as it lands), and polls GET /public/live, which is public,
// only while the stream is down or refused.
//
// Many riders at once, each in their own color: by their place in the
// riders list (oldest first, so Dustin blue and Walter orange as on
// versus.html), so a rider keeps their color across reloads. The viewer's own position can be
// shown too, from the browser, with the distance and bearing to each rider;
// it never leaves the browser.
//
// Escorts (dwp #68): someone not riding, on a boat say, sharing their
// position from the phone app. The feed lists them apart (`escorts`): an
// icon with a short grey tail, no trail color or numbers, and their own
// section under the riders.
//
// A rider may pick a map emoji in the app (the feed's `emoji`): it shows
// inside their colored dot, which still says who it is and how they are
// (dim when quiet, an orange ring off course). Asking for help, the dot is
// red with a white "!" whatever they picked.

import { html } from 'npm:htl';
import { FileAttachment } from 'observablehq:stdlib';
import * as hst from './hst.js';
import { units } from './units.js';
import { mapboxgl, mapStyle, setAccessToken, whenStyleReady } from './gl-map.js';
import { choices, loadOverrides, seen, setOverride } from './dest-override.js';
import { landDistance } from './land-distance.js';
import { fetchRoutes } from './data.js';
import { fetchJSON } from './net.js';

export const LIVE_API = 'https://api.downwind.pro/public/live';
const POLL_MS = 10e3;
const FULL_EVERY = 12; // every 2 min, reload whole trails to fill in catch-up batches
const STREAM_STALE_MS = 45e3; // no stream message this long (the server sends one every 20 s): poll
const GAP_S = 60; // a longer gap in a trail is left as a gap
const QUIET_S = 60; // no point for this long: "no signal"
const NO_GPS_S = 120; // no point, but the app still speaks: "no GPS" after this
const COLORS = ['#3b82f6', '#e8743b', '#22c55e', '#a855f7', '#eab308', '#ec4899', '#14b8a6', '#f43f5e'];
const ME_COLOR = '#0ea5e9';
const ESCORT_COLOR = '#cbd5e1';
// The icon an escort picked (Dustin 2026-12-06: a name and an icon of their choice), else this.
export const ESCORT_ICON = '🛥️';
const escortIcon = e => e.icon ?? ESCORT_ICON;

// Its name ("Walter's boat"), else who's sharing it: "Escort · swift-honu".
export const escortTitle = (e, names = new Map()) => e.label ?? `Escort · ${names.get(e.name) ?? e.name}`;
// "with Dustin, Walter", or null.
export const escortFor = (e, names = new Map()) =>
  e.for?.length ? `with ${e.for.map(r => names.get(r) ?? r).join(', ')}` : null;

export function riderColor(rider, order = []) {
  const i = order.indexOf(rider);
  if (i >= 0) return COLORS[i % COLORS.length];
  let h = 0;
  for (const c of rider) h = (h * 31 + c.charCodeAt(0)) >>> 0;
  return COLORS[h % COLORS.length];
}

const R = 6371e3;
const rad = d => (d * Math.PI) / 180;

// Meters between two {lat, lon}.
export function distance(a, b) {
  const dφ = rad(b.lat - a.lat), dλ = rad(b.lon - a.lon);
  const h = Math.sin(dφ / 2) ** 2 + Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(dλ / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}

// Degrees from a to b, 0 = north.
export function bearing(a, b) {
  const y = Math.sin(rad(b.lon - a.lon)) * Math.cos(rad(b.lat));
  const x = Math.cos(rad(a.lat)) * Math.sin(rad(b.lat)) - Math.sin(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.cos(rad(b.lon - a.lon));
  return ((Math.atan2(y, x) * 180) / Math.PI + 360) % 360;
}

const COMPASS = ['N', 'NNE', 'NE', 'ENE', 'E', 'ESE', 'SE', 'SSE', 'S', 'SSW', 'SW', 'WSW', 'W', 'WNW', 'NW', 'NNW'];
const compass = deg => COMPASS[Math.round(deg / 22.5) % 16];
const clock = hst.timeFormat(units.clockSpec);
const dayClock = hst.timeFormat(`${units.dateSpec} ${units.clockSpec}`);
// A replay (dwp-live-replay) says so, with when the run it plays was.
const replayNote = r => r ? `Replay of ${r.started ? dayClock(new Date(r.started * 1000)) : 'an earlier run'}` : null;

// The beaches (db/beach-sources.txt via apps/apple/beaches-json): where a rider
// is, as a distance and direction from the nearest one (#61).
let BEACHES = [];
const beachesReady = FileAttachment('../data/beaches.json').json().then(b => { BEACHES = b; }).catch(() => {});

// "640 m", "1.2 km", "12 km", in the viewer's units.
export const meters = m => units.distanceRough(m);

// The nearest beach to p and how far: {beach, d, dir (compass from the beach to p)}.
export function nearest(p, beaches = BEACHES) {
  let best = null;
  for (const b of beaches) {
    const d = distance(p, b);
    if (!best || d < best.d) best = { beach: b, d };
  }
  return best && { ...best, dir: compass(bearing(best.beach, p)) };
}

// Where a rider is (#61) or finished (#59): "passing Ulua", "1.2 km SW of
// Ulua"; "Landed at Kanahā", "Ended 400 m N of Kanahā"; "Last seen 2.3 km
// NE of Ka'a". state: live, ended or quiet (the feed's).
export function place(p, { state = 'live', moving = false, beaches = BEACHES } = {}) {
  const n = nearest(p, beaches);
  if (!n) return null;
  const off = `${meters(n.d)} ${n.dir} of ${n.beach.name}`;
  if (state === 'ended') return n.d < 500 ? `Landed at ${n.beach.name}` : `Ended ${off}`;
  if (state === 'quiet') return n.d < 250 ? `Last seen at ${n.beach.name}` : `Last seen ${off}`;
  return n.d < 250 ? `${moving ? 'passing' : 'at'} ${n.beach.name}` : off;
}

// "→ Kanahā · 3.2 km · 25 min", or "· not getting closer" (#62).
// Off the route they picked, while live (dwp #170): "Off course 230 m left · Pailolo Channel".
export function offCourse(s) {
  const r = s.route;
  if (s.state !== 'live' || r?.state !== 'off') return null;
  const far = meters(r.edge_m);
  return `Off course ${far}${r.side ? ` ${r.side}` : ''} · ${r.name}`;
}

export function heading(dest, eta) {
  if (!dest) return null;
  const bits = [`→ ${dest.name}`];
  if (eta) {
    bits.push(`${units.distanceOf(eta.km * 1000).toFixed(1)} ${units.labels.distance}`);
    bits.push(eta.minutes != null ? `${ago(eta.minutes * 60)} at ${units.speed(eta.kmh)}` : 'not getting closer');
  }
  return bits.join(' · ');
}

// Island outlines (db/islands/islands-geojson.py), loaded the first time a
// rider's hover needs the distance to land.
let islandsP = null;
const islands = () => islandsP ??= FileAttachment('../data/islands.json').json()
  .then(fc => fc.features.map(f => f.geometry.coordinates[0])).catch(() => []);

// A curve from a to b ({lat, lon}) as [lon, lat]s, bowed to the left of the
// way it goes by `bow` (a fraction of its length; negative: to the right).
export function arc(a, b, n = 32, bow = 0.2) {
  const k = Math.cos(rad((a.lat + b.lat) / 2));
  const dx = (b.lon - a.lon) * k, dy = b.lat - a.lat;
  const cx = (a.lon * k + b.lon * k) / 2 - dy * bow, cy = (a.lat + b.lat) / 2 + dx * bow;
  const out = [];
  for (let i = 0; i <= n; i++) {
    const t = i / n, u = 1 - t;
    out.push([(u * u * a.lon * k + 2 * u * t * cx + t * t * b.lon * k) / k, u * u * a.lat + 2 * u * t * cy + t * t * b.lat]);
  }
  return out;
}

// Whether [lon, lat] is inside any of the rings (planar ray casting).
function onLand([lon, lat], rings) {
  return rings.some(ring => {
    let inside = false;
    for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      const [xi, yi] = ring[i], [xj, yj] = ring[j];
      if (yi > lat !== yj > lat && lon < ((xj - xi) * (lat - yi)) / (yj - yi) + xi) inside = !inside;
    }
    return inside;
  });
}

// The destination arc that stays over water: of gentle to deep bows on
// either side, the one with the fewest points on land, and of those the
// one whose middle is farthest out to sea (not hugging the shore). Without
// island outlines, the default bow.
export function seaArc(a, b, rings) {
  if (!rings?.length) return arc(a, b);
  // Only the islands near the arc matter.
  const pad = 0.6 * Math.max(Math.abs(a.lat - b.lat), Math.abs(a.lon - b.lon)) + 0.01;
  const lo = [Math.min(a.lon, b.lon) - pad, Math.min(a.lat, b.lat) - pad];
  const hi = [Math.max(a.lon, b.lon) + pad, Math.max(a.lat, b.lat) + pad];
  const near = rings.filter(r => r.some(([x, y]) => x >= lo[0] && x <= hi[0] && y >= lo[1] && y <= hi[1]));
  let best = null;
  for (const bow of [0.2, -0.2, 0.35, -0.35, 0.5, -0.5]) {
    const line = arc(a, b, 32, bow);
    // The ends are the rider (maybe on the beach) and the beach: not counted.
    const land = line.slice(2, -2).filter(p => onLand(p, near)).length;
    const [lon, lat] = line[16];
    const sea = landDistance({ lat, lon }, near) ?? 0;
    if (!best || land < best.land || (land === best.land && Math.abs(bow) === Math.abs(best.bow) && sea > best.sea)) {
      best = { line, land, sea, bow };
    }
    // Both sides of this depth tried and one stays off land: done.
    if (bow < 0 && !best.land) break;
  }
  return best.line;
}

// A circle of r meters around {lat, lon} as a ring of [lon, lat]s.
export function circle(c, r, n = 48) {
  const k = Math.cos(rad(c.lat));
  const out = [];
  for (let i = 0; i <= n; i++) {
    const a = (2 * Math.PI * i) / n;
    out.push([c.lon + (r * Math.sin(a)) / (111320 * k), c.lat + (r * Math.cos(a)) / 110540]);
  }
  return out;
}

// The routes (runs/routes.json, #160) as map features (#169): the corridor
// between the edges (kind area), each edge (edge), the start and finish
// areas (spot) and labels at them (label).
export function routeFeatures(routes) {
  const ll = pts => pts.map(([lat, lon]) => [lon, lat]);
  const out = [];
  for (const r of routes ?? []) {
    if (!r.left?.length || !r.right?.length) continue;
    const left = ll(r.left), right = ll(r.right);
    const f = (kind, geometry, extra = {}) => out.push({ type: 'Feature', properties: { kind, route: r.route, ...extra }, geometry });
    f('area', { type: 'Polygon', coordinates: [[...left, ...[...right].reverse(), left[0]]] });
    f('edge', { type: 'LineString', coordinates: left });
    f('edge', { type: 'LineString', coordinates: right });
    for (const [end, spot] of [['start', r.start], ['finish', r.finish]]) {
      if (!spot) continue;
      f('spot', { type: 'Polygon', coordinates: [circle(spot, spot.r || 200)] }, { end });
      const name = end === 'start' ? `${r.name} start` : (spot.name ?? r.name);
      f('label', { type: 'Point', coordinates: [spot.lon, spot.lat] }, { end, name });
    }
  }
  return out;
}

// A route's corridor or ends overlap the box s, w, n, e (#231).
export function routeIn(r, s, w, n, e) {
  const pts = [...(r.left ?? []), ...(r.right ?? []),
    ...[r.start, r.finish].filter(Boolean).map(p => [p.lat, p.lon])];
  if (!pts.length) return false;
  const lats = pts.map(p => p[0]), lons = pts.map(p => p[1]);
  return Math.min(...lats) <= n && Math.max(...lats) >= s && Math.min(...lons) <= e && Math.max(...lons) >= w;
}

// A message's colors, as the apps draw them (HintColor), and which want black words.
const MSG_COLORS = {
  blue: '#0a84ff', red: '#ff3b30', orange: '#ff9f0a', yellow: '#ffd60a',
  green: '#34c759', teal: '#30b0c7', purple: '#5e5ce6', gray: '#636369',
};
const DARK_INK = new Set(['yellow']);

// A message's look: its emoji and color, else neutral (💬 gray), or 🆘 red for a call for help.
const look = m => {
  const color = MSG_COLORS[m.color] ? m.color : m.urgent ? 'red' : 'gray';
  return { emoji: m.emoji ?? (m.urgent ? '🆘' : '💬'), bg: MSG_COLORS[color], ink: DARK_INK.has(color) ? '#000' : '#fff' };
};

// A rider's latest quick message from the run, its emoji first, with when they sent it.
const said = m => `${look(m).emoji} ${m.text} · ${clock(new Date(m.t * 1000))}`;

// "12 s", "3 min", "1 h 5 min"
export function ago(s) {
  if (s < 60) return `${Math.max(0, Math.round(s))} s`;
  const m = Math.floor(s / 60);
  return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h${m % 60 ? ` ${m % 60} min` : ''}`;
}

// Points from the API ([t, lat, lon, spd m/s, hr]) as objects.
const asPoint = ([t, lat, lon, spd, hr]) => ({ t, lat, lon, spd, hr });

// What a rider's card shows, from their points (oldest first).
// m/s from positions between the point at i and the last one at least
// `span` s before it, or null. For points the watch sent without a GPS
// speed (the fix had none).
function moved(points, i, span = 3) {
  let j = i;
  while (j > 0 && points[i].t - points[j].t < span) j--;
  const dt = points[i].t - points[j].t;
  if (dt < 2 || dt > 15) return null;
  let d = 0;
  for (let k = j + 1; k <= i; k++) d += distance(points[k - 1], points[k]);
  return d / dt;
}

// A point's speed: the GPS speed it came with, else from positions.
const speedAt = (points, i) => points[i].spd ?? moved(points, i);

export function stats(points, now) {
  const last = points.at(-1);
  let dist = 0;
  for (let i = 1; i < points.length; i++) dist += distance(points[i - 1], points[i]);
  // Latest speed: the newest point within 10 s that has one.
  let kmh = null;
  for (let i = points.length - 1; i >= 0 && points[i].t >= last.t - 10; i--) {
    const v = speedAt(points, i);
    if (v != null) { kmh = v * 3.6; break; }
  }
  let max5 = null;
  for (let i = points.length - 1; i >= 0 && points[i].t >= last.t - 300; i--) {
    const v = speedAt(points, i);
    if (v != null && v <= 60) max5 = Math.max(max5 ?? 0, v * 3.6);
  }
  const hr = [...points].reverse().find(p => p.hr != null && p.t >= last.t - 30)?.hr ?? null;
  return { last, age: now - last.t, kmh, max5, hr, km: dist / 1000, secs: last.t - points[0].t };
}

// The trail as line pieces, broken where the watch had no fix for GAP_S.
export function trailLines(points) {
  const lines = [];
  let cur = [];
  for (const p of points) {
    if (cur.length && p.t - cur.at(-1).t > GAP_S) {
      if (cur.length > 1) lines.push(cur.map(q => [q.lon, q.lat]));
      cur = [];
    }
    cur.push(p);
  }
  if (cur.length > 1) lines.push(cur.map(q => [q.lon, q.lat]));
  return lines;
}

export function liveMap({ riders: only = null, names = new Map(), fetchLive = null } = {}) {
  setAccessToken();
  const order = [...names.keys()];
  const colorOf = rider => riderColor(rider, order);
  const get = fetchLive ?? (async after => {
    const q = new URLSearchParams({ after: String(after) });
    if (only?.length) q.set('riders', only.join(','));
    // Gives up before the next poll is due; the map keeps what it has and
    // says it's retrying.
    return fetchJSON(`${LIVE_API}?${q}`, { cache: 'no-store', timeout: POLL_MS - 2e3 });
  });

  const mapEl = html`<div class="live-map"></div>`;
  const list = html`<div class="live-list"></div>`;
  const status = html`<div class="live-status muted"></div>`;
  const meBtn = html`<button class="live-me">Show where I am</button>`;
  // Destination arcs: from each live rider to where they said they're
  // finishing. Off unless asked for; remembered in this browser.
  let arcsOn = false;
  try { arcsOn = localStorage.getItem('live-arcs') === '1'; } catch {}
  // This browser's own picks of where riders are going (#136,
  // dest-override.js): seen only here, in place of the rider's.
  let picks = loadOverrides();
  const arcsBtn = html`<button class="live-me">${arcsOn ? 'Hide destinations' : 'Show destinations'}</button>`;
  // Routes (#169): the corridors riders are guided along, off unless asked
  // for; remembered in this browser.
  let routesOn = false;
  try { routesOn = localStorage.getItem('live-routes') === '1'; } catch {}
  let routes = [];
  const routesBtn = html`<button class="live-me">${routesOn ? 'Hide routes' : 'Show routes'}</button>`;
  // Pins riders dropped (the watch's Action button) and escort messages
  // their apps pinned (#194): on unless hidden; remembered in this browser.
  let pinsOn = true;
  try { pinsOn = localStorage.getItem('live-pins') !== '0'; } catch {}
  const pinsBtn = html`<button class="live-me">${pinsOn ? 'Hide pins' : 'Show pins'}</button>`;
  const pinMarkers = new Map(); // `${session}|${t}` -> marker
  const root = html`<div class="live-app">${mapEl}<div class="live-panel">
    <div class="live-head"><b>Live</b>${status}${pinsBtn}${routesBtn}${arcsBtn}${meBtn}</div>${list}</div></div>`;

  const map = new mapboxgl.Map({
    container: mapEl,
    style: mapStyle(),
    center: [-156.45, 20.85],
    zoom: 9.5,
    attributionControl: false,
    pitchWithRotate: false,
    // The panel has the bottom of a phone's screen.
    logoPosition: innerWidth >= 720 ? 'bottom-left' : 'top-left',
  });
  map.addControl(new mapboxgl.AttributionControl({ compact: true }), 'top-left');
  map.addControl(new mapboxgl.NavigationControl({ showZoom: true, visualizePitch: false }), 'top-right');
  // The map is made before the page puts it on screen, so it starts at the
  // canvas's default size: follow the container's real size from then on.
  const sizer = new ResizeObserver(() => map.resize());
  sizer.observe(mapEl);

  const state = new Map(); // rider -> {session, spot, started, ended, points: Map(t -> point), marker}
  const escorts = new Map(); // session -> {escort (the feed's), points: Map(t -> point), marker}
  let me = null, meMarker = null, watchId = null;
  let after = 0, polls = 0, fitted = false, failed = false, serverNow = Date.now() / 1000;
  let heard = 0; // when the stream last said anything (ms)
  let styled = false;
  whenStyleReady(map, () => {
    // Routes under everything else: a light corridor, dashed edges, the
    // start and finish areas.
    map.addSource('routes', { type: 'geojson', data: { type: 'FeatureCollection', features: [] } });
    map.addLayer({ id: 'route-area', type: 'fill', source: 'routes', filter: ['==', ['get', 'kind'], 'area'],
      paint: { 'fill-color': '#facc15', 'fill-opacity': 0.08 } });
    map.addLayer({ id: 'route-spots', type: 'fill', source: 'routes', filter: ['==', ['get', 'kind'], 'spot'],
      paint: { 'fill-color': ['match', ['get', 'end'], 'start', '#22c55e', '#f8fafc'], 'fill-opacity': 0.18 } });
    map.addLayer({ id: 'route-spot-rims', type: 'line', source: 'routes', filter: ['==', ['get', 'kind'], 'spot'],
      paint: { 'line-color': ['match', ['get', 'end'], 'start', '#22c55e', '#f8fafc'], 'line-width': 1.5, 'line-opacity': 0.8 } });
    map.addLayer({ id: 'route-edges', type: 'line', source: 'routes', filter: ['==', ['get', 'kind'], 'edge'],
      layout: { 'line-join': 'round' },
      paint: { 'line-color': '#facc15', 'line-width': 2, 'line-dasharray': [3, 2], 'line-opacity': 0.85 } });
    map.addLayer({ id: 'route-labels', type: 'symbol', source: 'routes', filter: ['==', ['get', 'kind'], 'label'],
      layout: { 'text-field': ['get', 'name'], 'text-size': 12, 'text-offset': [0, 1.2], 'text-anchor': 'top' },
      paint: { 'text-color': '#fff', 'text-halo-color': '#000', 'text-halo-width': 1.5 } });
    map.addSource('trails', { type: 'geojson', data: { type: 'FeatureCollection', features: [] } });
    map.addLayer({ id: 'trails-casing', type: 'line', source: 'trails',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#000', 'line-opacity': 0.35, 'line-width': 6 } });
    map.addLayer({ id: 'trails', type: 'line', source: 'trails',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': ['get', 'color'], 'line-width': 3.5 } });
    map.addSource('arcs', { type: 'geojson', data: { type: 'FeatureCollection', features: [] } });
    map.addLayer({ id: 'arcs', type: 'line', source: 'arcs', filter: ['==', '$type', 'LineString'],
      layout: { 'line-cap': 'round' },
      paint: { 'line-color': ['get', 'color'], 'line-width': 2.5, 'line-dasharray': [1.5, 1.5], 'line-opacity': 0.9 } });
    map.addLayer({ id: 'arc-ends', type: 'circle', source: 'arcs', filter: ['==', '$type', 'Point'],
      paint: { 'circle-radius': 5, 'circle-color': ['get', 'color'], 'circle-stroke-color': '#fff', 'circle-stroke-width': 2 } });
    styled = true;
    draw();
  });

  // Hovering on a rider (a tap on a phone): where they're headed and how
  // far from land, like the run maps.
  const info = new mapboxgl.Popup({ closeButton: false, closeOnClick: false, maxWidth: '280px', offset: 12, className: 'track-info' });
  let hovered = null, rings = null;
  // A rider whose popup was opened with a tap stays open off hover; menu:
  // the rider whose Change destination list is showing (#136).
  let pinned = null, menu = null, infoKey = null;
  const arcCache = new Map(); // rider -> {key, line}: worked out again only when they've moved on
  function arcFor(rider, from, dest) {
    if (!rings) islands().then(r => { if (!rings) { rings = r; arcCache.clear(); draw(); } });
    const key = `${dest.name}|${from.lat.toFixed(3)},${from.lon.toFixed(3)}|${!!rings}`;
    const c = arcCache.get(rider);
    if (c?.key === key) return c.line;
    const line = seaArc(from, dest, rings);
    arcCache.set(rider, { key, line });
    return line;
  }
  function showInfo() {
    const s = hovered && state.get(hovered);
    const pts = s && sorted(s);
    if (!pts?.length) { info.remove(); hovered = pinned = menu = null; return; }
    const rider = hovered;
    const last = pts.at(-1);
    const land = landDistance(last, rings);
    const to = s.destination ? (s.state === 'live' ? heading(shownDest(s), s.eta) : `→ ${shownDest(s).name}`) : 'No destination set';
    const name = names.get(rider) ?? rider;
    const lines = [name, to,
      land == null ? 'Nearest land: …' : land === 0 ? 'On land' : `Nearest land: ${units.distance(land)}`];
    const open = menu === rider;
    const key = JSON.stringify([lines, s.emoji, s.picked, open, open && s.points.size]);
    if (key !== infoKey) {
      infoKey = key;
      const pick = to => { picks = setOverride(rider, s.session, to); menu = null; applyPick(rider); draw(); };
      const own = s.own.destination;
      // Their map emoji big here: in the dot it's small (Dustin 2026-12-25).
      const text = html`<div style="white-space:pre-line">${lines.join('\n')}</div>`;
      const body = s.emoji
        ? html`<div><div style="display:flex;gap:8px;align-items:center"><span style="font-size:36px;line-height:1">${s.emoji}</span>${text}</div></div>`
        : html`<div>${text}</div>`;
      if (s.picked) body.append(html`<div class="muted">${name} set ${own?.name ?? 'none'} · <a href="#" onclick=${e => { e.preventDefault(); pick(null); }}>Use ${name}'s</a></div>`);
      if (s.state === 'live' && !open) {
        body.append(html`<div><a href="#" onclick=${e => { e.preventDefault(); e.stopPropagation(); menu = rider; pinned = rider; infoKey = null; showInfo(); }}>${s.destination ? 'Change destination…' : 'Set destination…'}</a></div>`);
      }
      if (open) {
        body.append(html`<div class="muted" style="margin-top:4px">Only you see this. ${name} and everyone else still see ${own?.name ?? 'no destination'}.</div>`);
        const list = html`<div style="max-height:180px;overflow:auto;margin-top:4px"></div>`;
        const row = (label, note, chosen, to) => list.append(html`<div><a href="#" onclick=${e => { e.preventDefault(); pick(to); }}>${chosen ? '✓ ' : ''}${label}</a> <span class="muted">${note}</span></div>`);
        row(own?.name ?? 'None', own ? `${name}'s pick` : `${name} hasn't set one`, !s.picked, null);
        for (const c of choices(pts, BEACHES)) {
          if (c.beach.name === own?.name) continue;
          row(c.beach.name, `${meters(c.meters)}${c.ahead ? '' : ' back'}`, s.picked && s.destination?.name === c.beach.name, c.beach);
        }
        body.append(list);
      }
      body.onclick = e => e.stopPropagation();
      info.setDOMContent(body);
    }
    info.setLngLat([last.lon, last.lat]);
    if (!info.isOpen()) info.addTo(map);
  }
  // A destination as this browser shows it: "Ka'a (your guess)" for its own pick.
  const shownDest = s => s.picked ? { ...s.destination, name: `${s.destination.name} (your guess)` } : s.destination;
  function hover(rider) {
    hovered = rider;
    if (!rings) islands().then(r => { if (!rings) { rings = r; arcCache.clear(); } if (hovered) showInfo(); });
    showInfo();
  }

  function head(rider, replay, test) {
    const el = html`<div class="live-head-dot" style="--c:${colorOf(rider)}"><b></b><span>${names.get(rider) ?? rider}${replay ? ' (replay)' : ''}${test ? ' (test)' : ''}</span></div>`;
    el.onmouseenter = () => hover(rider);
    el.onmouseleave = () => { if (hovered === rider && pinned !== rider) { hovered = null; info.remove(); } };
    el.onclick = e => {
      e.stopPropagation();
      if (pinned === rider && info.isOpen()) { hovered = pinned = menu = null; info.remove(); }
      else { pinned = rider; hover(rider); }
    };
    return new mapboxgl.Marker({ element: el, anchor: 'center' });
  }

  // complete: data lists every rider still shown (a full poll, or any
  // stream message), so a rider missing from it has gone.
  function merge(data, complete = polls % FULL_EVERY === 0) {
    serverNow = data.now;
    const seen = new Set();
    for (const r of data.riders) {
      seen.add(r.rider);
      let s = state.get(r.rider);
      if (!s || s.session !== r.session) {
        s?.marker.remove();
        s = { session: r.session, points: new Map(), marker: head(r.rider, r.replay, r.test) };
        state.set(r.rider, s);
      }
      Object.assign(s, { spot: r.spot, started: r.started, ended: r.ended, replay: r.replay ?? null, test: !!r.test,
        message: r.message ?? null, state: r.state ?? (r.ended != null ? 'ended' : 'live'),
        foil: r.foil ?? null, emoji: r.emoji ?? null, own: { destination: r.destination ?? null, eta: r.eta ?? null }, alive: r.alive ?? null,
        route: r.route ?? null, pins: r.pins ?? [] });
      for (const p of r.points) s.points.set(p[0], asPoint(p));
      for (const p of r.points) after = Math.max(after, p[0]);
      applyPick(r.rider, s);
    }
    const seenE = new Set();
    for (const e of data.escorts ?? []) {
      seenE.add(e.session);
      let s = escorts.get(e.session);
      if (!s) {
        const el = html`<div class="live-escort"><b>${escortIcon(e)}</b><span></span></div>`;
        s = { points: new Map(), marker: new mapboxgl.Marker({ element: el, anchor: 'center' }) };
        escorts.set(e.session, s);
      }
      if (s.escort && s.escort.icon !== e.icon) s.marker.getElement().firstChild.textContent = escortIcon(e);
      s.escort = e;
      for (const p of e.points) s.points.set(p[0], asPoint(p));
      for (const p of e.points) after = Math.max(after, p[0]);
      // Only a short tail.
      for (const t of s.points.keys()) if (t < e.last - 600) s.points.delete(t);
    }
    if (complete) {
      for (const [rider, s] of state) if (!seen.has(rider)) { s.marker.remove(); state.delete(rider); }
    }
    // Escorts come every poll (only live ones): gone from the feed, gone here.
    if (data.escorts) for (const [sid, s] of escorts) if (!seenE.has(sid)) { s.marker.remove(); escorts.delete(sid); }
  }

  // Recording, but no point for a while: the app still speaks (alive), so
  // the GPS is out, not the rider gone.
  function gpsOut(s, st) {
    return s.state === 'live' && !!s.alive && serverNow - s.alive.t <= QUIET_S && st.age > NO_GPS_S;
  }

  function sorted(s) {
    return [...s.points.values()].sort((a, b) => a.t - b.t);
  }

  // destination and eta as this browser sees them: its own pick for the
  // session (picked), else the rider's (s.own).
  function applyPick(rider, s = state.get(rider)) {
    const o = picks[rider]?.session === s.session ? sorted(s) : [];
    const v = seen({ rider, ...s, ...s.own }, o, picks, Date.now() / 1000);
    Object.assign(s, { destination: v.destination, eta: v.eta, picked: v.overridden });
  }

  let routesDrawn = null; // the routes on the map (null: none), so they're set only when they change
  function draw() {
    const features = [];
    const arcs = [];
    const cards = [];
    // Someone asking for help comes first.
    const urgent = s => s.message?.urgent ? 0 : 1;
    for (const [rider, s] of [...state].sort(([a, x], [b, y]) => urgent(x) - urgent(y) || a.localeCompare(b))) {
      const pts = sorted(s);
      if (!pts.length) continue;
      const color = colorOf(rider);
      for (const line of trailLines(pts)) {
        features.push({ type: 'Feature', properties: { color }, geometry: { type: 'LineString', coordinates: line } });
      }
      const st = stats(pts, serverNow);
      s.marker.setLngLat([st.last.lon, st.last.lat]).addTo(map);
      const dot = s.marker.getElement();
      dot.classList.toggle('quiet', (s.state !== 'live' || st.age > QUIET_S) && !s.message?.urgent);
      dot.classList.toggle('help', !!s.message?.urgent);
      dot.classList.toggle('off', !!offCourse(s));
      const mark = s.message?.urgent ? '!' : s.emoji ?? '';
      if (dot.firstChild.textContent !== mark) dot.firstChild.textContent = mark;
      dot.classList.toggle('emoji', mark !== '');
      const label = `${names.get(rider) ?? rider}${s.replay ? ' (replay)' : ''}${s.test ? ' (test)' : ''}${gpsOut(s, st) ? ' (no GPS)' : ''}${s.message ? `: ${said(s.message)}` : ''}`;
      if (dot.lastChild.textContent !== label) dot.lastChild.textContent = label;
      cards.push(card(rider, s, st, color));
      if (arcsOn && s.state === 'live' && s.destination) {
        // This browser's own pick in yellow (#136).
        const c = s.picked ? '#ffd60a' : color;
        arcs.push({ type: 'Feature', properties: { color: c }, geometry: { type: 'LineString', coordinates: arcFor(rider, st.last, s.destination) } });
        arcs.push({ type: 'Feature', properties: { color: c }, geometry: { type: 'Point', coordinates: [s.destination.lon, s.destination.lat] } });
      }
    }
    const escortCards = [];
    for (const s of [...escorts.values()].sort((a, b) => escortTitle(a.escort, names).localeCompare(escortTitle(b.escort, names)))) {
      const pts = sorted(s);
      if (!pts.length) continue;
      for (const line of trailLines(pts)) {
        features.push({ type: 'Feature', properties: { color: ESCORT_COLOR }, geometry: { type: 'LineString', coordinates: line } });
      }
      const last = pts.at(-1);
      s.marker.setLngLat([last.lon, last.lat]).addTo(map);
      const label = [escortTitle(s.escort, names), escortFor(s.escort, names)].filter(Boolean).join(' · ');
      const span = s.marker.getElement().lastChild;
      if (span.textContent !== label) span.textContent = label;
      escortCards.push(escortCard(s, last));
    }
    drawPins();
    if (styled) map.getSource('trails')?.setData({ type: 'FeatureCollection', features });
    if (styled) map.getSource('arcs')?.setData({ type: 'FeatureCollection', features: arcs });
    if (styled && routesDrawn !== (routesOn ? routes : null)) {
      routesDrawn = routesOn ? routes : null;
      map.getSource('routes')?.setData({ type: 'FeatureCollection', features: routesOn ? routeFeatures(routes) : [] });
    }
    if (hovered) showInfo();
    list.replaceChildren(...(cards.length ? cards : [html`<p class="muted">Nobody's live right now. This page fills in
      when someone starts a run with the Downwind Pro watch app.</p>`]),
      ...(escortCards.length ? [html`<div class="live-section muted">Escorts</div>`, ...escortCards] : []));
    const live = [...state.values()].filter(s => s.state === 'live').length;
    status.textContent = failed ? "Can't reach the live feed, retrying" : `${live || 'none'} live · ${clock(new Date())}`;
    // Fit once the page is on screen (the padding depends on the panel).
    if (!fitted && features.length && root.isConnected && root.clientWidth) {
      map.resize();
      const b = new mapboxgl.LngLatBounds();
      for (const f of features) for (const c of f.geometry.coordinates) b.extend(c);
      if (me) b.extend([me.lon, me.lat]);
      // Clear of the panel: on the left on a wide screen, along the bottom on a phone.
      const wide = root.clientWidth >= 720;
      const pad = wide ? { top: 60, bottom: 60, left: 380, right: 60 } : { top: 60, bottom: list.parentElement.offsetHeight + 30, left: 40, right: 50 };
      map.fitBounds(b, { padding: pad, maxZoom: 14, duration: 0 });
      fitted = true;
    }
  }

  // A 📍 where each pin was dropped, titled with who, when and what (an
  // escort's message); kept while its rider is on the page.
  function drawPins() {
    const want = new Set();
    if (pinsOn) for (const [rider, s] of state) for (const p of s.pins ?? []) {
      const key = `${s.session}|${p.t}`;
      want.add(key);
      if (pinMarkers.has(key)) continue;
      const who = names.get(rider) ?? rider;
      const text = `${who} · ${clock(new Date(p.t * 1000))}\n${p.name ?? 'Pin'}`;
      const el = html`<div class="live-pin" style="--c:${colorOf(rider)}">📍</div>`;
      const popup = new mapboxgl.Popup({ closeButton: false, offset: 20, className: 'track-info' }).setText(text);
      const marker = new mapboxgl.Marker({ element: el, anchor: 'bottom' }).setLngLat([p.lon, p.lat]).setPopup(popup).addTo(map);
      // A tap shows it (no hover on a phone). Stopping the click keeps the
      // map's own click off it, but that's also what opens a marker's popup,
      // so open it here.
      el.onclick = e => { e.stopPropagation(); marker.togglePopup(); };
      pinMarkers.set(key, marker);
    }
    for (const [key, m] of pinMarkers) if (!want.has(key)) { m.remove(); pinMarkers.delete(key); }
  }

  function card(rider, s, st, color) {
    const where = me ? `${meters(distance(me, st.last))} ${compass(bearing(me, st.last))} (${Math.round(bearing(me, st.last))}°) of you` : null;
    const when = s.state === 'ended' ? clock(new Date((s.ended ?? st.last.t) * 1000))
      : s.state === 'quiet' ? `${ago(st.age)} ago`
      : gpsOut(s, st) ? `no GPS for ${ago(st.age)}, still recording`
      : st.age > QUIET_S ? `no signal for ${ago(st.age)}` : `${ago(st.age)} ago`;
    // With the GPS out, the heart rate the app last sent.
    const hr = gpsOut(s, st) && s.alive.hr != null ? s.alive.hr : st.hr;
    const at = place(st.last, { state: s.state, moving: (st.kmh ?? 0) >= 3.6 })
      ?? (s.spot ? ({ kihei: 'Kīhei', maliko: 'Maliko' })[s.spot] : null);
    // The foil last, so it's what gives way on a narrow card (#60).
    const sub = [at, when, s.foil].filter(Boolean).join(' · ');
    const to = s.state === 'live' ? heading(shownDest(s), s.eta) : null;
    const el = html`<div class="live-card${s.state !== 'live' ? ' done' : ''}" style="--c:${color}">
      <div class="live-name"><i></i><b>${s.emoji && !s.message?.urgent ? `${s.emoji} ` : ''}${names.get(rider) ?? rider}</b>
        <span class="muted live-sub" title=${sub}>${sub}</span></div>
      <div class="live-nums">
        <span><b>${st.kmh != null ? units.speedNum(st.kmh) : '–'}</b> ${units.labels.speed}</span>
        <span><b>${st.max5 != null ? units.speedNum(st.max5) : '–'}</b> max 5 min</span>
        <span><b>${hr ?? '–'}</b> bpm</span>
        <span><b>${units.distanceOf(st.km * 1000).toFixed(1)}</b> ${units.labels.distance}</span>
        <span><b>${ago(st.secs)}</b></span>
      </div>
      ${to ? html`<div class="live-to" title=${to}>${to}</div>` : ''}
      ${where ? html`<div class="muted">${where}</div>` : ''}
      ${s.message ? html`<div class="live-msg${s.message.urgent ? ' urgent' : ''}" style="--mbg:${look(s.message).bg};--mink:${look(s.message).ink}">${said(s.message)}</div>` : ''}
      ${offCourse(s) ? html`<div class="live-off" title=${offCourse(s)}>⚠ ${offCourse(s)}</div>` : ''}
      ${s.replay ? html`<div class="live-replay">▶ ${replayNote(s.replay)}</div>` : ''}
      ${s.test ? html`<div class="live-replay">🧪 Test run: off everyone else's maps</div>` : ''}
    </div>`;
    el.classList.toggle('help', !!s.message?.urgent);
    el.onclick = () => map.flyTo({ center: [st.last.lon, st.last.lat], zoom: Math.max(map.getZoom(), 13) });
    return el;
  }

  function escortCard(s, last) {
    const e = s.escort;
    const where = me ? `${meters(distance(me, last))} ${compass(bearing(me, last))} of you` : null;
    const sub = [place(last), `${ago(serverNow - last.t)} ago`].filter(Boolean).join(' · ');
    const el = html`<div class="live-card escort" style="--c:${ESCORT_COLOR}">
      <div class="live-name"><span>${escortIcon(e)}</span><b>${escortTitle(e, names)}</b>
        <span class="muted live-sub" title=${sub}>${sub}</span></div>
      ${escortFor(e, names) ? html`<div class="muted">${escortFor(e, names)}</div>` : ''}
      ${where ? html`<div class="muted">${where}</div>` : ''}
    </div>`;
    el.onclick = () => map.flyTo({ center: [last.lon, last.lat], zoom: Math.max(map.getZoom(), 13) });
    return el;
  }

  let polling = false;
  async function poll() {
    if (Date.now() - heard < STREAM_STALE_MS) return; // the stream has it
    if (polling) return; // never two at once, however slow the last one is
    polling = true;
    try {
      const full = polls % FULL_EVERY === 0;
      merge(await get(full ? 0 : after));
      failed = false;
    } catch (e) {
      console.warn(e);
      failed = true;
    } finally {
      polling = false;
    }
    polls++;
    draw();
  }

  arcsBtn.onclick = () => {
    arcsOn = !arcsOn;
    try { localStorage.setItem('live-arcs', arcsOn ? '1' : '0'); } catch {}
    arcsBtn.textContent = arcsOn ? 'Hide destinations' : 'Show destinations';
    draw();
  };
  pinsBtn.onclick = () => {
    pinsOn = !pinsOn;
    try { localStorage.setItem('live-pins', pinsOn ? '1' : '0'); } catch {}
    pinsBtn.textContent = pinsOn ? 'Hide pins' : 'Show pins';
    draw();
  };
  // The button shows only while a route is in the map's view (#231), so
  // routes are read even while off (a small cached file).
  const routesInView = () => {
    const b = map.getBounds();
    routesBtn.hidden = !(routes ?? []).some(r => routeIn(r, b.getSouth(), b.getWest(), b.getNorth(), b.getEast()));
  };
  routesBtn.hidden = true;
  fetchRoutes().then(r => { routes = r; routesInView(); draw(); });
  map.on('moveend', routesInView);
  routesBtn.onclick = () => {
    routesOn = !routesOn;
    try { localStorage.setItem('live-routes', routesOn ? '1' : '0'); } catch {}
    routesBtn.textContent = routesOn ? 'Hide routes' : 'Show routes';
    draw();
  };
  map.on('click', () => { hovered = pinned = menu = null; info.remove(); });

  meBtn.onclick = () => {
    if (watchId != null) {
      navigator.geolocation.clearWatch(watchId);
      watchId = null;
      me = null;
      meMarker?.remove();
      meBtn.textContent = 'Show where I am';
      draw();
      return;
    }
    if (!navigator.geolocation) {
      meBtn.textContent = 'No location here';
      return;
    }
    meBtn.textContent = 'Finding you…';
    watchId = navigator.geolocation.watchPosition(pos => {
      me = { lat: pos.coords.latitude, lon: pos.coords.longitude };
      meMarker ??= new mapboxgl.Marker({ element: html`<div class="live-me-dot" style="--c:${ME_COLOR}"></div>` });
      meMarker.setLngLat([me.lon, me.lat]).addTo(map);
      if (meBtn.textContent !== 'Hide me') fitted = false; // first fix: fit you in too
      meBtn.textContent = 'Hide me';
      draw();
    }, err => {
      meBtn.textContent = err.code === 1 ? 'Location not allowed' : "Can't find you";
      watchId = null;
    }, { enableHighAccuracy: true, maximumAge: 10e3 });
  };

  // The stream, where there is one. EventSource reconnects by itself (the
  // server closes every 15 min, and a fresh connection starts with a full
  // snapshot); refused (busy) or gone for good, the poll takes over.
  let stream = null;
  if (!fetchLive && typeof EventSource !== 'undefined') {
    const q = new URLSearchParams();
    if (only?.length) q.set('riders', only.join(','));
    stream = new EventSource(`${LIVE_API}/stream?${q}`);
    stream.onmessage = e => {
      try {
        merge(JSON.parse(e.data), true);
        heard = Date.now();
        failed = false;
        draw();
      } catch (err) {
        console.warn(err);
      }
    };
    stream.onerror = () => { if (stream.readyState === EventSource.CLOSED) heard = 0; };
  }

  beachesReady.then(draw);
  // A first poll only if there's no stream to answer straight away.
  if (!stream) poll();
  else setTimeout(poll, 3e3);
  const timer = setInterval(poll, POLL_MS);
  // Ages count up between polls.
  const ticker = setInterval(() => { serverNow += 1; draw(); }, 1000);
  root.stop = () => {
    clearInterval(timer);
    clearInterval(ticker);
    stream?.close();
    sizer.disconnect();
    if (watchId != null) navigator.geolocation.clearWatch(watchId);
    map.remove();
  };
  return root;
}
