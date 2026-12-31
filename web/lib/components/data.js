import { FileAttachment } from 'observablehq:stdlib';
import * as d3 from 'npm:d3';
import * as fmt from './formatters.js';
import * as hst from './hst.js';
import { FOIL_THRESHOLD_KPH } from './color.js';
import { HUB_VERSION, hubSummary, hubDates } from './hub-summary.js';
import { fetchJSON, fetchCSV, LIVE_MS } from './net.js';

// The Hawaii week (from Sunday) and month a run is in, whatever the
// viewer's time zone.
const toWeek = ts => hst.timeWeek(ts);
const toMonth = ts => hst.timeMonth(ts);

export const dryLimit = 0.97;

// With a single paddle up, failed attempts before it can't make up more
// than this share of the foiling distance.
export const onePaddleUpLimit = 0.9;

// A run with no paddle ups never really foiled (a few meters of speed noise
// can still form a "segment"), so it can't be dry.
function isDry(d) {
  if (!(d.paddle_up_count > 0)) return false;
  const share = d.longest_segment_distance / d.distance_on_foil;
  return share > dryLimit || (d.paddle_up_count === 1 && share > onePaddleUpLimit);
}

// Experience going into each run: how many runs, and how much time (in
// total and on foil) the rider had before it, not counting the run itself.
// The distance counterpart is runs.csv's odometer_km; foil_km_before is
// the on-foil odometer (distance_on_foil summed over earlier runs). Each
// activity counts its own (Dustin 2026-12-26, #156): a SUP run's
// experience is the SUP downwinds before it.
function addExperience(runs) {
  const by = new Map();
  for (const r of d3.sort(runs, r => r.ts)) {
    const a = r.activity ?? 'sup_foil';
    if (!by.has(a)) by.set(a, { runsBefore: 0, secBefore: 0, foilSecBefore: 0, foilKmBefore: 0 });
    const e = by.get(a);
    Object.assign(r, { runs_before: e.runsBefore, sec_before: e.secBefore, foil_sec_before: e.foilSecBefore,
                       foil_km_before: e.foilKmBefore });
    // Experience is downwinds' (dwp #98): a list with every run in it
    // ({all: true}) gives the others the same numbers without adding theirs.
    if (r.downwind === false) continue;
    e.runsBefore++;
    e.secBefore += r.duration_sec || 0;
    e.foilSecBefore += r.duration_on_foil || 0;
    e.foilKmBefore += (r.distance_on_foil || 0) / 1000;
  }
  return runs;
}

// Further from land than this (m) and we're not looking at the right
// coastline (a run off Hood River, say): the distance is unknown. About
// half the widest channel between the main islands. max_distance in
// db/run-stats.sql uses the same cap.
export const MAX_LAND_DIST = 60000;
const landDist = m => m != null && m <= MAX_LAND_DIST ? m : null;

// What a run that didn't start or end near a known beach (null in
// runs.csv, see db/run-stats.sql) shows for its beach and region.
export const UNKNOWN_BEACH = 'Unknown';
export const UNKNOWN_REGION = 'Elsewhere';

// The rider's runs, downwind ones only by default (dwp #98): a run that
// wasn't a downwinder is listed on the runs table but never counted, so
// it stays out of everything else, experience included. { all: true }
// keeps every run, for the runs table. Older runs.csv files have no
// downwind column at all, and every run in them is a downwind, so a
// missing column counts.
export async function fetchMeta(f, { all = false } = {}) {
  var normalizeFoil = function (fn) {
    return fn.replace(/\s+\d+\.\d+ cm2/, '');
  };
  // An activity that rides no foil (a SUP) has no foil to be unknown:
  // its foil is blank. Until activities.csv is read, every run rides one.
  const noFoil = await fetchActivities()
    .then(list => new Set(list.filter(a => !a.kinds.includes('foil')).map(a => a.slug)));
  return f()
    .csv({ typed: true })
    .then(data => addExperience(
      (all ? data : data.filter(d => d.downwind !== false)).map(d => {
        const ts = new Date(d.ts * 1000);
        return {
          ...d,
          ts: ts,
          date: ts,
          time: ts,
          start_beach: d.start_beach || UNKNOWN_BEACH,
          end_beach: d.end_beach || UNKNOWN_BEACH,
          region: d.region || UNKNOWN_REGION,
          beaches_known: !!(d.start_beach && d.end_beach),
          max_distance: landDist(d.max_distance),
          longest_segment_start: new Date(d.longest_segment_start),
          longest_segment_end: new Date(d.longest_segment_end),
          foil: d.foil ? normalizeFoil(d.foil) : noFoil.has(d.activity) ? '' : 'unknown foil',
          // Runs entered by hand (db/import-manual.sql) have no GPS track.
          // Older runs.csv exports have no has_track column at all.
          has_track: d.has_track !== false,
          pct_dist_on_foil: d.distance_on_foil / (1000 * d.distance_km),
          pct_time_on_foil: d.duration_on_foil / d.duration_sec,
          linkedDate: { date: ts, id: d.id },
          month: toMonth(ts),
          week: toWeek(ts),
          dry: isDry(d),
          wind_data: {
            avg_avg: d.avg_wavg,
            avg_max: d.max_wavg,
            gust_avg: d.avg_wgust,
            gust_max: d.max_wgust,
            avg_dir: d.avg_wdir,
          },
        };
      })
    ));
}

// s3.us-east-1.amazonaws.com/db.downwind.pro
const DATAHOST = 'd2qwe1xndvncw9.cloudfront.net';

// Whose runs this site shows: the hostname's first label, so
// walter.downwind.pro shows Walter's. downwind.pro itself and localhost
// show Dustin's. ?rider=walter overrides it, for trying one rider's data
// anywhere.
const SLUG = /^[a-z][a-z0-9-]*$/;
export const rider = (() => {
  const asked = new URLSearchParams(location.search).get('rider');
  if (SLUG.test(asked ?? '')) return asked;
  const [label, ...rest] = location.hostname.split('.');
  return rest.join('.') === 'downwind.pro' && SLUG.test(label) ? label : 'dustin';
})();

// Every rider (the riders table, db/schema.sql), with runs first in the
// order they started, published as runs/riders.csv by db/publish. runs is
// how many runs they have (0 for a rider who has none yet). A blank flag
// means yes. hub: listed on the hub's pages; versus: offered on
// versus.html; compare: a rider on compare.html; together: shown beside
// other riders on a ride they shared. maxHr is their max heart rate for
// heart rate zones (maxHrSet when they gave it with the bot's !maxhr,
// else worked out from their runs); null in older files.
const FLAGS = ['hub', 'versus', 'compare', 'together'];
let ridersP = null;
export function fetchRiders() {
  ridersP ??= fetchCSV(`https://${DATAHOST}/runs/riders.csv`, d3.autoType)
    // Nobody when it can't be read, so pages still draw.
    .catch(() => [])
    .then(rows => rows.map(r => ({
      rider: r.rider,
      // Their name as it's written, or their username as it is (dwp #213).
      name: r.name || r.rider,
      // Older riders.csv files list only riders with runs and no count.
      runs: r.runs ?? null,
      maxHr: r.max_hr ?? null,
      maxHrSet: r.max_hr_set != null,
      ...Object.fromEntries(FLAGS.map(f => [f, r[f] !== false])),
    })));
  return ridersP;
}

// A rider's name for showing: the name they set, as written, else their
// username as it is, never re-capitalized (dwp #213). nameOf(rider).
export const riderNamer = () => fetchRiders().then(rs => {
  const names = new Map(rs.map(r => [r.rider, r.name]));
  return r => names.get(r) ?? r;
});

// The riders with runs who take part in `flag`, e.g. ridersWith('hub').
export const ridersWith = flag => fetchRiders().then(rs => rs.filter(r => r[flag] && r.runs !== 0));

// The hub front page's riders and recent runs (runs/hub.json, dwp #155),
// times as Dates. Until publish has made it, it's made here from every hub
// rider's runs.csv, by the same code (hub-summary.js).
export async function fetchHub() {
  const h = await fetchJSON(`https://${DATAHOST}/runs/hub.json`).catch(() => null);
  if (h?.v === HUB_VERSION) return hubDates(h);
  const riders = await Promise.all((await ridersWith('hub')).map(async r => ({
    rider: r.rider, name: r.name,
    runs: await fetchMeta(() => riderFile('runs.csv', r.rider)).catch(() => []),
  })));
  return hubDates(hubSummary(riders));
}

// What riders do on the water (the activities table, db/schema.sql),
// published as runs/activities.csv by db/publish: slug, name, health (the
// Health workout word the apps record), kinds (the gear kinds it takes,
// comma separated). Whether an activity rides a foil is kinds having
// 'foil'. Empty until the file is out, so pages fall back to the slug.
let activitiesP = null;
export function fetchActivities() {
  activitiesP ??= fetchCSV(`https://${DATAHOST}/runs/activities.csv`, d3.autoType)
    // Nobody when it can't be read, so pages still draw.
    .catch(() => [])
    .then(rows => rows.map(r => ({
      slug: r.slug,
      name: r.name || r.slug,
      health: r.health || null,
      kinds: (r.kinds || '').split(',').filter(Boolean),
    })));
  return activitiesP;
}

// Every piece of gear a run went with, in the order activities.csv lists
// kinds (foil, tail, board, then wing, kite, ...): [{kind, name}] from
// runs.csv's gear JSON (dwp #187), with fetchMeta's shortened foil name.
// Older exports have no gear column: their foil, tail and board.
const GEAR_ORDER = ['foil', 'tail', 'board'];
export function runGear(meta) {
  let gear = {};
  try { gear = typeof meta.gear === 'string' ? JSON.parse(meta.gear) : meta.gear ?? {}; } catch {}
  if (!gear || !Object.keys(gear).length) gear = {foil: meta.foil, tail: meta.tail, board: meta.board};
  const rank = k => (GEAR_ORDER.indexOf(k) + 1) || GEAR_ORDER.length + 1;
  return Object.entries(gear)
    .map(([kind, name]) => ({kind, name: kind === 'foil' && meta.foil && meta.foil !== 'unknown foil' ? meta.foil : name}))
    .filter(g => g.name && g.name !== 'unknown foil' && g.name !== 'unspecified')
    .sort((a, b) => rank(a.kind) - rank(b.kind) || a.kind.localeCompare(b.kind));
}

// "the Armstrong HA925, Speed 200 tail, KT SuperK 70L and Duotone Unit
// 5.5 wing": a kind's word is added when the name doesn't say it (boards
// and foils never need it).
export function gearPhrase(meta) {
  const names = runGear(meta).map(({kind, name}) =>
    kind === 'foil' || kind === 'board' || new RegExp(kind === 'tail' ? 'tail|stab' : kind, 'i').test(name) ? name : `${name} ${kind}`);
  if (!names.length) return '';
  return `the ${names.length > 1 ? `${names.slice(0, -1).join(', ')} and ${names.at(-1)}` : names[0]}`;
}

// The beaches' timing lines (dwp #138, #143), published as
// runs/beach-lines.json by db/publish: GeoJSON LineStrings with properties
// beach (its name), kind ('start' or 'finish') and name. None when it
// can't be read, so maps still draw.
let beachLinesP = null;
export function fetchBeachLines() {
  beachLinesP ??= fetchJSON(`https://${DATAHOST}/runs/beach-lines.json`)
    .then(g => g?.features ?? [])
    .catch(() => []);
  return beachLinesP;
}

// The routes (dwp #160), published as runs/routes.json by db/publish
// (db/route_geom.py routes_json): each with start and finish ({lat, lon, r
// meters, name}) and left, right and center edges as [lat, lon]s. None
// when it can't be read, so maps still draw.
let routesP = null;
export function fetchRoutes() {
  routesP ??= fetchJSON(`https://${DATAHOST}/runs/routes.json`)
    .then(r => r?.routes ?? [])
    .catch(() => []);
  return routesP;
}

// The lines a run is timed on: its start beach's start line and its end
// beach's finish line, as {kind, name, coords: [[lon, lat], ...]}.
export function courseLinesFor(lines, meta) {
  return lines
    .filter(f => (f.properties.kind === 'start' && f.properties.beach === meta.start_beach) ||
                 (f.properties.kind === 'finish' && f.properties.beach === meta.end_beach))
    .map(f => ({ kind: f.properties.kind, name: f.properties.name, coords: f.geometry.coordinates }));
}

// Every run's start and finish lines, each once: the compare and
// together maps, where riders may have started or finished at different
// beaches.
export function courseLinesForRuns(lines, metas) {
  return [...new Map(metas.flatMap(m => courseLinesFor(lines, m)).map(l => [`${l.kind} ${l.name}`, l])).values()];
}

// Each rider's files live under runs/rider=<rider>/ on the CDN (see
// db/publish): runs.csv, crashes.csv and run_buoy.csv beside the
// tracks at dwid=<id>/data.csv.
const baseFor = who => `https://${DATAHOST}/runs/rider%3D${who}/`;

// One of the rider's list files from the CDN, in the shape fetchMeta and
// the pages expect from a FileAttachment (`.csv({typed})`).
// `who` reads another rider's file (the root page's rider picker).
export function riderFile(name, who = rider) {
  return {
    csv: ({ typed = false } = {}) => fetchCSV(baseFor(who) + name, typed ? d3.autoType : undefined),
  };
}

// A run tagged with another rider (see withRider) reads from that rider's
// layout.
// Marks runs as `who`'s, so fetchRun finds their tracks from any rider's
// site.
export const withRider = (runs, who) => runs.map(r => ({ ...r, rider: who }));

// Other riders' runs that went with this rider's (together.csv, from
// db/export-lists.sql), as a map from run id to the [{other_rider,
// other_id}] who went with it.
// Empty until the rider's export includes the file.
let togetherP = null;
export function fetchTogether() {
  togetherP ??= riderFile('together.csv')
    .csv({ typed: true })
    .then(rows => d3.group(rows, r => r.id))
    .catch(() => new Map());
  return togetherP;
}

export function runDataURL(meta) {
  return `${baseFor(meta.rider ?? rider)}dwid%3D${meta.id}/data.csv`;
}

// The rider's lifetime time on the water at a moment in the run: their
// time before it (sec_before, from fetchMeta) plus how far into it this is.
const lifetimeSec = (meta, tsi) => meta.sec_before + Math.max(0, tsi - meta.ts.getTime() / 1000);

// The on-foil odometer (m) at each point: distance covered while over the
// foiling speed, scaled so the run adds exactly its distance_on_foil (which
// db/run-stats.sql works out with debounced islands), on top of the
// rider's foil_km_before.
function addFoilOdometer(meta, data) {
  const steps = data.map((d, i) =>
    i > 0 && !d.synthetic && d.speed > FOIL_THRESHOLD_KPH ? Math.max(0, d.distance - data[i - 1].distance) : 0);
  const raw = d3.sum(steps);
  const scale = raw > 0 ? (meta.distance_on_foil || 0) / raw : 0;
  let m = 1000 * (meta.foil_km_before || 0);
  data.forEach((d, i) => { m += steps[i] * scale; d.foil_odometer = m; });
  return data;
}

// A run's run.json (publish's db/app-json.mjs, for the apps: its trim and
// so on), or null when there's none or it can't be had.
export async function fetchRunJson(meta) {
  if (!meta.has_track) return null;
  try {
    return await fetchJSON(runDataURL(meta).replace(/data\.csv$/, 'run.json'));
  } catch {
    return null;
  }
}

// A run's ocean current minutes (current.csv, dwp #241), or [] when it has
// none (a run away from Kīhei and the north shore) or the read fails.
export async function fetchRunCurrent(meta) {
  if (!meta.has_track) return [];
  try {
    return (await fetchCSV(runDataURL(meta).replace(/data\.csv$/, 'current.csv'), d3.autoType))
      .map(d => ({...d, ts: new Date(d.ts)}));
  } catch {
    return [];
  }
}

// The current model's points around a run, at each 3-hourly step from
// before its start to after its end (current_grid.csv, dwp #257), for the
// track viewer's Model current layer; [] as fetchRunCurrent.
export async function fetchRunCurrentGrid(meta) {
  if (!meta.has_track) return [];
  try {
    return (await fetchCSV(runDataURL(meta).replace(/data\.csv$/, 'current_grid.csv'), d3.autoType))
      .map(d => ({...d, ts: new Date(d.ts)}));
  } catch {
    return [];
  }
}

export async function fetchRun(meta) {
  if (!meta.has_track) return approximateRoute(meta);
  return fetchCSV(runDataURL(meta), d3.autoType).then(data => trackPoints(meta, data));
}

// A run's data.csv rows (d3.autoType'd) as fetchRun returns them: in time
// order, with dates, odometers and lifetime seconds. Publish's app JSON
// (db/app-json.mjs) reads local files through this too.
export function trackPoints(meta, data) {
  return addFoilOdometer(meta, d3.sort(
    data.map(d => ({
      ...d,
      distance_to_land: landDist(d.distance_to_land),
      odometer: d.distance + 1000 * meta.odometer_km,
      lifetime_sec: lifetimeSec(meta, d.tsi),
      ts: new Date(d.tsi * 1000),
    })),
    d => d.tsi
  ));
}

// Island outlines (db/islands/islands-geojson.py), loaded only when a run
// without a GPS track needs them.
let islandsP = null;
function islands() {
  islandsP ??= FileAttachment('../data/islands.json')
    .json()
    .then(fc => fc.features.map(f => f.geometry.coordinates[0]))
    .catch(() => []);
  return islandsP;
}

// Planar ray casting on lon/lat; fine at island scale.
function onLand(lon, lat, rings) {
  return rings.some(ring => {
    let inside = false;
    for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      const [xi, yi] = ring[i];
      const [xj, yj] = ring[j];
      if (yi > lat !== yj > lat && lon < ((xj - xi) * (lat - yi)) / (yj - yi) + xi) inside = !inside;
    }
    return inside;
  });
}

// A stand-in track for a run with no GPS data: a gentle arc from the start
// beach to the end beach, with time and distance spread evenly along it.
// The arc bows to whichever side of the straight line crosses less land,
// i.e. out to sea. Speed and heart rate are left null, and every point is
// marked `approximate`, so the map draws it as a guess and nothing derives
// stats from it.
export async function approximateRoute(meta, points = 60) {
  const { start_lat, start_lon, end_lat, end_lon } = meta;
  if ([start_lat, start_lon, end_lat, end_lon].some(v => v == null || isNaN(v))) return [];
  // Flat-earth math in km is plenty over a few km.
  const kmPerLon = 111.32 * Math.cos((start_lat * Math.PI) / 180);
  const kmPerLat = 110.57;
  const dx = (end_lon - start_lon) * kmPerLon;
  const dy = (end_lat - start_lat) * kmPerLat;
  const chord = Math.hypot(dx, dy);
  const bow = 0.15 * chord;
  const arc = side => {
    // Quadratic Bezier; the control point sits twice the bow out from the
    // chord's middle, so the curve's midpoint lands `bow` km off the chord.
    const cx = dx / 2 + (chord > 0 ? (2 * bow * side * -dy) / chord : 0);
    const cy = dy / 2 + (chord > 0 ? (2 * bow * side * dx) / chord : 0);
    return d3.range(points).map(i => {
      const t = i / (points - 1);
      return {
        t,
        lon: start_lon + (2 * (1 - t) * t * cx + t * t * dx) / kmPerLon,
        lat: start_lat + (2 * (1 - t) * t * cy + t * t * dy) / kmPerLat,
      };
    });
  };
  const rings = await islands();
  const landPoints = path => path.filter(p => onLand(p.lon, p.lat, rings)).length;
  const [left, right] = [arc(1), arc(-1)];
  const path = landPoints(right) < landPoints(left) ? right : left;

  const startTsi = meta.ts.getTime() / 1000;
  const totalM = meta.distance_km * 1000;
  return path.map(({ t, lat, lon }) => {
    const tsi = startTsi + t * meta.duration_sec;
    return {
      approximate: true,
      tsi,
      ts: new Date(tsi * 1000),
      lat,
      lon,
      speed: null,
      hr: null,
      avg_speed_1k: null,
      distance_to_land: null,
      distance: t * totalM,
      odometer: t * totalM + 1000 * meta.odometer_km,
      foil_odometer: 1000 * (meta.foil_km_before || 0) + t * (meta.distance_on_foil || 0),
      lifetime_sec: lifetimeSec(meta, tsi),
    };
  });
}

function inRange(meta, allRows) {
  if (allRows.length == 0) {
    return [];
  }
  const start = meta.ts;
  const end = new Date(start.getTime() + meta.duration_sec * 1000);

  let lastBefore = null;
  const inRange = [];

  for (let i = 0; i < allRows.length; i++) {
    const row = allRows[i];
    if (row.ts < start) {
      lastBefore = row;
    } else if (row.ts <= end) {
      inRange.push(row);
    } else {
      break;
    }
  }

  // Clone the first row before pinning it to the run start: rows are
  // references into allRows, so mutating in place would corrupt the
  // cached day data for other callers. `at` keeps when it was really read,
  // for anything that has to know how old the pinned reading is
  // (wind-at.js, dwp #115): the reading before the run can be hours old
  // when the station was down.
  if (lastBefore) {
    return [{ ...lastBefore, ts: meta.ts, at: lastBefore.ts }, ...inRange];
  }
  if (inRange.length === 0) {
    return [];
  }
  const [first, ...rest] = inRange;
  return [{ ...first, ts: meta.ts, at: first.ts }, ...rest];
}

// A wind CSV field: an empty one is a missing value, not 0 (which +'' is).
const windNum = v => (v == null || v === '' ? null : +v);

export async function fetchWind(meta) {
  let site = undefined;
  if (meta.region == 'Kihei') {
    site = 'kihei';
  } else if (meta.region == 'Maui North Shore') {
    site = 'hookipa';
  } else {
    return [];
  }
  const day = fmt.date(meta.ts);

  const runDataURL = `https://${DATAHOST}/wind/site%3D${site}/day%3D${day}/data.csv`;
  return fetchCSV(runDataURL, row => ({
      ...row,
      ts: new Date(row.ts),
      wavg: windNum(row.wavg),
      wdir: windNum(row.wdir),
      wgust: windNum(row.wgust),
      wlull: windNum(row.wlull),
    }))
    .catch(err => [])
    .then(allRows => inRange(meta, allRows));
}

// The Grand Wailea cam (db/cams/cam_motion.py), and how far from it a
// Kihei run's track has to come to count as passing it.
export const WAILEA_CAM = {lat: 20.6858, lon: -156.4425};
const CAM_PASS_M = 3000;
const CAM_WINDOW_MS = 45 * 60 * 1000;

// autoType doesn't take the database's "2026-10-12 22:28:00+00" stamps.
const camRow = row => ({...d3.autoType({...row, ts: ''}), ts: new Date(row.ts)});

// The Wailea cam's reading for a Kihei run, from cam_motion and cam_images
// (db/cam-ingest, published per day like wind): the measured reading nearest
// when the track came closest to the cam, or the run's end when it never got
// within CAM_PASS_M (or has no track), and no further than CAM_WINDOW_MS
// away. {reading, images (kind -> URL), at, passed}, or null.
export async function fetchCamReport(meta, track) {
  if (meta.region !== 'Kihei') return null;
  const near = track?.length
    ? d3.least(track, d => d3.geoDistance([d.lon, d.lat], [WAILEA_CAM.lon, WAILEA_CAM.lat]))
    : null;
  const passed = near?.ts && d3.geoDistance([near.lon, near.lat], [WAILEA_CAM.lon, WAILEA_CAM.lat]) * 6371e3 <= CAM_PASS_M;
  const at = passed ? near.ts : new Date(meta.ts.getTime() + meta.duration_sec * 1000);
  const day = fmt.date(meta.ts);
  const [motion, images] = await Promise.all([
    fetchCsvForDay('cam_motion', 'wailea', day, camRow),
    fetchCsvForDay('cam_images', 'wailea', day, camRow),
  ]);
  const measured = motion.filter(d => !d.skipped && d.dx != null);
  const reading = d3.least(measured, d => Math.abs(d.ts - at));
  if (!reading || Math.abs(reading.ts - at) > CAM_WINDOW_MS) return null;
  return {
    reading,
    images: Object.fromEntries(images
      .filter(d => +d.ts === +reading.ts)
      .map(d => [d.kind, `https://${DATAHOST}/${d.key}`])),
    at,
    passed,
  };
}

// AlertWest's panorama from the hill above Wailea (db/cams/cams.py
// "wailea_pano") and the compass wedge each crop of it looks along, from
// landmarks in the panorama (Puʻu Ōlaʻi, the Kaheawa turbines; about ±2°).
export const WAILEA_PANO = {lat: 20.681792, lon: -156.413713, crops: [
  {kind: 'kihei', label: 'Kīhei to Maʻalaea', from: 292, to: 333},
  {kind: 'wailea', label: 'Wailea coast', from: 227, to: 292},
  {kind: 'makena', label: 'Mākena and Puʻu Ōlaʻi', from: 207, to: 227},
]};
const PANO_RANGE_M = 15000;
const PANO_WINDOW_MS = 15 * 60 * 1000;

function bearing(from, to) {
  const r = Math.PI / 180, φ1 = from.lat * r, φ2 = to.lat * r, dλ = (to.lon - from.lon) * r;
  const y = Math.sin(dλ) * Math.cos(φ2);
  const x = Math.cos(φ1) * Math.sin(φ2) - Math.sin(φ1) * Math.cos(φ2) * Math.cos(dλ);
  return (Math.atan2(y, x) / r + 360) % 360;
}

// The panorama crops a run's track went through: for each crop whose wedge
// the track entered (within PANO_RANGE_M of the cam), the image nearest the
// middle of its time there, no further than PANO_WINDOW_MS away.
// [{kind, label, ts, at, url}], north to south; empty when none.
export async function fetchPanoReport(meta, track) {
  if (!track?.length || !track[0].ts) return [];
  const images = await fetchCsvForDay('cam_images', 'wailea_pano', fmt.date(meta.ts), camRow);
  if (!images.length) return [];
  return WAILEA_PANO.crops.flatMap(c => {
    const inside = track.filter(d => {
      const b = bearing(WAILEA_PANO, d);
      return b >= c.from && b < c.to && d3.geoDistance([d.lon, d.lat], [WAILEA_PANO.lon, WAILEA_PANO.lat]) * 6371e3 <= PANO_RANGE_M;
    });
    if (!inside.length) return [];
    const at = inside[Math.floor(inside.length / 2)].ts;
    const img = d3.least(images.filter(d => d.kind === c.kind), d => Math.abs(d.ts - at));
    if (!img || Math.abs(img.ts - at) > PANO_WINDOW_MS) return [];
    return [{kind: c.kind, label: c.label, ts: img.ts, at, url: `https://${DATAHOST}/${img.key}`}];
  });
}

// A cam's readings over the given HST days (cam_motion), oldest first, each
// with the images taken with it (kind -> URL, from cam_images).
export async function fetchCamReadings(site, days) {
  const perDay = await Promise.all(days.map(day => Promise.all([
    fetchCsvForDay('cam_motion', site, day, camRow),
    fetchCsvForDay('cam_images', site, day, camRow),
  ])));
  const motion = perDay.flatMap(([m]) => m);
  const images = d3.group(perDay.flatMap(([, i]) => i), d => +d.ts);
  return motion
    .map(d => ({...d, images: Object.fromEntries((images.get(+d.ts) ?? []).map(i => [i.kind, `https://${DATAHOST}/${i.key}`]))}))
    .sort((a, b) => a.ts - b.ts);
}

// A cam's images over days (HST, from cam_images) with no motion readings,
// like the AlertWest panorama crops: [{ts, images: kind -> URL}], oldest first.
export async function fetchCamImages(site, days) {
  const rows = (await Promise.all(days.map(day => fetchCsvForDay('cam_images', site, day, camRow)))).flat();
  return d3.groups(rows, d => +d.ts)
    .map(([ts, imgs]) => ({ts: new Date(ts), images: Object.fromEntries(imgs.map(i => [i.kind, `https://${DATAHOST}/${i.key}`]))}))
    .sort((a, b) => a.ts - b.ts);
}

// live/wind.json, which matrix-bot replaces as the stations' MQTT feed
// reports (see live/mqtt_weather.py): {stations: site -> readings, oldest
// first, over the last 24 hours; rating: Node-RED's latest run rating
// ({ts, rec, kihei, ns}, sides scored 0-4) or null}. null if it's missing
// or unreadable. When it can't be had within a few seconds, the last copy
// this page did get (null if none): callers check readings' ages, and fall
// back to the published day files when they're stale.
let lastLiveWind = null;
export async function fetchLiveWind() {
  try {
    const {stations, rating} = await fetchJSON(`https://${DATAHOST}/live/wind.json`, {cache: 'no-cache', timeout: LIVE_MS});
    return lastLiveWind = {
      stations: Object.fromEntries(Object.entries(stations).map(([site, {readings}]) => [
        site,
        readings.map(([ts, wavg, wgust, wlull, wdir]) => ({ts: new Date(ts), wavg, wgust, wlull, wdir})),
      ])),
      rating: rating ? {...rating, ts: new Date(rating.stamp)} : null,
    };
  } catch {
    return lastLiveWind;
  }
}

// Today's runs at a watch spot (kihei, maliko) from the watch feed: who
// said they're going (start times), who went, and their ratings, as
// [{run, hour, going: [{at, n}], went, didntGo, rated: {n, avg} | null,
// unknown}] by start hour: the counts are known riders (devices linked to
// one), and unknown has the same for devices nobody has linked (or null) (runCountsFeed below). Only today's (HST) runs.
const todaysRuns = runs => {
  const today = new Date(Date.now() - 10 * 3600e3).toISOString().slice(0, 10);
  return runs.filter(d => d.run.startsWith(`${today}/`));
};

// All the runs in the feed's counts, or null when it can't be had within a
// few seconds: a slow or down server must never hold up the page.
async function fetchCountRuns(spot) {
  try {
    const {counts} = await fetchJSON(`https://${DATAHOST}/live/watch/${spot}.json`, {cache: 'no-cache', timeout: 4000});
    return counts?.runs ?? [];
  } catch {
    return null;
  }
}

// Today's run counts every minute (while the page is visible), on their own
// so they never hold up the wind cards; a failed fetch keeps the last good
// counts (null only if there never were any).
export async function* runCountsFeed(spot, every = 60e3) {
  let last = null;
  while (true) {
    last = (await fetchCountRuns(spot)) ?? last;
    yield last && todaysRuns(last);
    do await new Promise(resolve => setTimeout(resolve, every));
    while (document.hidden);
  }
}

// The last `hours` of a wind station's readings, oldest first.
export async function fetchRecentWind(site, hours = 6) {
  const end = new Date();
  const start = new Date(end.getTime() - hours * 3600 * 1000);
  const rows = (
    await Promise.all(
      enumerateDays(start, end).map(day =>
        fetchCsvForDay('wind', site, day, row => ({
          ts: new Date(row.ts),
          wavg: +row.wavg,
          wdir: +row.wdir,
          wgust: +row.wgust,
          wlull: +row.wlull,
        }))
      )
    )
  ).flat();
  return rows.filter(d => d.ts >= start && d.ts <= end).sort((a, b) => d3.ascending(a.ts, b.ts));
}

// Wind forecasts for a site (db/forecast-ingest's wind_forecast) valid on
// the given HST days: {model, issued, lead_days, ts, wavg, wdir}, issued
// null on backfilled day-ahead rows.
export async function fetchWindForecast(site, days) {
  const rows = (
    await Promise.all(
      days.map(day =>
        fetchCsvForDay('wind_forecast', site, day, row => ({
          model: row.model,
          issued: row.issued ? new Date(row.issued) : null,
          lead_days: row.lead_days ? +row.lead_days : null,
          ts: new Date(row.ts),
          wavg: +row.wavg,
          wdir: +row.wdir,
        }))
      )
    )
  ).flat();
  return rows.sort((a, b) => d3.ascending(a.ts, b.ts));
}

// The route current forecast for a page (current_forecast, dwp #241):
// site kihei or maliko, days 'YYYY-MM-DD'.
export async function fetchCurrentForecast(site, days) {
  const rows = (await Promise.all(days.map(day => fetchCsvForDay('current_forecast', site, day, row => ({
    ts: new Date(row.ts),
    along_kn: +row.along_kn,
    cross_kn: +row.cross_kn,
  }))))).flat();
  return rows.sort((a, b) => d3.ascending(a.ts, b.ts));
}

export function toRelative(series, tsKey = 'ts', outKey = 't') {
  if (!Array.isArray(series) || series.length === 0) return [];
  const toScalar = v => (v instanceof Date ? v.getTime() : +v);
  const t0 = toScalar(series[0][tsKey]);
  return series.map(d => ({ ...d, [outKey]: toScalar(d[tsKey]) - t0 }));
}

function parseSwellPartitionRow(row) {
  return {
    ...row,
    ts: new Date(row.ts),
    rank: +row.rank,
    period: +row.period,
    direction: +row.direction,
    spread: +row.spread,
    height: +row.height * 3.2808399,
    energy: +row.energy,
    // Empty when there was no spectrum within 3 hours (see update.sql).
    surflineKJ: row.surfline_kj === '' || row.surfline_kj == null ? null : +row.surfline_kj
  };
}

function groupSwellPartitionRows(rows) {
  // Group by timestamp. Use getTime() so equal times collapse together.
  const grouped = d3.group(rows, d => d.ts.getTime());

  return Array.from(grouped, ([ts, groupRows]) => ({
    ts: new Date(Number(ts)),
    values: groupRows
      .slice()                 // don't mutate the original rows
      .sort((a, b) => d3.ascending(a.rank, b.rank))
  })).sort((a, b) => d3.ascending(a.ts, b.ts));
}

export async function fetchSwell(meta) {
  let site = undefined;
  if (meta.region == 'Maui North Shore') {
    site = 'pauwela';
  } else {
    return [];
  }
  const day = fmt.date(meta.ts);

  const runDataURL = `https://${DATAHOST}/swell_partition/site%3D${site}/day%3D${day}/data.csv`;
  return fetchCSV(runDataURL, parseSwellPartitionRow)
    .catch(err => [])
    .then(groupSwellPartitionRows)
    .then(allRows => inRange(meta, allRows))
}

// The buoy uploads are partitioned by Hawaii calendar day (see
// db/publish), so enumerate days in HST regardless of the
// viewer's own time zone. Hawaii has no DST, so a fixed offset is exact.
const HST_OFFSET_MS = 10 * 3600 * 1000;

function hstDay(ts) {
  return new Date(ts.getTime() - HST_OFFSET_MS).toISOString().slice(0, 10);
}

// Every HST calendar day [start, end] touches, inclusive.
function enumerateDays(start, end) {
  const days = [];
  const dayMs = 24 * 3600 * 1000;
  for (let t = start.getTime(); hstDay(new Date(t)) <= hstDay(end); t += dayMs) {
    days.push(hstDay(new Date(t)));
  }
  return days;
}

// Memoized per URL: comparison views ask for the same days repeatedly (many
// runs share a day, and every run snapshot spans a day boundary or two).
// Callers must not mutate the returned rows.
const dayCsvCache = new Map();

async function fetchCsvForDay(table, site, day, rowMapper) {
  const url = `https://${DATAHOST}/${table}/site%3D${site}/day%3D${day}/data.csv`;
  if (!dayCsvCache.has(url)) {
    // A failed read is [] for now, and forgotten so the next ask (the spot
    // pages reload wind every minute) tries again.
    dayCsvCache.set(url, fetchCSV(url, rowMapper).catch(err => { dayCsvCache.delete(url); return []; }));
  }
  return dayCsvCache.get(url);
}

function parseSwellSpectrumRow(row) {
  return {
    ...row,
    ts: new Date(row.ts),
    freq: +row.freq,
    energy: +row.energy,
    direction: +row.direction,
    r1: +row.r1
  };
}

// Flat per-(ts, freq) rows -- not grouped, since a spectrogram/histogram
// wants every bin as its own mark rather than one array per reading.
export async function fetchSwellSpectrumWindow(site, start, end) {
  if (!site) return [];
  const days = enumerateDays(start, end);
  const rows = (
    await Promise.all(days.map(day => fetchCsvForDay('swell_spectrum', site, day, parseSwellSpectrumRow)))
  ).flat();
  return rows
    .filter(d => d.ts >= start && d.ts <= end)
    .sort((a, b) => d3.ascending(a.ts, b.ts) || d3.ascending(a.freq, b.freq));
}

export async function fetchSwellPartitionWindow(site, start, end) {
  if (!site) return [];
  const days = enumerateDays(start, end);
  const rows = (
    await Promise.all(days.map(day => fetchCsvForDay('swell_partition', site, day, parseSwellPartitionRow)))
  ).flat();
  return groupSwellPartitionRows(rows.filter(d => d.ts >= start && d.ts <= end));
}

// Windowed around a run: from `lookbackHours` before the run started through
// the end of the run, so a spectrogram/partition chart can show the
// conditions building into the run, not just the run's own duration.
export async function fetchSwellSpectrum(meta, lookbackHours = 6) {
  if (meta.region != 'Maui North Shore') return [];
  // Nothing archived before BUOY_DATA_START, so don't ask for those days.
  const start = new Date(Math.max(meta.ts.getTime() - lookbackHours * 3600 * 1000, +BUOY_DATA_START));
  const end = new Date(meta.ts.getTime() + meta.duration_sec * 1000);
  if (end < start) return [];
  return fetchSwellSpectrumWindow('pauwela', start, end);
}

// Rolling window ending now, for standalone (non-run) buoy analysis.
export async function fetchRecentSwellSpectrum(hours = 24, site = 'pauwela') {
  const end = new Date();
  const start = new Date(end.getTime() - hours * 3600 * 1000);
  return fetchSwellSpectrumWindow(site, start, end);
}

export async function fetchRecentSwellPartition(hours = 24, site = 'pauwela') {
  const end = new Date();
  const start = new Date(end.getTime() - hours * 3600 * 1000);
  return fetchSwellPartitionWindow(site, start, end);
}

// Spectral + partition capture at Pauwela only goes back this far; runs
// before it have no buoy data to compare.
export const BUOY_DATA_START = new Date('2026-07-22T00:00:00-10:00');

export function buoySite(meta) {
  return meta?.region == 'Maui North Shore' ? 'pauwela' : null;
}

// Timestamps in page URLs (the buoy page's ?t= and ?c=) are written as
// Hawaii local time to the minute, e.g. 2026-10-02T18:56 -- readable, and
// the same moment for anyone opening the link.
export function toHstParam(ts) {
  return new Date(ts.getTime() - HST_OFFSET_MS).toISOString().slice(0, 16);
}

export function parseHstParam(s) {
  if (!s || !/^\d{4}-\d\d-\d\dT\d\d:\d\d$/.test(s)) return null;
  const ts = new Date(`${s}:00-10:00`);
  return isNaN(ts) ? null : ts;
}

export function hasBuoyData(meta) {
  return buoySite(meta) != null && meta.ts >= BUOY_DATA_START;
}

export function runMidpoint(meta) {
  return new Date(meta.ts.getTime() + (meta.duration_sec * 1000) / 2);
}

// When a spectrum was actually measured. NDBC stamps each hourly spectrum
// on the hour, 4 minutes after the :56 report whose sample it is -- but
// until that report is out, the slot briefly holds the :26 sample instead
// (see the pairing notes in db/swell/update.sql). `reportTimes` is the set
// of standard-report times (ms) known around it: no :56 report yet but a
// :26 one means the slot still holds the :26 sample.
export function spectrumSampleTime(slotTs, reportTimes) {
  const t = +slotTs;
  const final = t - 4 * 60 * 1000;
  const provisional = t - 34 * 60 * 1000;
  return new Date(!reportTimes.has(final) && reportTimes.has(provisional) ? provisional : final);
}

// Standard-report times (ms) in grouped swell_partition readings.
export function reportTimes(swell) {
  return new Set(swell.filter(d => d.values.some(v => v.rank === 1)).map(d => +d.ts));
}

// Buoy conditions closest to a single moment: the nearest spectral reading
// (flat per-bin rows) and the nearest swell_partition reading (whose rank 1
// row is NDBC's overall sea state). Readings are hourly-ish, so look a few
// hours either side to tolerate gaps. Returns null if there's nothing.
export async function fetchBuoySnapshot(ts, site = 'pauwela', { windowHours = 3 } = {}) {
  const start = new Date(ts.getTime() - windowHours * 3600 * 1000);
  const end = new Date(ts.getTime() + windowHours * 3600 * 1000);
  const [spectrum, partitions] = await Promise.all([
    fetchSwellSpectrumWindow(site, start, end),
    fetchSwellPartitionWindow(site, start, end),
  ]);
  if (spectrum.length === 0 && partitions.length === 0) return null;
  const nearestSpectrumTs = d3.least(Array.from(new Set(spectrum.map(d => +d.ts))), t => Math.abs(t - ts));
  const reading = d3.least(partitions.filter(d => d.values.some(v => v.rank === 1)), d => Math.abs(d.ts - ts));
  return {
    ts,
    spectrumTs: nearestSpectrumTs == null ? null : new Date(nearestSpectrumTs),
    // When that spectrum was measured (spectrumTs is NDBC's hourly slot).
    sampleTs: nearestSpectrumTs == null ? null : spectrumSampleTime(nearestSpectrumTs, reportTimes(partitions)),
    spectrum: spectrum.filter(d => +d.ts === nearestSpectrumTs),
    primary: reading?.values.find(v => v.rank === 1) ?? null,
    primaryTs: reading?.ts ?? null,
  };
}

// Mid-run buoy snapshots exported by db/export-lists.sql (run_buoy.csv): one
// row per spectrum bin, with the run's nearest NDBC report repeated on each.
// Returns a Map of run id -> snapshot shaped like fetchBuoySnapshot's (null
// when the export found no buoy data for that run). Runs missing from the
// map weren't exported yet; callers can fall back to fetchBuoySnapshot.
export async function runBuoySnapshots(file, runs) {
  const midpoints = new Map(runs.map(meta => [meta.id, runMidpoint(meta)]));
  const rows = await file.csv();
  const snapshots = new Map();
  for (const [dwid, group] of d3.group(rows, d => d.dwid)) {
    if (!midpoints.has(dwid)) continue;
    const first = group[0];
    const spectrumTs = first.spectrum_ts ? new Date(first.spectrum_ts) : null;
    const primaryTs = first.primary_ts ? new Date(first.primary_ts) : null;
    if (!spectrumTs && !primaryTs) {
      snapshots.set(dwid, null);
      continue;
    }
    snapshots.set(dwid, {
      ts: midpoints.get(dwid),
      spectrumTs,
      sampleTs: first.sample_ts ? new Date(first.sample_ts) : null,
      spectrum: spectrumTs
        ? group.map(d => ({ ts: spectrumTs, freq: +d.freq, energy: +d.energy, direction: +d.direction, r1: +d.r1 }))
        : [],
      primary: primaryTs
        ? parseSwellPartitionRow({
            ts: first.primary_ts,
            rank: 1,
            period: first.primary_period,
            direction: first.primary_direction,
            spread: '',
            height: first.primary_height,
            energy: first.primary_energy,
            surfline_kj: first.primary_surfline_kj,
          })
        : null,
      primaryTs,
    });
  }
  return snapshots;
}
