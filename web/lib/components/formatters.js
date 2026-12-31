import * as d3 from 'npm:d3';
import * as hst from './hst.js';
import { units } from './units.js';
const rtf = new Intl.RelativeTimeFormat('en', { numeric: 'always' });
const rtUnits = [['year', 31536e6], ['month', 2628e6], ['day', 864e5], ['hour', 36e5], ['minute', 6e4], ['second', 1e3]];

// "3 days ago", "in 2 hours": the largest whole unit, like luxon's toRelative().
export const relativeTime = d => {
  const ms = new Date(d) - Date.now();
  const [unit, size] = rtUnits.find(([, size]) => Math.abs(ms) >= size) ?? rtUnits.at(-1);
  return rtf.format(Math.round(ms / size), unit);
};

// The viewer's clock and date (units.js, dwp #255): 24-hour and ISO dates
// unless they picked otherwise. (The browser's locale isn't a usable
// signal: US English reports 12-hour whatever the person actually prefers.)
const { clockSpec, clockSecondsSpec, dateSpec, dayMonthSpec } = units;

export const date = hst.timeFormat(dateSpec);
export const time = hst.timeFormat(clockSecondsSpec);
export const timestamp = hst.timeFormat(`${dateSpec} ${clockSecondsSpec}`);
// To the minute: 14:30, 2026-10-02 14:30, 10/2 14:30.
export const clock = hst.timeFormat(clockSpec);
export const minuteStamp = hst.timeFormat(`${dateSpec} ${clockSpec}`);
export const shortStamp = hst.timeFormat(`${dayMonthSpec} ${clockSpec}`);
// A day without the year: 10/2.
export const dayMonth = hst.timeFormat(dayMonthSpec);
export const comma = d3.format(',');

// Time-axis ticks in the viewer's clock: the time of day, or the date at
// midnight (where Plot's default would show "12 AM").
export const timeTick = d => (hst.timeDay(d) < d ? clock(d) : dayMonth(d));

export function timeDiff(start, end) {
  const diffMs = end - start;
  const days = Math.floor(diffMs / (1000 * 60 * 60 * 24));
  const hours = Math.floor((diffMs % (1000 * 60 * 60 * 24)) / (1000 * 60 * 60));
  const minutes = Math.floor((diffMs % (1000 * 60 * 60)) / (1000 * 60));
  const seconds = Math.floor((diffMs % (1000 * 60)) / 1000);

  if (days > 0) return `${days}d ${hours}h`;
  if (hours > 0) return `${hours}h ${minutes}m`;
  if (minutes > 0) return `${minutes}m ${seconds}s`;
  return `${minutes}m ${seconds}s`;
}

export function seconds(totalSeconds) {
  // Round first, so 479.6 shows as 8m, not 7m 60s.
  totalSeconds = Math.round(totalSeconds);
  const hours = Math.floor(totalSeconds / 3600);
  const minutes = Math.floor((totalSeconds % 3600) / 60);
  const seconds = totalSeconds % 60;

  return [
    hours > 0 ? `${hours}h` : null,
    minutes > 0 ? `${minutes}m` : null,
    seconds > 0 ? `${seconds}s` : null,
  ]
    .filter(Boolean)
    .join(' ');
}

// A long stretch of time as decimal hours, e.g. 497.9 h.
export const hours = sec => `${d3.format(",.1f")(sec / 3600)} h`;

// A decimal minute as m:ss. Round to the nearest second first, as seconds()
// above does: a kilometer that took 129 s is 2.15 minutes, and 129/60 is
// slightly under 2.15 in binary, so flooring it read 2:08 for a 2:09
// kilometer.
export function minutes(x) {
  const total = Math.round(60 * x);
  const m = Math.floor(total / 60);
  const s = total % 60;
  return m + ':' + (s < 10 ? '0' : '') + s;
}

export function mmYYYY(ts) {
  const d = new Date(ts);
  return d.toLocaleString('default', { month: 'short', year: 'numeric', timeZone: hst.TZ });
}

// How long a kilometer takes at this speed, as m:ss, whatever the units:
// Best km stays a kilometer (dwp #255), and the label says so.
export function kmTime(kph) {
  return minutes(60 / kph);
}

// How long one of the viewer's distance units takes at this speed, as m:ss.
// Bare where the label already says the unit; pace() carries it ("/km").
export const paceNoUnit = kph => units.paceNoUnit(kph);
export const pace = kph => units.pace(kph);

// A speed to one decimal in the viewer's unit (km/h unless they picked
// otherwise), the same as the apps and the live views.
export const speedNoUnit = kph => units.speedNum(kph);
export const speed = kph => units.speed(kph);
export const speedLabel = units.labels.speed;

export function hr(hr) {
  if (!hr) {
    return 'unknown bpm';
  }
  return hr.toFixed(0) + ' bpm';
}

// A distance in meters, in the viewer's unit: 850 m, 9.80 km.
export const distanceM = m => units.distance(m);
// A long distance from km: "1,234.5 km", in the viewer's unit.
export const distanceKm = (km, places = 1) => units.distanceBig(km * 1000, places);
export const distanceLabel = units.labels.distance;
export const temperature = c => units.temperature(c);
export const height = ft => units.height(ft);
export const heightLabel = units.labels.height;
// A height for tight spots: 2.1′ in feet, 0.6 m in meters.
export const heightShort = ft => (units.labels.height === 'ft' ? `${ft.toFixed(1)}′` : units.height(ft));
export const windValue = kn => units.windValue(kn);
export const windNum = kn => units.windNum(kn);
export const windLabel = units.labels.wind;

// Plain converted numbers, and Plot scale options that convert a chart's
// stored values (km/h, knots, ft) to the viewer's units:
//   y: {...fmt.speedScale, grid: true}
// Any domain given beside them is in the viewer's units.
export const { speedOf, windOf, distanceOf, heightOf, tempOf } = units;
export const speedScale = { transform: units.speedOf, label: units.labels.speed };
export const windScale = { transform: units.windOf, label: units.labels.wind };
export const heightScale = { transform: units.heightOf, label: units.labels.height };
// A wind axis given in knots: its domain, and about `ticks` nice ticks
// from 0, in the viewer's unit. Other options pass through.
export function windY({ domain, ticks = 4, ...rest }) {
  const [lo, hi] = domain.map(units.windOf);
  return { ...rest, transform: units.windOf, domain: [lo, hi], ticks: d3.ticks(0, hi, ticks).filter(t => t <= hi) };
}
// Short distances stored in meters: feet when the viewer uses miles.
const shortOf = units.prefs.distance === 'mi' ? m => m / 0.3048 : m => m;
export const shortScale = { transform: shortOf, label: units.prefs.distance === 'mi' ? 'feet' : 'meters' };
export { shortOf };
// A whole-number speed or wind for prose: "over 11 km/h".
export const speedWhole = kph => `${Math.round(units.speedOf(kph))} ${units.labels.speed}`;
export const windWhole = kn => `${Math.round(units.windOf(kn))} ${units.labels.wind}`;
// The viewer's distance unit in meters (1000 for km): splits use it.
export const distanceUnitM = units.distanceUnitM;

export function nullPoint0(x) {
  return x ? x.toFixed(0) : '?';
}

export function wind(a, g, d) {
  if (!a || !g) {
    return 'unknown';
  }
  return `${units.windNum(a)}g${units.windNum(g)} ${units.labels.wind}` + (d ? ' @' + d + '°' : '');
}

// The same, short enough for a readout that already carries a few numbers:
// "18g24 kn 345°". Null when there's no average or gust to report, so a
// caller can leave the whole slot out rather than print "unknown" inline.
export function windShort(a, g, d) {
  if (a == null || g == null) {
    return null;
  }
  // Rounded, then wrapped: 359.7° reads 0°, not 360°.
  return units.wind(a, g, d);
}
