import * as Plot from 'npm:@observablehq/plot';
import * as d3 from 'npm:d3';
import {html} from 'npm:htl';
import * as fmt from './formatters.js';

// Heart rate zones on a run page: time in each zone and the heart rate
// line colored by zone. A run's zones are the ones its workout was
// recorded with (runs.csv hr_zones, from Apple Health) when the phone sent
// them, else five from a max heart rate (riders.csv max_hr: the rider's
// !maxhr, or worked out from their runs), as % of it: Z1 under 60%, Z2
// 60-70%, Z3 70-80%, Z4 80-90%, Z5 90% and up. The watch's "Color by
// zone" uses the same colors (apps/apple).

export const ZONE_COLORS = ['#8a8a8a', '#3b82f6', '#22c55e', '#f59e0b', '#ef4444'];
export const ZONE_NAMES = ['Zone 1 · easy', 'Zone 2 · aerobic', 'Zone 3 · tempo', 'Zone 4 · threshold', 'Zone 5 · max'];
const PCT = [0.6, 0.7, 0.8, 0.9];

// The lower edges of zones 2-5 in bpm.
export const zoneBounds = maxHr => PCT.map(p => Math.round(p * maxHr));

// The lower edges of zones 2 and up from a workout's zones (runs.csv
// hr_zones: JSON [{lower, upper, seconds}], lowest first), or null.
export function workoutBounds(json) {
  try {
    const zs = typeof json === 'string' ? JSON.parse(json) : null;
    const b = zs?.slice(1).map(z => z.lower).filter(v => v != null).map(Math.round);
    return b?.length >= 2 && b.length <= 4 ? b : null;
  } catch { return null; }
}

export const zoneOf = (hr, bounds) => d3.bisectRight(bounds, hr);

// Seconds in each zone. A reading holds until the next one, at most 10 s
// (a gap in the track isn't time in any zone); synthesized points have no
// heart rate.
export function timeInZones(points, bounds) {
  const secs = Array(bounds.length + 1).fill(0);
  for (let i = 0; i + 1 < points.length; i++) {
    const h = points[i].hr;
    if (h == null || points[i].synthetic) continue;
    secs[zoneOf(h, bounds)] += Math.max(0, Math.min(10, points[i + 1].tsi - points[i].tsi));
  }
  return secs;
}

const mmss = s => `${Math.floor(s / 60)}:${String(Math.round(s % 60)).padStart(2, '0')}`;

// The "Time in heart rate zones" card's contents, for zones with lower
// edges bounds (zone 2 up), and a note on where they came from.
export function zonesCard(points, bounds, note) {
  const secs = timeInZones(points, bounds);
  const total = d3.sum(secs), most = d3.max(secs) || 1;
  if (!total) return html`<h2>Time in heart rate zones</h2><p class="muted">No heart rate in this run.</p>`;
  const edges = [`under ${bounds[0]}`, ...bounds.slice(0, -1).map((b, i) => `${b}–${bounds[i + 1] - 1}`), `${bounds.at(-1)}+`];
  return html`<h2>Time in heart rate zones</h2>
    <div style="display: grid; grid-template-columns: max-content 1fr max-content; gap: 0.3rem 0.7rem; align-items: center; margin-top: 0.4rem; font-variant-numeric: tabular-nums">
      ${secs.map((s, i) => html.fragment`
        <span style="color: ${ZONE_COLORS[i]}">${ZONE_NAMES[i].replace(/ ·.*/, '')} <span class="muted">${edges[i]}</span></span>
        <div style="height: 14px; border-radius: 3px; width: ${100 * s / most}%; background: ${ZONE_COLORS[i]}"></div>
        <span>${mmss(s)} · ${Math.round(100 * s / total)}%</span>`)}
    </div>
    <div style="display: flex; height: 10px; border-radius: 3px; overflow: hidden; margin-top: 0.6rem">
      ${secs.map((s, i) => html`<div style="width: ${100 * s / total}%; background: ${ZONE_COLORS[i]}"></div>`)}
    </div>
    <p class="muted" style="margin-bottom: 0">${note}</p>`;
}

// The heart rate over the run, the line colored by zone over faint zone bands.
export function zonesChart(points, bounds, width) {
  const pts = points.filter(d => d.hr != null && !d.synthetic);
  if (!pts.length) return html`<p class="muted">No heart rate in this run.</p>`;
  const lo = Math.max(0, Math.min(d3.min(pts, d => d.hr), bounds[0]) - 10);
  const hi = Math.max(d3.max(pts, d => d.hr), bounds.at(-1) + 10) + 3;
  const edges = [lo, ...bounds, hi];
  const bands = edges.slice(1).map((y2, i) => ({y1: edges[i], y2, c: ZONE_COLORS[i]})).filter(b => b.y2 > b.y1);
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
      Plot.tip(pts, Plot.pointerX({x: 'ts', y: 'hr', title: d => `${fmt.time(d.ts)}\n${fmt.hr(d.hr)} · Zone ${zoneOf(d.hr, bounds) + 1}`})),
    ],
  });
}

// Seconds in each zone from a runs.csv hr_hist ("bpm:seconds ..."), or
// null when the run has no heart rate.
export function histZones(hist, bounds) {
  if (!hist) return null;
  const secs = Array(bounds.length + 1).fill(0);
  for (const pair of String(hist).split(' ')) {
    const [b, s] = pair.split(':').map(Number);
    if (s > 0) secs[zoneOf(b, bounds)] += s;
  }
  return d3.sum(secs) ? secs : null;
}

// Each run with heart rate as {run, i, secs, total, hard}: its seconds per
// zone (its own workout's zones, else maxHr's) and the share of it in the
// top two zones, oldest first.
export function runZones(runs, maxHr) {
  const fallback = maxHr ? zoneBounds(maxHr) : null;
  return runs
    .map(run => {
      const bounds = workoutBounds(run.hr_zones) ?? fallback;
      const secs = bounds && histZones(run.hr_hist, bounds);
      if (!secs) return null;
      // Zones counted from the top, so a workout with fewer than five
      // still puts its top two in 4 and 5.
      const five = [...Array(5 - secs.length).fill(0), ...secs];
      const total = d3.sum(five);
      return {run, secs: five, total, hard: (five[3] + five[4]) / total};
    })
    .filter(Boolean)
    .sort((a, b) => a.run.ts - b.run.ts)
    .map((d, i) => ({...d, i}));
}

const pct = v => `${Math.round(100 * v)}%`;
const runLabel = r => `${fmt.date(r.date)} ${r.start_beach ?? ''}${r.end_beach && r.end_beach !== r.start_beach ? ` → ${r.end_beach}` : ''}`;
const runHref = d => `/run.html?id=${d.run.id}`;

// Each run as a 100% bar of its zones in date order, zone 5 at the
// bottom, with a line at the share in zones 4-5 averaged over 7 runs, so
// it follows the top of the orange.
export function zoneMixChart(rz, width) {
  const cells = rz.flatMap(d => {
    let y = 0;
    return d.secs.map((s, z) => ({...d, z, s})).reverse()
      .map(c => ({...c, y1: y, y2: (y += 100 * c.s / d.total)}));
  });
  const trend = rz.map((d, k) => ({i: d.i + 0.5, y: 100 * d3.mean(rz.slice(Math.max(0, k - 6), k + 1), e => e.hard)}));
  // A tick at the first run of each month (or year, when there are many).
  const years = new Set(rz.map(d => fmt.date(d.run.date).slice(0, 4))).size;
  const key = d => fmt.date(d.run.date).slice(0, years > 2 ? 4 : 7);
  const ticks = rz.filter((d, k) => k === 0 || key(d) !== key(rz[k - 1]));
  const every = Math.ceil(ticks.length / Math.max(2, Math.floor(width / 70)));
  return Plot.plot({
    title: 'Zone mix per run',
    subtitle: 'Each run is one bar, in date order, zone 5 at the bottom. The line is the share in zones 4–5, averaged over 7 runs.',
    width,
    height: 300,
    x: {domain: [0, rz.length], ticks: ticks.filter((_, k) => k % every === 0).map(d => d.i), tickFormat: i => key(rz[Math.floor(i)]), label: null},
    y: {domain: [0, 100], label: '%', tickFormat: d => d},
    marks: [
      Plot.rect(cells, {
        x1: 'i', x2: d => d.i + (rz.length > 150 ? 1 : 0.85), y1: 'y1', y2: 'y2',
        fill: d => ZONE_COLORS[d.z], href: runHref, target: '_self',
        title: d => `${runLabel(d.run)}\n${d.secs.map((s, z) => `Zone ${z + 1}: ${pct(s / d.total)}`).join('\n')}`,
      }),
      Plot.line(trend, {x: 'i', y: 'y', stroke: 'var(--theme-foreground)', strokeWidth: 2, curve: 'monotone-x'}),
    ],
  });
}

// Share of each run in zones 4-5 against its average wind.
export function hardVsWindChart(rz, width, regionColor) {
  const pts = rz.filter(d => d.run.avg_wavg != null);
  return Plot.plot({
    title: 'Hard effort vs wind',
    subtitle: 'Share of each run in zones 4–5 against its average wind.',
    width,
    height: 300,
    grid: true,
    x: {...fmt.windScale, label: `Average wind (${fmt.windLabel})`},
    y: {domain: [0, 100], label: '% in zones 4–5'},
    color: regionColor ? {...regionColor, legend: true} : undefined,
    marks: [
      Plot.dot(pts, {
        x: d => d.run.avg_wavg, y: d => 100 * d.hard, r: 4,
        fill: regionColor ? d => d.run.region : ZONE_COLORS[4], fillOpacity: 0.7,
        href: runHref, target: '_self',
        title: d => `${runLabel(d.run)}\n${fmt.windWhole(d.run.avg_wavg)} · ${pct(d.hard)} in zones 4–5`,
      }),
      Plot.linearRegressionY(pts, {x: d => d.run.avg_wavg, y: d => 100 * d.hard, stroke: 'var(--theme-foreground-muted)'}),
    ],
  });
}
