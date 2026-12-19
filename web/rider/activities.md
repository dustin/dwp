---
theme: dashboard
title: downwind activities
toc: false
---

```js
// A rider with no runs yet, or a name that isn't a rider, gets its own page.
import {riderGate} from "./components/empty-rider.js";
const gated = await riderGate();
```

# Activities

```js
// Every outing broken down by activity (dwp #120), the way foils.html
// and boards.html break the downwinds down by gear.
import * as fmt from "./components/formatters.js";
import * as hst from "./components/hst.js";
import {fetchMeta, fetchActivities, riderFile} from "./components/data.js";
import {activityColor} from "./components/scope.js";

const allRuns = await fetchMeta(() => riderFile('runs.csv'), {all: true});
const activityList = await fetchActivities();
const activityNames = new Map(activityList.map(a => [a.slug, a.name]));
const activityName = s => activityNames.get(s) || s || "Unknown";
const takesFoil = s => activityList.find(a => a.slug === s)?.kinds.includes("foil") ?? true;
```

```js
// Downwinds only, offered when it would change something: some runs are
// downwinds and some aren't.
function downwindSwitch() {
  const form = htl.html`<form class="scope-picker"><label class="scope-dw"><input type="checkbox"> Downwinds only</label></form>`;
  const box = form.querySelector("input");
  form.value = false;
  box.onchange = () => { form.value = box.checked; form.dispatchEvent(new Event("input", {bubbles: true})); };
  return form;
}
const offerSwitch = allRuns.some(d => d.downwind === false) && allRuns.some(d => d.downwind !== false);
const downwindOnly = offerSwitch ? view(downwindSwitch()) : false;
```

```js
const runs = downwindOnly ? allRuns.filter(d => d.downwind !== false) : allRuns;
const first = d3.min(runs, d => d.ts), last = d3.max(runs, d => d.ts);
const top = (rows, f, n = 2) => d3.rollups(rows.filter(f), v => v.length, f)
  .sort((a, b) => d3.descending(a[1], b[1])).slice(0, n).map(([k]) => k);
const acts = d3.groups(runs, d => d.activity)
  .map(([slug, rows]) => ({
    slug, rows,
    name: activityName(slug),
    color: activityColor(slug),
    outings: rows.length,
    downwinds: rows.filter(d => d.downwind !== false).length,
    hours: d3.sum(rows, d => d.duration_sec) / 3600,
    km: d3.sum(rows, d => d.distance_km),
    last: d3.max(rows, d => d.ts),
    longest: d3.max(rows, d => d.distance_km),
    best1k: d3.max(rows, d => d.max_speed_1k),
    boards: top(rows, d => d.board),
    foils: takesFoil(slug) ? top(rows, d => d.foil) : [],
    regions: top(rows, d => d.region),
  }))
  .sort((a, b) => d3.descending(a.outings, b.outings));
const color = {domain: acts.map(a => a.name), range: acts.map(a => a.color)};
const nameOf = new Map(acts.map(a => [a.slug, a.name]));

function splitBar(f) {
  return htl.html`<div class="region-bar">${acts.filter(a => f(a) > 0).map(a =>
    htl.html`<span title=${`${a.name}: ${(100 * f(a) / d3.sum(acts, f)).toFixed(0)}%`} style=${`flex: ${f(a)}; background: ${a.color}`}></span>`)}</div>`;
}

function activityCard(a) {
  const href = `./?activity=${encodeURIComponent(a.slug)}${downwindOnly ? "" : "&downwind=0"}`;
  const row = (k, v) => v == null || v === "" ? "" : htl.html`<div class="act-row"><span>${k}</span><span title=${v}>${v}</span></div>`;
  return htl.html`<a class="card act-card" style=${`--c: ${a.color}`} href=${href}>
    <div class="act-head"><h2>${a.name}</h2><span class="act-arrow">→</span></div>
    <div class="muted">${fmt.comma(a.outings)} outing${a.outings === 1 ? "" : "s"}${
      a.downwinds && a.downwinds !== a.outings ? ` · ${fmt.comma(a.downwinds)} downwinds` : ""}</div>
    <div class="act-nums">
      <div>${fmt.comma(Math.round(a.hours))} h<small>on water</small></div>
      <div>${fmt.comma(Math.round(a.km))} km<small>distance</small></div>
    </div>
    <div class="act-kv">
      ${row("Last", fmt.relativeTime(a.last))}
      ${row("Longest", `${a.longest.toFixed(1)} km`)}
      ${row("Best 1 km", a.best1k ? `${a.best1k.toFixed(1)} kph` : null)}
      ${row("Board", a.boards.join(", "))}
      ${row("Foil", a.foils.join(", "))}
      ${row("Where", a.regions.join(", "))}
    </div>
  </a>`;
}
```

<div class="muted act-span">${fmt.comma(runs.length)} ${downwindOnly ? "downwinds" : "outings"}, ${hst.timeFormat("%Y-%m-%d")(first)} to ${hst.timeFormat("%Y-%m-%d")(last)}</div>

<div class="stat-row-label">Totals <span class="legend">${acts.map(a => htl.html`<span><span class="region-swatch" style=${`background:${a.color}`}></span>${a.name}</span>`)}</span></div>

<div class="grid grid-cols-3" style="grid-auto-rows: auto;">
  <div class="card"><h2>Outings</h2><span class="big">${fmt.comma(runs.length)}</span>${splitBar(a => a.outings)}</div>
  <div class="card"><h2>Time on Water</h2><span class="big">${fmt.comma(Math.round(d3.sum(acts, a => a.hours)))} h</span>${splitBar(a => a.hours)}</div>
  <div class="card"><h2>Distance</h2><span class="big">${fmt.comma(Math.round(d3.sum(acts, a => a.km)))} km</span>${splitBar(a => a.km)}</div>
</div>

<div class="stat-row-label">By activity</div>

<div class="grid grid-cols-4" style="grid-auto-rows: auto;">${acts.map(activityCard)}</div>

## Time on Water

```js
const monthly = d3.rollups(runs, v => d3.sum(v, d => d.duration_sec) / 3600, d => d.month, d => d.activity)
  .flatMap(([month, as]) => as.map(([slug, hours]) => ({month, activity: nameOf.get(slug), hours})));
```

<div class="card">${resize(width => Plot.plot({
  title: "Hours per month, by activity",
  width, height: 280,
  color: {...color, legend: true},
  x: {interval: Plot.utcInterval("month"), label: null},
  y: {label: "hours", grid: true},
  marks: [Plot.barY(monthly, {x: "month", y: "hours", fill: "activity", order: color.domain,
    title: d => `${fmt.mmYYYY(d.month)}\n${d.activity}: ${d.hours.toFixed(1)} h`})]
}))}</div>

## Seasons

Each calendar month's hours, all years together, as a share by activity.

```js
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const seasons = d3.rollups(runs, v => d3.sum(v, d => d.duration_sec) / 3600, d => MONTHS[hst.month(d.ts)], d => d.activity)
  .flatMap(([month, as]) => as.map(([slug, hours]) => ({month, activity: nameOf.get(slug), hours})));
```

<div class="card">${resize(width => Plot.plot({
  width, height: 260,
  color: {...color, legend: true},
  x: {domain: MONTHS, label: null},
  y: {label: "share of hours (%)", percent: true},
  marks: [Plot.barY(seasons, Plot.stackY({x: "month", y: "hours", fill: "activity", order: color.domain, offset: "normalize",
    title: d => `${d.month}\n${d.activity}: ${Math.round(d.hours)} h`}))]
}))}</div>

<style>
  .act-span { margin: -0.4rem 0 0.4rem; font-size: 0.85rem; }
  .scope-picker { display: flex; flex-wrap: wrap; align-items: center; gap: 0.35rem; margin: -0.5rem 0 0.5rem; font: 0.85rem var(--sans-serif); }
  .scope-dw { display: inline-flex; align-items: center; gap: 0.3rem; color: var(--theme-foreground-muted); cursor: pointer; }
  .stat-row-label { margin: 0.4rem 0 0.2rem; font-size: 0.75rem; text-transform: uppercase; letter-spacing: 0.06em; color: var(--theme-foreground-muted); display: flex; gap: 1rem; flex-wrap: wrap; align-items: center; }
  .stat-row-label .legend { text-transform: none; letter-spacing: 0; display: flex; gap: 0.8rem; flex-wrap: wrap; }
  .stat-row-label .legend span { display: inline-flex; align-items: center; gap: 0.3rem; }
  .region-swatch { display: inline-block; width: 0.6rem; height: 0.6rem; min-width: 0.6rem; border-radius: 50%; }
  .region-bar { display: flex; height: 0.5rem; border-radius: 0.25rem; overflow: hidden; margin-top: 0.6rem; gap: 1px; }
  .region-bar span { min-width: 2px; }
  a.act-card { display: flex; flex-direction: column; gap: 0.2rem; color: inherit; text-decoration: none;
    border-top: 4px solid var(--c); background: color-mix(in srgb, var(--c) 6%, var(--theme-background-alt)); }
  a.act-card:hover { border-color: var(--c); }
  .act-head { display: flex; justify-content: space-between; align-items: baseline; }
  .act-head h2 { margin: 0; font-size: 1.1rem; }
  .act-arrow { color: var(--theme-foreground-focus); font-weight: 600; }
  .act-nums { display: flex; gap: 1.2rem; margin: 0.2rem 0; }
  .act-nums div { font-size: 1.25rem; font-weight: 600; }
  .act-nums small { display: block; font-size: 0.7rem; font-weight: 400; color: var(--theme-foreground-muted); }
  .act-kv { display: flex; flex-direction: column; gap: 0.1rem; margin-top: 0.2rem; font-size: 0.8rem; }
  .act-row { display: flex; gap: 0.7rem; justify-content: space-between; }
  .act-row > :first-child { color: var(--theme-foreground-muted); flex: none; }
  .act-row > :last-child { min-width: 0; text-align: right; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; font-variant-numeric: tabular-nums; }
</style>
