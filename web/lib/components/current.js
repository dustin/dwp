// Ocean current with or against a run (dwp #238-#241), from PacIOOS's
// current model (db/current-ingest). A run's current.csv has one row per
// moving minute: along_kn is the part along the direction of travel (+
// with the run, - against), cross_kn the size of the part across it, hind
// whether it came from the settled hindcast (else the forecast, which the
// hindcast replaces within a few days). current_forecast has the same
// numbers along each route's heading, per 3-hourly model step.

import * as Plot from 'npm:@observablehq/plot';
import * as d3 from 'npm:d3';
import {html} from 'npm:htl';
import * as fmt from './formatters.js';

// Mean along-track current under this either way is slack. Matches
// SLACK_KN in db/current-ingest, which labels run_current.
export const SLACK_KN = 0.2;
const WITH = '#1a8a3a';
const AGAINST = '#c0392b';
const SLACK = '#9aa0a6';

export const labelOf = along => along >= SLACK_KN ? 'with' : along <= -SLACK_KN ? 'against' : 'slack';
export const colorOf = along => ({with: WITH, against: AGAINST, slack: SLACK})[labelOf(along)];

// A run's current.csv rows -> {label, along, cross, minutes, final}, or
// null with no rows (a run away from Kīhei and the north shore).
export function currentSummary(rows) {
  if (!rows?.length) return null;
  const along = d3.mean(rows, d => d.along_kn);
  return {label: labelOf(along), along, cross: d3.mean(rows, d => d.cross_kn),
          minutes: rows.length, final: rows.every(d => d.hind)};
}

export const kn = v => `${Math.abs(v).toFixed(1)} kn`;
// +0.3, −0.2, 0.0 (no minus zero).
export const signed = v => Math.abs(v) < 0.05 ? '0.0' : `${v > 0 ? '+' : '−'}${Math.abs(v).toFixed(1)}`;

// The At a Glance tile.
export function currentTile(s) {
  if (!s) return '';
  const big = s.label === 'slack' ? 'Slack' : `${s.label === 'with' ? 'With' : 'Against'} ${kn(s.along)}`;
  const along = s.label === 'slack' ? `${signed(s.along)} kn along · ` : '';
  return html`<div class="card">
    <h2>Current</h2>
    <span class="big" style="color: ${colorOf(s.along)}">${big}</span>
    <div class="muted">${along}${kn(s.cross)} across · modeled a few km offshore${s.final ? '' : html` · <i>forecast, firms up in a few days</i>`}</div>
  </div>`;
}

// The line along the run under the wind chart: each moving minute's
// along-track current, from the run's start to its end, with a gap where it
// stopped. The band is slack.
export function currentChart(rows, {start, end, width}) {
  const lim = Math.max(0.6, Math.ceil(d3.max(rows, d => Math.abs(d.along_kn)) * 5) / 5);
  // Break the line where minutes are missing (stops, falls).
  const pts = rows.flatMap((d, i) => i && d.ts - rows[i - 1].ts > 2.5 * 60e3 ? [{ts: d.ts, along_kn: NaN}, d] : [d]);
  return Plot.plot({
    title: 'Current along the run',
    width, height: 180, marginLeft: 44,
    x: {type: 'time', domain: [start, end], tickFormat: fmt.clock, label: null},
    y: {domain: [-lim, lim], label: '↓ against · with ↑', tickFormat: v => `${v > 0 ? '+' : ''}${v.toFixed(1)}`},
    marks: [
      Plot.rectY([0], {x1: start, x2: end, y1: -SLACK_KN, y2: SLACK_KN, fill: 'var(--theme-foreground-faintest)'}),
      Plot.ruleY([0], {stroke: 'var(--theme-foreground-muted)'}),
      Plot.lineY(pts, {x: 'ts', y: 'along_kn', stroke: '#3166c0', strokeWidth: 2, curve: 'monotone-x'}),
      Plot.tip(rows, Plot.pointerX({x: 'ts', y: 'along_kn',
        title: d => `${fmt.time(d.ts)}: ${labelOf(d.along_kn)}, ${signed(d.along_kn)} kn along, ${kn(d.cross_kn)} across`})),
    ],
  });
}
