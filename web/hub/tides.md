---
theme: dashboard
title: Maui Tides
toc: false
---

<style>
  .tide-head { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: baseline; gap: 0 1em; }
  .tide-head h2 { margin: 0; }
  .tide-now { font-weight: 600; }
  .muted { color: var(--theme-foreground-muted); }
  .tide-region { margin: 1.2em 0 0.4em; }
  .tide-chart { position: relative; }
  .tide-handle {
    position: absolute; right: 0; transform: translateY(-50%);
    padding: 2px 8px; border-radius: 999px; cursor: ns-resize; touch-action: none; user-select: none;
    font: 600 12px var(--sans-serif); color: #fff; background: var(--theme-red, #ff725c);
  }
  .tide-handle.unset { opacity: 0.5; }
</style>

# Maui Tides

```js
import * as d3 from "npm:d3";
import * as fmt from "./components/formatters.js";
import * as hst from "./components/hst.js";
import {STATIONS, SPOTS, fetchExtremes, renderTideChart, nowSummary} from "./components/tides.js";
```

```js
const day = view(Inputs.date({label: "Day", value: hst.timeDay(new Date())}));
```

```js
// Inputs.date gives UTC midnight; we want that calendar day in Hawaii.
const start = day ? hst.midnight(day) : hst.timeDay(new Date());
const end = hst.timeDay.offset(start, 1);
const now = new Date();
const stations = [...new Set(SPOTS.map(s => s.station))];
// A station NOAA doesn't answer for (and that this browser has no kept
// copy of) is null: its cards say so and the rest still draw.
const extremes = Object.fromEntries(await Promise.all(
  stations.map(async s => [s, await fetchExtremes(s, start, end).catch(() => null)])
));
```

```js
// Each spot's "enough" level can be dragged by its handle; a level you
// set is remembered in this browser. Double-click the handle to reset.
const savedLevel = spot => { try { const v = localStorage.getItem(`tide-enough:${spot.name}`); return v == null ? null : +v; } catch { return null; } };
const saveLevel = (spot, v) => { try { v == null ? localStorage.removeItem(`tide-enough:${spot.name}`) : localStorage.setItem(`tide-enough:${spot.name}`, v); } catch {} };

const card = spot => {
  const ex = extremes[spot.station];
  if (!ex) return html`<div class="card">
    <div class="tide-head"><h2>${spot.name}</h2></div>
    <p class="muted">NOAA's tide predictions aren't answering right now. Reload to try again.</p>
  </div>`;
  let level = savedLevel(spot) ?? spot.enough;
  const head = html`<span class="tide-now"></span>`;
  const foot = html`<div class="muted"></div>`;
  const slot = html`<div></div>`;
  const handle = html`<div class="tide-handle" title="Drag to set your height; double-click to reset"></div>`;
  // The handle stays put across redraws so a drag keeps its pointer capture.
  const holder = html`<div class="tide-chart">${slot}${handle}</div>`;
  let svg = null;
  const draw = () => {
    const s = {...spot, enough: level};
    svg = renderTideChart(s, ex, {start, end, now, width: holder.clientWidth || 640});
    slot.replaceChildren(svg);
    head.textContent = now >= start && now < end ? `${fmt.clock(now)} ${nowSummary(s, ex, now)}` : "";
    foot.textContent = `${STATIONS[spot.station].name}${level == null ? "" : ` · enough at ${fmt.heightShort(level)}`}`;
    // A spot without a level still gets a handle, parked at 1′, to add one.
    handle.textContent = level == null ? "⇕ set" : `⇕ ${fmt.heightShort(level)}`;
    handle.classList.toggle("unset", level == null);
    handle.style.top = `${svg.scale("y").apply(level ?? 1)}px`;
  };
  const levelAt = clientY => {
    const y = svg.scale("y");
    const [lo, hi] = y.domain;
    const v = y.invert(clientY - svg.getBoundingClientRect().top);
    return Math.round(Math.min(hi, Math.max(lo, v)) * 10) / 10;
  };
  handle.onpointerdown = e => { handle.setPointerCapture(e.pointerId); e.preventDefault(); };
  handle.onpointermove = e => {
    if (!handle.hasPointerCapture(e.pointerId)) return;
    const v = levelAt(e.clientY);
    if (v !== level) { level = v; draw(); }
  };
  handle.onpointerup = e => { handle.releasePointerCapture(e.pointerId); if (level !== (savedLevel(spot) ?? spot.enough)) saveLevel(spot, level === spot.enough ? null : level); };
  handle.ondblclick = () => { level = spot.enough; saveLevel(spot, null); draw(); };
  new ResizeObserver(() => draw()).observe(holder);
  requestAnimationFrame(draw);
  return html`<div class="card">
    <div class="tide-head"><h2>${spot.name}</h2>${head}</div>
    ${holder}
    ${foot}
  </div>`;
};
// Two charts a row per region, one on narrow screens.
for (const [region, spots] of d3.group(SPOTS, s => s.region)) {
  display(html`<h2 class="tide-region">${region}</h2>`);
  display(html`<div class="grid grid-cols-2">${spots.map(card)}</div>`);
}
```

<p class="muted">NOAA CO-OPS predictions, ${fmt.heightLabel === "ft" ? "feet" : "meters"} above MLLW.</p>
