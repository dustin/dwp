// North shore swell forecast from the PacIOOS Hawaiʻi wave model, as
// live/swell-forecast keeps it in live/swell.json (polled on aws1): the
// next ~6 days, hourly, off Pauwela, and headsUp (null, or {from, to,
// through, peak, pulses, text, short}) when something is `big` ft or more.
// Heights are open-water significant height in ft, periods s, directions
// degrees from. Each other buoy's forecast is in live/swell-buoys.json
// ({updated, buoys: {site: {point, model, hours}}}): no heads-up, no "big".

import * as d3 from 'npm:d3';
import * as Plot from 'npm:@observablehq/plot';
import {html} from 'npm:htl';
import * as hst from './hst.js';
import * as fmt from './formatters.js';
import {fetchJSON, LIVE_MS} from './net.js';

const DATAHOST = 'd2qwe1xndvncw9.cloudfront.net';
// Older than this, the forecast is too stale to show.
const STALE = 2 * 86400e3;

// The forecast from now on, or null when it's missing, unreadable, stale or
// doesn't come within a few seconds: no heads-up and no forecast card.
// site: a buoy's forecast instead (Pauwela's is the north shore's).
export async function fetchSwellForecast(now = new Date(), {site} = {}) {
  try {
    const buoy = site && site !== 'pauwela';
    let doc = await fetchJSON(`https://${DATAHOST}/live/${buoy ? 'swell-buoys' : 'swell'}.json`, {cache: 'no-cache', timeout: LIVE_MS});
    if (buoy) doc = {...doc.buoys[site], updated: doc.updated, big: null, headsUp: null};
    const updated = new Date(doc.updated);
    if (now - updated > STALE) return null;
    const hours = doc.hours.map(h => ({...h, t: new Date(h.t)})).filter(h => h.t >= +now - 3600e3);
    if (!hours.length) return null;
    const headsUp = doc.headsUp && new Date(doc.headsUp.to) > now ? doc.headsUp : null;
    return {...doc, updated, hours, headsUp};
  } catch {
    return null;
  }
}

const STYLE = html`<style>
  .swell-up { --su: #e8743b; max-width: 1100px; margin: 0.75rem 0 1rem; padding: 0.75rem 1rem;
    border-left: 6px solid var(--su); border-radius: 6px; background: color-mix(in srgb, var(--su) 12%, transparent); }
  .swell-up .su-title { font-size: 1.2rem; font-weight: 700; color: color-mix(in srgb, var(--su) 75%, var(--theme-foreground)); }
  .swell-up .su-text { margin-top: 0.3rem; }
  .swell-up-line { --su: #e8743b; display: table; font-weight: 600; padding: 0.3rem 0.75rem; margin: 0.25rem 0.5rem 0.5rem 0;
    border-left: 4px solid var(--su); border-radius: 4px; background: color-mix(in srgb, var(--su) 12%, transparent); }
  .swell-days { border-collapse: collapse; width: 100%; max-width: none; font-variant-numeric: tabular-nums; margin-top: 0.5rem; }
  .swell-days th, .swell-days td { padding: 0.2rem 0.3rem; text-align: center; border-bottom: 1px solid var(--theme-foreground-faintest); }
  .swell-days th { color: var(--theme-foreground-muted); font-weight: 500; }
  .swell-days th.rowhead { text-align: left; }
  .swell-days td.sbig { background: color-mix(in srgb, #e8743b 22%, transparent); font-weight: 700; }
  .swell-days .arr { display: inline-block; }
</style>`;

// The heads-up banner for the top of the Maliko page, or nothing.
export function swellHeadsUp(fc) {
  if (!fc?.headsUp) return document.createDocumentFragment();
  return html`${STYLE}<div class="swell-up">
    <div class="su-title">🌊 Heads-up: big swell on the north shore</div>
    <div class="su-text">${fc.headsUp.text} <a href="#swell-forecast">Forecast ↓</a></div>
  </div>`;
}

// One short line for the hub, linking to the Maliko page's forecast.
export function swellHeadsUpLine(fc) {
  if (!fc?.headsUp) return document.createDocumentFragment();
  return html`${STYLE}<div><span class="swell-up-line"><a href="maliko.html#swell-forecast">🌊 ${fc.headsUp.short}</a></span></div>`;
}

// Each Hawaiʻi day's biggest daylight hour (06:00–18:00).
function byDay(hours) {
  const days = d3.rollups(hours.filter(h => {
    const hr = hst.timeHour.count(hst.timeDay.floor(h.t), h.t);
    return hr >= 6 && hr <= 18;
  }), v => d3.greatest(v, h => h.hs), h => +hst.timeDay.floor(h.t));
  return days.map(([day, h]) => ({day: new Date(day), ...h}));
}

const dirName = d => ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"][Math.round(d / 22.5) % 16];

// The chart and the day table. big (ft) is null for the buoys away from the
// north shore: no dashed line, no highlighted days.
export function swellForecastCard(fc, {resize, title = "North shore swell forecast"}) {
  if (!fc) return html`<div class="card"><h2>${title}</h2><div class="muted">No current forecast.</div></div>`;
  const {hours} = fc;
  const big = fc.big ?? null;
  const place = fc.point?.name ?? "off Pauwela";
  const model = fc.model ?? "PacIOOS WaveWatch III Hawaiʻi";
  const peak = d3.greatest(hours, h => h.hs);
  const labels = hours.filter(h => hst.timeHour.count(hst.timeDay.floor(h.t), h.t) % 12 === 0);
  const pulses = (fc.headsUp?.pulses ?? []).map(p => ({...p, t: new Date(p.t)}));
  const days = byDay(hours);
  return html`${STYLE}<div class="card">
    <h2>${title} <span class="muted" style="font-weight: normal">next ${Math.round((hours.at(-1).t - hours[0].t) / 86400e3)} days</span></h2>
    ${resize(width => Plot.plot({
      width, height: 220, marginLeft: 36, marginRight: 12, marginBottom: 24,
      x: {type: "time", ticks: hst.timeDay, tickFormat: d => `${hst.timeFormat("%a")(d)} ${fmt.dayMonth(d)}`, label: null},
      y: {...fmt.heightScale, grid: true, domain: [0, fmt.heightOf(Math.max((big ?? 0) + 3, Math.ceil(peak.hs / 3) * 3 + 1))]},
      marks: [
        // Plot takes null for no mark, not false.
        big != null ? Plot.ruleY([big], {stroke: "#e8743b", strokeDasharray: "5 4"}) : null,
        big != null ? Plot.text([big], {x: hours.at(-1).t, y: d => d, text: () => "big", dy: -7, textAnchor: "end", fill: "#e8743b"}) : null,
        Plot.ruleX(pulses, {x: "t", stroke: "#e8743b", strokeOpacity: 0.5}),
        Plot.text(pulses, {x: "t", y: 0, text: p => `${Math.round(p.tp)} s pulse`, dy: -6, dx: 4, textAnchor: "start", fill: "#e8743b"}),
        Plot.lineY(hours, {x: "t", y: "hs", stroke: "var(--theme-foreground-focus)", strokeWidth: 2.5, curve: "basis"}),
        Plot.text(labels, {x: "t", y: "hs", text: h => `${Math.round(h.tp)}s`, dy: -9, fontSize: 10, fill: "var(--theme-foreground-muted)"}),
        Plot.dot([peak], {x: "t", y: "hs", r: 4, fill: "#e8743b"}),
        Plot.tip(hours, Plot.pointerX({x: "t", y: "hs", title: h => `${fmt.minuteStamp(h.t)}  ${fmt.height(h.hs)} @ ${Math.round(h.tp)} s from ${Math.round(h.dp)}° ${dirName(h.dp)}`
          + (h.sh != null ? `\nswell ${fmt.height(h.sh)} @ ${Math.round(h.sp)} s from ${Math.round(h.sd)}°` : "")
          + (h.wh != null ? `\nwind sea ${fmt.height(h.wh)}` : "")})),
      ],
    }))}
    <table class="swell-days">
      <tr><th></th>${days.map(d => html`<th>${hst.timeFormat("%a")(d.day)}<br>${fmt.dayMonth(d.day)}</th>`)}</tr>
      <tr><th class="rowhead">Height</th>${days.map(d => html`<td class=${big != null && d.hs >= big ? "sbig" : ""}>${Math.round(fmt.heightOf(d.hs))} ${fmt.heightLabel}</td>`)}</tr>
      <tr><th class="rowhead">Period</th>${days.map(d => html`<td>${Math.round(d.tp)} s</td>`)}</tr>
      <tr><th class="rowhead">From</th>${days.map(d => html`<td><span class="arr" style="transform: rotate(${d.dp + 180}deg)">↑</span> ${Math.round(d.dp)}°</td>`)}</tr>
    </table>
    <div class="muted" style="font-size: 0.85em; margin-top: 0.4rem">Open-water significant height ${place} from the ${model.replace("WaveWatch III ", "")} wave model, fetched ${fmt.minuteStamp(fc.updated)}. Periods labeled every 12 hours. The table is each day's biggest hour between 06:00 and 18:00.${big != null ? ` Dashed line: ${Math.round(fmt.heightOf(big))} ${fmt.heightLabel}, "big".` : ""}</div>
  </div>`;
}
