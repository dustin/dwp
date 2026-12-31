import * as Plot from 'npm:@observablehq/plot';
import * as d3 from 'npm:d3';
import * as hst from './hst.js';
import * as fmt from './formatters.js';
import { fetchJSON } from './net.js';

// NOAA CO-OPS stations. Kīhei and Lahaina are subordinates of Kahului,
// so NOAA only publishes their highs and lows; the curve between is
// NOAA's own half-cosine interpolation, used for all so they read the same.
export const STATIONS = {
  kahului: { id: '1615680', name: 'Kahului Harbor' },
  kihei: { id: 'TPT2797', name: 'Kīhei (Maʻalaea Bay)' },
  lahaina: { id: 'TPT2799', name: 'Lahaina' },
};

// `enough` is the height (ft above MLLW) a spot wants; null for no line.
// `region` groups spots on the tides page, in this order.
export const SPOTS = [
  { name: 'Kaipukaihina', region: 'Kīhei', station: 'kihei', enough: 1.5 },
  { name: 'Maʻalaea', region: 'Kīhei', station: 'kihei', enough: null },
  { name: 'Ukumehame', region: 'West Side', station: 'kihei', enough: 1.2 },
  { name: 'Guardrails', region: 'West Side', station: 'lahaina', enough: 1.0 },
  { name: 'Kaʻa', region: 'North Shore', station: 'kahului', enough: null },
];

// "Kaʻa" → "kaa", for URLs.
export const spotSlug = spot => spot.name.normalize('NFD').replace(/[^A-Za-z]/g, '').toLowerCase();

const ymd = d3.utcFormat('%Y%m%d');

// Highs and lows, as [{time, height, high}], for [start, end] padded a
// day either side so the curve has extremes beyond both edges.
export async function fetchExtremes(station, start, end) {
  const params = new URLSearchParams({
    product: 'predictions',
    station: STATIONS[station].id,
    begin_date: ymd(d3.utcDay.offset(start, -1)),
    end_date: ymd(d3.utcDay.offset(end, 1)),
    datum: 'MLLW',
    units: 'english',
    time_zone: 'gmt',
    interval: 'hilo',
    format: 'json',
    application: 'dwp',
  });
  // Predictions never change, so the last answer for the same days, kept in
  // this browser, stands in when NOAA is slow or down (8 s with nothing).
  // Without one, this rejects and the caller leaves its tide card out.
  const url = `https://api.tidesandcurrents.noaa.gov/api/prod/datagetter?${params}`;
  const key = `tides:${STATIONS[station].id}:${params.get('begin_date')}:${params.get('end_date')}`;
  let predictions;
  try {
    const json = await fetchJSON(url, { timeout: 8000 });
    if (!json?.predictions) throw new Error(json?.error?.message ?? 'no predictions');
    predictions = json.predictions;
    try {
      // Days already past are dropped, so the kept copies don't pile up.
      for (const k of Object.keys(localStorage))
        if (k.startsWith('tides:') && k.split(':')[3] < params.get('begin_date')) localStorage.removeItem(k);
      localStorage.setItem(key, JSON.stringify(predictions));
    } catch {}
  } catch (e) {
    try { predictions = JSON.parse(localStorage.getItem(key)); } catch {}
    if (!predictions) throw e;
  }
  return predictions.map(p => ({
    time: new Date(p.t.replace(' ', 'T') + 'Z'),
    height: +p.v,
    high: p.type === 'H',
  }));
}

// Height at time t, between the extremes on either side.
export function heightAt(extremes, t) {
  const i = d3.bisector(e => e.time).right(extremes, t);
  const a = extremes[i - 1], b = extremes[i];
  if (!a || !b) return null;
  const f = (t - a.time) / (b.time - a.time);
  return a.height + ((b.height - a.height) * (1 - Math.cos(Math.PI * f))) / 2;
}

// Times the curve crosses `level`, each tagged rising or falling.
export function crossings(extremes, level) {
  const out = [];
  for (let i = 1; i < extremes.length; i++) {
    const a = extremes[i - 1], b = extremes[i];
    if ((level - a.height) * (level - b.height) >= 0) continue;
    const f = Math.acos(1 - (2 * (level - a.height)) / (b.height - a.height)) / Math.PI;
    out.push({ time: new Date(+a.time + f * (b.time - a.time)), height: level, rising: b.height > a.height });
  }
  return out;
}

// Spans at or above `level`, clipped to [start, end].
export function enoughSpans(extremes, level, start, end) {
  const xs = crossings(extremes, level);
  const spans = [];
  let from = heightAt(extremes, start) >= level ? start : null;
  for (const x of xs) {
    if (x.rising) from = x.time;
    else if (from) { spans.push({ start: from, end: x.time }); from = null; }
  }
  if (from) spans.push({ start: from, end });
  return spans.filter(s => s.end > start && s.start < end)
    .map(s => ({ start: s.start < start ? start : s.start, end: s.end > end ? end : s.end }));
}

// Heights in the viewer's unit: 2.1′ in feet, 0.6 m in meters.
const ft = fmt.heightShort;
const dur = ms => `${Math.floor(ms / 36e5)}h${String(Math.round((ms % 36e5) / 6e4)).padStart(2, '0')}`;

export function renderTideChart(spot, extremes, { start, end, now, width }) {
  const curve = d3.utcMinute.every(10).range(start, +end + 1).map(time => ({ time, height: heightAt(extremes, time) }));
  const inDay = d => d.time >= start && d.time <= end;
  const ex = extremes.filter(inDay);
  const level = spot.enough;
  const xs = level == null ? [] : crossings(extremes, level).filter(inDay);
  const spans = level == null ? [] : enoughSpans(extremes, level, start, end);
  const showNow = now >= start && now <= end;
  const yMax = Math.max(3, d3.max(ex, d => d.height) + 0.6);

  return Plot.plot({
    width,
    height: 260,
    marginLeft: 36,
    marginTop: 24,
    x: { type: 'time', domain: [start, end], tickFormat: fmt.timeTick, ticks: hst.timeHour.every(width < 500 ? 6 : 3) },
    y: { domain: [Math.min(-0.3, d3.min(ex, d => d.height) - 0.4), yMax], ...fmt.heightScale, grid: true, tickFormat: d => (fmt.heightLabel === 'ft' ? `${d}′` : `${d}`) },
    marks: [
      Plot.areaY(curve, { x: 'time', y: 'height', fill: 'var(--theme-blue, #4269d0)', fillOpacity: 0.12 }),
      level == null ? null : Plot.areaY(curve, {
        x: 'time', y1: level, y2: d => Math.max(d.height, level),
        fill: 'var(--theme-blue, #4269d0)', fillOpacity: 0.4,
      }),
      Plot.line(curve, { x: 'time', y: 'height', stroke: 'var(--theme-blue, #4269d0)', strokeWidth: 2 }),
      level == null ? null : Plot.ruleY([level], { stroke: 'var(--theme-red, #ff725c)', strokeDasharray: '4,3' }),
      // Where "enough" starts and ends, with how long it lasts.
      Plot.dot(xs, { x: 'time', y: 'height', r: 3.5, fill: 'var(--theme-red, #ff725c)' }),
      // One label per span, under the line: "09:42–15:30" and its length,
      // kept inside the plot so the edges don't clip it.
      Plot.text(spans, {
        x: s => {
          const pad = (45 / Math.max(1, width - 56)) * (end - start);
          return new Date(Math.min(+end - pad, Math.max(+start + pad, (+s.start + +s.end) / 2)));
        },
        y: () => level,
        text: s => `${+s.start === +start ? '' : fmt.clock(s.start)}–${+s.end === +end ? '' : fmt.clock(s.end)}\n${dur(s.end - s.start)}`,
        lineAnchor: 'top', dy: 6, fill: 'var(--theme-red, #ff725c)', fontWeight: 600,
        stroke: 'var(--theme-background)', strokeWidth: 3, paintOrder: 'stroke',
      }),
      // Highs and lows.
      Plot.dot(ex, { x: 'time', y: 'height', r: 4, fill: d => (d.high ? 'var(--theme-blue, #4269d0)' : 'var(--theme-background)'), stroke: 'var(--theme-blue, #4269d0)', strokeWidth: 2 }),
      ...[true, false].map(high => Plot.text(ex.filter(d => d.high === high), {
        x: 'time', y: 'height', text: d => `${fmt.clock(d.time)} ${ft(d.height)}`,
        dy: high ? -12 : 14, fontWeight: 600, fill: 'currentColor', stroke: 'var(--theme-background)', strokeWidth: 3, paintOrder: 'stroke',
      })),
      showNow ? Plot.ruleX([now], { stroke: 'var(--theme-orange, #efb118)', strokeWidth: 2 }) : null,
      showNow ? Plot.dot([{ time: now, height: heightAt(extremes, now) }], { x: 'time', y: 'height', r: 5, fill: 'var(--theme-orange, #efb118)' }) : null,
    ],
  });
}

// "1.2′ rising, enough until 15:43" for the spot's header.
export function nowSummary(spot, extremes, now) {
  const h = heightAt(extremes, now);
  if (h == null) return '';
  const rising = heightAt(extremes, new Date(+now + 6e5)) > h;
  let s = `${ft(h)} ${rising ? 'rising ↑' : 'falling ↓'}`;
  if (spot.enough != null) {
    const next = crossings(extremes, spot.enough).find(x => x.time > now);
    if (next) s += h >= spot.enough ? `, enough until ${fmt.clock(next.time)}` : `, enough from ${fmt.clock(next.time)}`;
  }
  return s;
}

// Today's tide for one spot, as a card for the conditions pages: the
// spot's chart from HST midnight to midnight with now marked, linking to
// the tides page for the rest. `resize` is Framework's builtin (page code only).
export async function tideCardData(spotName, now = new Date()) {
  const spot = SPOTS.find(s => s.name === spotName);
  const start = hst.timeDay(now), end = hst.timeDay.offset(start, 1);
  const extremes = await fetchExtremes(spot.station, start, end).catch(() => null);
  return { spot, extremes, start, end, now };
}

export function tideCard({ spot, extremes, start, end, now }, { resize, html, href = 'tides.html' }) {
  if (!extremes?.length) {
    return html`<div class="card"><h2>Tide at ${spot.name}</h2><div class="muted">Tide predictions unavailable.</div></div>`;
  }
  const next = extremes.find(e => e.time > now);
  return html`<div class="card">
    <div style="display:flex;flex-wrap:wrap;justify-content:space-between;align-items:baseline;gap:0 1em">
      <h2>Tide at ${spot.name}</h2>
      <span style="font-weight:600">${fmt.clock(now)} ${nowSummary(spot, extremes, now)}</span>
    </div>
    ${resize(width => renderTideChart(spot, extremes, { start, end, now, width }))}
    <div class="muted">${next ? `Next ${next.high ? 'high' : 'low'} ${fmt.clock(next.time)} ${ft(next.height)} · ` : ''}${STATIONS[spot.station].name} predictions, ${fmt.heightLabel} above MLLW · <a href=${href}>all spots →</a></div>
  </div>`;
}
