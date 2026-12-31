// Display units (dwp #255): the viewer's own choice of how numbers read,
// never the rider's. Stored data stays knots, km/h, meters, °C, feet and
// Hawaii time; only what's shown converts. The rules and their cases are
// testcases/units.json, which the apps' Units run too.
//
// The choice lives in this browser, so anonymous visitors have one: a
// cookie for all of downwind.pro (the hub and every rider's site are
// separate origins, so localStorage alone wouldn't carry across), and
// localStorage as well, for local previews. Signed in, the person's own setting from dwp-api replaces it
// (sign-in.js), so all their devices agree. Pages read it once when they
// load; changing it reloads the page.
import * as hst from './hst.js';

export const CHOICES = {
  wind: ['kn', 'mph', 'kmh', 'ms'],
  speed: ['kmh', 'mph', 'kn'],
  distance: ['km', 'mi', 'nm'],
  temperature: ['c', 'f'],
  height: ['ft', 'm'],
  clock: ['24', '12'],
  date: ['iso', 'mdy', 'dmy'],
};
export const DEFAULTS = { wind: 'kn', speed: 'kmh', distance: 'km', temperature: 'c', height: 'ft', clock: '24', date: 'iso' };
export const WIND_PER_KN = { kn: 1, mph: 1.150779, kmh: 1.852, ms: 0.514444 };
export const SPEED_PER_KMH = { kmh: 1, mph: 0.621371, kn: 0.539957 };
export const DISTANCE_UNIT_M = { km: 1000, mi: 1609.344, nm: 1852 };
export const HEIGHT_PER_FT = { ft: 1, m: 0.3048 };
export const LABELS = {
  wind: { kn: 'kn', mph: 'mph', kmh: 'km/h', ms: 'm/s' },
  speed: { kmh: 'km/h', mph: 'mph', kn: 'kn' },
  distance: { km: 'km', mi: 'mi', nm: 'nm' },
  temperature: { c: '°C', f: '°F' },
  height: { ft: 'ft', m: 'm' },
};
// How each choice reads in the Units menu.
export const NAMES = {
  wind: { kn: 'knots', mph: 'mph', kmh: 'km/h', ms: 'm/s' },
  speed: { kmh: 'km/h', mph: 'mph', kn: 'knots' },
  distance: { km: 'kilometers', mi: 'miles', nm: 'nautical miles' },
  temperature: { c: '°C', f: '°F' },
  height: { ft: 'feet', m: 'meters' },
  clock: { 24: '24-hour (14:30)', 12: '12-hour (2:30 PM)' },
  date: { iso: '2026-12-31', mdy: '12/31/2026', dmy: '31/12/2026' },
};

const KEY = 'dwp-units';

// Only known choices survive, so a stale or hand-edited value reads as the
// default rather than breaking every number on the page.
export function clean(p) {
  const out = {};
  for (const [k, opts] of Object.entries(CHOICES)) {
    const v = p?.[k] == null ? undefined : String(p[k]);
    out[k] = opts.includes(v) ? v : DEFAULTS[k];
  }
  return out;
}

const SITE = 'downwind.pro';
const onSite = () => {
  const h = globalThis.location?.hostname ?? '';
  return h === SITE || h.endsWith(`.${SITE}`);
};

function readCookie() {
  const c = globalThis.document?.cookie ?? '';
  const m = c.match(new RegExp(`(?:^|;\\s*)${KEY}=([^;]*)`));
  return m ? decodeURIComponent(m[1]) : null;
}

function writeCookie(value) {
  if (!globalThis.document) return;
  const domain = onSite() ? `; domain=.${SITE}` : '';
  // Ten years: it's a preference, not a session.
  globalThis.document.cookie = `${KEY}=${encodeURIComponent(value)}; path=/; max-age=315360000; samesite=lax${domain}`;
}

export function load() {
  try {
    const raw = readCookie() ?? globalThis.localStorage?.getItem(KEY) ?? 'null';
    return clean(JSON.parse(raw));
  } catch {
    return clean(null);
  }
}

// Saves the choice in this browser. reload: pages read units once, so the
// page comes back in the new ones.
export function save(p, { reload = true } = {}) {
  const c = clean(p);
  const same = JSON.stringify(c) === JSON.stringify(prefs);
  const value = JSON.stringify(c);
  try { writeCookie(value); } catch { /* no cookies: localStorage below */ }
  try { globalThis.localStorage?.setItem(KEY, value); } catch { /* private mode: this page only */ }
  if (reload && !same) globalThis.location?.reload();
  return c;
}

export const isDefault = p => Object.entries(DEFAULTS).every(([k, v]) => clean(p)[k] === v);

const pad = s => (s < 10 ? '0' : '') + s;
const mss = totalSeconds => {
  const t = Math.round(totalSeconds);
  return `${Math.floor(t / 60)}:${pad(t % 60)}`;
};

// Everything that reads a number for one set of choices.
export function makeUnits(p) {
  const u = clean(p);
  const windOf = kn => kn * WIND_PER_KN[u.wind];
  const windPlaces = u.wind === 'ms' ? 1 : 0;
  const windNum = kn => windOf(kn).toFixed(windPlaces);
  const speedOf = kph => kph * SPEED_PER_KMH[u.speed];
  const unitM = DISTANCE_UNIT_M[u.distance];
  const distanceOf = m => m / unitM;
  const heightOf = ft => ft * HEIGHT_PER_FT[u.height];
  const tempOf = c => (u.temperature === 'f' ? c * 9 / 5 + 32 : c);
  const clockSpec = u.clock === '12' ? '%-I:%M %p' : '%H:%M';
  const clockSecondsSpec = u.clock === '12' ? '%-I:%M:%S %p' : '%H:%M:%S';
  const dateSpec = { iso: '%Y-%m-%d', mdy: '%m/%d/%Y', dmy: '%d/%m/%Y' }[u.date];
  // A day without the year, for ticks and short stamps.
  const dayMonthSpec = u.date === 'dmy' ? '%-d/%-m' : '%-m/%-d';
  const L = {
    wind: LABELS.wind[u.wind],
    speed: LABELS.speed[u.speed],
    distance: LABELS.distance[u.distance],
    temperature: LABELS.temperature[u.temperature],
    height: LABELS.height[u.height],
  };
  return {
    prefs: u,
    labels: L,
    distanceUnitM: unitM,
    // Plain converted numbers, for charts and tables whose heading carries the unit.
    windOf, speedOf, distanceOf, heightOf, tempOf,
    windNum,
    speedNum: kph => speedOf(kph).toFixed(1),
    // Minutes per distance unit (m:ss reads it): pace's number for charts.
    paceMinutes: kph => 60 * (unitM / 1000) / kph,
    // "18g24 kn 345°"; null without an average or gust.
    wind(avg, gust, dir) {
      if (avg == null || gust == null) return null;
      return `${windNum(avg)}g${windNum(gust)} ${L.wind}${dir == null ? '' : ` ${Math.round(dir) % 360}°`}`;
    },
    windValue: kn => `${windNum(kn)} ${L.wind}`,
    speed: kph => `${speedOf(kph).toFixed(1)} ${L.speed}`,
    distance(m) {
      if (u.distance === 'mi') {
        const ft = m / 0.3048;
        if (ft < 999.5) return `${ft.toFixed(0)} ft`;
      } else if (m < 999.5) {
        return `${m.toFixed(0)} m`;
      }
      return `${distanceOf(m).toFixed(2)} ${L.distance}`;
    },
    // A rough distance for a glance: "640 m", "1.2 km", "12 km" (feet and
    // miles with miles).
    distanceRough(m) {
      if (u.distance === 'mi') {
        const ft = m / 0.3048;
        if (ft < 995) return `${Math.round(ft / 10) * 10} ft`;
      } else if (m < 995) {
        return `${Math.round(m / 10) * 10} m`;
      }
      const v = distanceOf(m);
      return `${v.toFixed(v < 9.95 ? 1 : 0)} ${L.distance}`;
    },
    // A long distance with its unit and the given places: "1,234 km".
    distanceBig: (m, places = 1) => `${distanceOf(m).toLocaleString('en-US', { minimumFractionDigits: places, maximumFractionDigits: places })} ${L.distance}`,
    paceNoUnit: kph => mss(3600 * (unitM / 1000) / kph),
    pace: kph => `${mss(3600 * (unitM / 1000) / kph)}/${L.distance}`,
    temperature: c => `${tempOf(c).toFixed(1)} ${L.temperature}`,
    height: ft => `${heightOf(ft).toFixed(1)} ${L.height}`,
    clockSpec, clockSecondsSpec, dateSpec, dayMonthSpec,
    clock: t => hst.timeFormat(clockSpec)(t),
    date: t => hst.timeFormat(dateSpec)(t),
  };
}

export const prefs = load();
export const units = makeUnits(prefs);
export default units;
