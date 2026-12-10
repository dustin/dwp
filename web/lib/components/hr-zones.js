import * as Plot from 'npm:@observablehq/plot';
import * as d3 from 'npm:d3';
import {html} from 'npm:htl';
import * as fmt from './formatters.js';

// Heart rate zones on a run page: time in each zone and the heart rate
// line colored by zone. Five zones from a max heart rate (riders.csv
// max_hr: the rider's !maxhr, or worked out from their runs), as % of it:
// Z1 under 60%, Z2 60-70%, Z3 70-80%, Z4 80-90%, Z5 90% and up. The
// watch's "Color by zone" uses the same colors (apps/apple).

export const ZONE_COLORS = ['#8a8a8a', '#3b82f6', '#22c55e', '#f59e0b', '#ef4444'];
export const ZONE_NAMES = ['Zone 1 · easy', 'Zone 2 · aerobic', 'Zone 3 · tempo', 'Zone 4 · threshold', 'Zone 5 · max'];
const PCT = [0.6, 0.7, 0.8, 0.9];

// The lower edges of zones 2-5 in bpm.
export const zoneBounds = maxHr => PCT.map(p => Math.round(p * maxHr));

export const zoneOf = (hr, bounds) => d3.bisectRight(bounds, hr);

// Seconds in each zone. A reading holds until the next one, at most 10 s
// (a gap in the track isn't time in any zone); synthesized points have no
// heart rate.
export function timeInZones(points, bounds) {
  const secs = [0, 0, 0, 0, 0];
  for (let i = 0; i + 1 < points.length; i++) {
    const h = points[i].hr;
    if (h == null || points[i].synthetic) continue;
    secs[zoneOf(h, bounds)] += Math.max(0, Math.min(10, points[i + 1].tsi - points[i].tsi));
  }
  return secs;
}

const mmss = s => `${Math.floor(s / 60)}:${String(Math.round(s % 60)).padStart(2, '0')}`;

// The "Time in heart rate zones" card's contents.
export function zonesCard(points, maxHr, {source} = {}) {
  const bounds = zoneBounds(maxHr);
  const secs = timeInZones(points, bounds);
  const total = d3.sum(secs), most = d3.max(secs) || 1;
  if (!total) return html`<h2>Time in heart rate zones</h2><p class="muted">No heart rate in this run.</p>`;
  const edges = [`under ${bounds[0]}`, ...bounds.slice(0, 3).map((b, i) => `${b}–${bounds[i + 1] - 1}`), `${bounds[3]}+`];
  return html`<h2>Time in heart rate zones</h2>
    <div style="display: grid; grid-template-columns: max-content 1fr max-content; gap: 0.3rem 0.7rem; align-items: center; margin-top: 0.4rem; font-variant-numeric: tabular-nums">
      ${secs.map((s, i) => html.fragment`
        <span style="color: ${ZONE_COLORS[i]}" title="${edges[i]} bpm">${ZONE_NAMES[i]}</span>
        <div style="height: 14px; border-radius: 3px; width: ${100 * s / most}%; background: ${ZONE_COLORS[i]}"></div>
        <span>${mmss(s)} · ${Math.round(100 * s / total)}%</span>`)}
    </div>
    <div style="display: flex; height: 10px; border-radius: 3px; overflow: hidden; margin-top: 0.6rem">
      ${secs.map((s, i) => html`<div style="width: ${100 * s / total}%; background: ${ZONE_COLORS[i]}"></div>`)}
    </div>
    <p class="muted" style="margin-bottom: 0">Zones from a max heart rate of ${maxHr} bpm${source ? ` (${source})` : ''}: Z1 under 60%, Z2 60–70%, Z3 70–80%, Z4 80–90%, Z5 90% and up.</p>`;
}

// The heart rate over the run, the line colored by zone over faint zone bands.
export function zonesChart(points, maxHr, width) {
  const bounds = zoneBounds(maxHr);
  const pts = points.filter(d => d.hr != null && !d.synthetic);
  if (!pts.length) return html`<p class="muted">No heart rate in this run.</p>`;
  const lo = Math.max(0, Math.min(d3.min(pts, d => d.hr), bounds[0]) - 10);
  const hi = Math.max(d3.max(pts, d => d.hr), maxHr) + 3;
  const edges = [lo, ...bounds, hi];
  const bands = ZONE_COLORS.map((c, i) => ({y1: edges[i], y2: edges[i + 1], c})).filter(b => b.y2 > b.y1);
  const [x1, x2] = d3.extent(pts, d => d.ts);
  return Plot.plot({
    title: 'Heart rate by zone',
    width,
    height: 280,
    x: {tickFormat: fmt.clock, label: null},
    y: {domain: [lo, hi], label: 'bpm'},
    marks: [
      Plot.rectY(bands, {x1: () => x1, x2: () => x2, y1: 'y1', y2: 'y2', fill: d => d.c, fillOpacity: 0.12}),
      Plot.line(pts, {x: 'ts', y: 'hr', z: null, stroke: d => ZONE_COLORS[zoneOf(d.hr, bounds)], strokeWidth: 1.8}),
      Plot.tip(pts, Plot.pointerX({x: 'ts', y: 'hr', title: d => `${fmt.time(d.ts)}\n${fmt.hr(d.hr)} · ${ZONE_NAMES[zoneOf(d.hr, bounds)]}`})),
    ],
  });
}
