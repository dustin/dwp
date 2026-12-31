// The route current forecast card on the Kīhei and Maliko pages (dwp
// #241), from current_forecast (see current.js). Apart from current.js so
// the run page doesn't load the wind forecast's config.

import * as Plot from 'npm:@observablehq/plot';
import * as d3 from 'npm:d3';
import {html} from 'npm:htl';
import * as fmt from './formatters.js';
import {hstDay, sunTimes} from './forecast.js';
import {SLACK_KN, labelOf, colorOf, kn, signed} from './current.js';

const HOUR = 3600e3;
// Where each page's route is, for its daylight hours.
const SPOTS = {kihei: [20.785, -156.466], maliko: [20.933, -156.357]};

// The forecast card on the Kīhei and Maliko pages: today's and tomorrow's
// daylight model steps along the route, as bars above (with) or below
// (against) zero.
export function currentForecastCard(site, rows, {name, resize, now = new Date()}) {
  const days = [hstDay(now), hstDay(+now + 24 * HOUR)];
  const shown = days.flatMap(day => {
    const {rise, set} = sunTimes(day, SPOTS[site]);
    return rows.filter(d => d.ts >= +rise - HOUR && d.ts <= +set + HOUR);
  });
  if (!shown.length) return '';
  const lim = Math.max(0.6, Math.ceil(d3.max(shown, d => Math.abs(d.along_kn)) * 5) / 5);
  const label = d => `${hstDay(d.ts) === days[0] ? 'Today' : 'Tomorrow'} ${fmt.clock(d.ts)}`;
  // Bars at 0, 1, 2, ...: the steps are 3 hours apart but nights are left out.
  const steps = shown.map((d, i) => ({...d, i}));
  const tick = i => i === 0 || hstDay(shown[i].ts) !== hstDay(shown[i - 1].ts) ? label(shown[i]) : fmt.clock(shown[i].ts);
  return html`<div class="card fc-card">
    <h2>${name} <span class="muted" style="font-weight: normal">today and tomorrow, daylight</span></h2>
    ${resize(width => Plot.plot({
      width, height: 170, marginLeft: 44, marginBottom: 30,
      x: {domain: [-0.6, shown.length - 0.4], ticks: d3.range(shown.length), tickFormat: tick, label: null},
      y: {domain: [-lim, lim], label: '↓ against · with ↑', tickFormat: v => `${v > 0 ? '+' : ''}${v.toFixed(1)}`},
      marks: [
        Plot.ruleY([-SLACK_KN, SLACK_KN], {stroke: 'var(--theme-foreground-faint)', strokeDasharray: '2,3'}),
        Plot.rectY(steps, {x1: d => d.i - 0.35, x2: d => d.i + 0.35, y1: 0, y2: d => Math.abs(d.along_kn) < 0.02 ? Math.sign(d.along_kn || 1) * 0.02 : d.along_kn, fill: d => colorOf(d.along_kn), rx: 3}),
        Plot.ruleY([0], {stroke: 'var(--theme-foreground-muted)'}),
        Plot.text(steps, {x: 'i', y: d => d.along_kn + (d.along_kn >= 0 ? 1 : -1) * lim * 0.14, text: d => signed(d.along_kn), fontSize: 11}),
        Plot.tip(steps, Plot.pointerX({x: 'i', y: 'along_kn',
          title: d => `${label(d)}: ${labelOf(d.along_kn)}, ${signed(d.along_kn)} kn along the run, ${kn(d.cross_kn)} across`})),
      ],
    }))}
    <div class="muted" style="font-size: 0.85em">Model current a few km offshore, in knots along the run's direction: up is with you, down is against you, between the dotted lines is slack (under ${SLACK_KN} kn). Every 3 hours.</div>
  </div>`;
}
