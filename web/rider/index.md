---
theme: dashboard
title: downwind dashboard
toc: true
---

```js
// A rider with no runs yet, or a name that isn't a rider, gets its own page.
import {riderGate} from "./components/empty-rider.js";
const gated = await riderGate();
```

# Downwinding Summary

```js
// What this page sums up (dwp #101): one activity's runs or all of them,
// downwinds only or every outing. Only choices that change something are
// offered (scope.js), so a rider with one activity and only downwinds
// sees no picker and the page as it always was.
import {scopeChoices, pickActivity, scopeRuns, scopeRelevance, ALL, activityColor} from "./components/scope.js";
const allRuns = await fetchMeta(() => riderFile('runs.csv'), {all: true});
const activityList = await fetchActivities();
const activityNames = new Map(activityList.map(a => [a.slug, a.name]));
const activityName = s => activityNames.get(s) || s || "Unknown";
```

```js
// One row: the activity pills (with All) and the Downwinds only switch,
// each only when it would change something. Its value is {activity,
// downwindOnly, isDefault}. The activity asked for is kept across the
// switch, so turning it back off returns to it.
function scopePicker() {
  const q = new URLSearchParams(location.search);
  const form = document.createElement("form");
  form.className = "scope-picker";
  let downwindOnly = !scopeChoices(allRuns, true).downwindSwitch || q.get("downwind") !== "0";
  let asked = q.get("activity");
  const changed = () => { render(); form.dispatchEvent(new Event("input", {bubbles: true})); };
  function render() {
    const choice = scopeChoices(allRuns, downwindOnly);
    const activity = pickActivity(asked, choice);
    form.value = {activity, downwindOnly, isDefault: activity === pickActivity(null, choice)};
    const counts = new Map(choice.activities.map(a => [a.slug, a.count]));
    const pills = choice.activities.length > 1 ? [...choice.activities.map(a => a.slug), ALL] : [];
    form.replaceChildren(
      ...pills.map(s => htl.html`<button type="button" class=${s === activity ? "scope-pill on" : "scope-pill"}
        onclick=${() => { asked = s; changed(); }}>${s === ALL ? "All" : activityName(s)}<span class="scope-n">${
        fmt.comma(s === ALL ? choice.total : counts.get(s))}</span></button>`),
      ...(choice.downwindSwitch ? [htl.html`<label class="scope-dw"><input type="checkbox" checked=${downwindOnly}
        onchange=${e => { downwindOnly = e.target.checked; changed(); }}> Downwinds only</label>`] : []));
  }
  form.onsubmit = e => e.preventDefault();
  render();
  return form;
}
const scope = view(scopePicker());
```

```js
const {activity, downwindOnly} = scope;
```

```js
// The choice lives in the URL (?activity=wing&downwind=0), left out when
// it's the default, so a link shows the same thing.
{
  const p = new URLSearchParams(location.search);
  if (scope.isDefault) p.delete("activity"); else p.set("activity", activity);
  if (downwindOnly) p.delete("downwind"); else p.set("downwind", "0");
  history.replaceState(history.state, "", `${location.pathname}${p.size ? `?${p}` : ""}${location.hash}`);
}
// Every run in scope, and which parts of the page apply to them. Parts
// marked only-foil, only-foil-downwind or not-all are hidden (with their
// table of contents entries) when they don't.
const runCsv = scopeRuns(allRuns, activity, downwindOnly);
const show = scopeRelevance(runCsv, activityList, activity);
const root = document.documentElement.classList;
root.toggle("scope-no-foil", !show.foil);
root.toggle("scope-no-foil-downwind", !show.foilDownwind);
root.toggle("scope-all", show.all);
// The trail heatmap and the Foils and Boards pages cover all of a rider's
// downwinds and only those, so they show (and are linked) only when
// that's what's chosen.
const allDownwinds = downwindOnly && runCsv.length === allRuns.filter(d => d.downwind !== false).length;
root.toggle("scope-not-heatmap", !allDownwinds);
document.querySelector("#observablehq-main h1").textContent = downwindOnly ? "Downwinding Summary" : "On the Water";
```

<style>
  .scope-picker { display: flex; flex-wrap: wrap; align-items: center; gap: 0.35rem; margin: -0.5rem 0 0.5rem; font: 0.85rem var(--sans-serif); }
  .scope-picker:empty { display: none; }
  .scope-pill { font: inherit; border: 1px solid var(--theme-foreground-faint); border-radius: 999px; padding: 0.1rem 0.65rem; background: none; color: inherit; cursor: pointer; }
  .scope-pill.on { background: var(--theme-foreground-focus); border-color: var(--theme-foreground-focus); color: var(--theme-background); }
  .scope-dw { display: inline-flex; align-items: center; gap: 0.3rem; margin-left: 0.5rem; color: var(--theme-foreground-muted); cursor: pointer; }
  .scope-n { margin-left: 0.3rem; font-size: 0.75em; opacity: 0.7; font-variant-numeric: tabular-nums; }
  .scope-no-foil .only-foil, .scope-no-foil-downwind .only-foil-downwind, .scope-all .not-all, .scope-not-heatmap .only-heatmap { display: none; }
  .scope-not-heatmap #observablehq-toc li:has(a[href="#where-i-ride"]),
  .scope-no-foil #observablehq-toc li:has(a[href="#on-dry-runs"]),
  .scope-no-foil #observablehq-toc li:has(a[href="#crash-density"]),
  .scope-no-foil-downwind #observablehq-toc li:has(a[href="#paddling"]),
  .scope-no-foil-downwind #observablehq-toc li:has(a[href="#heart-rate-on-foil-weekly"]) { display: none; }
</style>

```js
import {renderChord} from "./components/chord.js";
import {renderCrashes} from "./components/crash-map.js";
import * as fmt from "./components/formatters.js";
import * as hst from "./components/hst.js";
import * as tl from "./components/timeline.js";
import {fetchMeta, fetchActivities, riderFile, dryLimit, onePaddleUpLimit, runDataURL} from "./components/data.js";
import {runRelevance} from "./components/relevance.js";
import {beachList, beachColorScale, beachColorNamed as beachColorBy} from "./components/beaches.js";
import {regionList, regionColorScale} from "./components/regions.js";
import {foilColorScale, boardColorScale} from "./components/foils.js";
import {responsiveRunsTable, responsive} from "./components/runs-table.js";
import {computeOdometerCrossings} from "./components/odometer.js";
import {runCalendar, isReverse} from "./components/calendar.js";
import {computeAchievements} from "./components/achievements.js";
import {lazy, lazyResize} from "./components/lazy.js";
import {prefetchPage} from "./components/prefetch.js";
```

```js
const latestRun = runCsv[runCsv.findIndex(d => d.ts === d3.max(runCsv, d => d.ts))];

// Most clicks from here open a run, so once this page is idle, fetch the run
// page's scripts (and the latest run's track) into the cache.
prefetchPage("run.html", {extra: latestRun.has_track ? [runDataURL(latestRun)] : []});
```

```js
const totals = {
  sessions: runCsv.length,
  time: d3.sum(runCsv, d => d.duration_sec),
  dist: d3.sum(runCsv, d => d.distance_km),
  foil_dist: d3.sum(runCsv, d => d.distance_on_foil) / 1000,
  paddle_ups: d3.sum(runCsv, d => d.paddle_up_count),
  max_speed: d3.max(runCsv, d => d.max_speed_kmh),
  max_speed_1k: d3.max(runCsv, d => d.max_speed_1k),
  longest_seg: d3.max(runCsv, d => d.longest_segment_distance),
  max_dist: d3.max(runCsv, d => d.max_distance),
  longest_run: d3.max(runCsv, d => d.distance_km)
};

totals.max_speed_id = runCsv.find(d => d.max_speed_kmh === totals.max_speed).id;
totals.max_speed_1k_id = runCsv.find(d => d.max_speed_1k === totals.max_speed_1k).id;
totals.longest_seg_id = runCsv.find(d => d.longest_segment_distance === totals.longest_seg)?.id;
totals.max_dist_id = runCsv.find(d => d.max_distance === totals.max_dist)?.id;
totals.longest_run_id = runCsv.find(d => d.distance_km === totals.longest_run).id;

const beaches = beachList(runCsv);
const beachColor = beachColorScale(runCsv);
function beachColorNamed(name) {
  return beachColorBy(beachColor, name);
}
const beachLegend = Plot.legend({color: ({ domain: beaches, range: d3.schemeObservable10 })});

const regions = regionList(runCsv);
const regionColor = regionColorScale(runCsv);
const foilColor = foilColorScale(runCsv);
const boardColor = boardColorScale(runCsv);
const regionColorSpec = {domain: regions, range: regions.map(r => regionColor(r))};
```

```js
function bestOf(rows, field) {
  return rows.reduce((best, d) => (d[field] > (best?.[field] ?? -Infinity) ? d : best), null);
}

const regionStats = new Map(regions.map(r => {
  const rows = runCsv.filter(d => d.region === r);
  return [r, {
    sessions: rows.length,
    time: d3.sum(rows, d => d.duration_sec),
    dist: d3.sum(rows, d => d.distance_km),
    paddle_ups: d3.sum(rows, d => d.paddle_up_count),
    max_speed: bestOf(rows, "max_speed_kmh"),
    max_speed_1k: bestOf(rows, "max_speed_1k"),
    longest_seg: bestOf(rows, "longest_segment_distance"),
    max_dist: bestOf(rows, "max_distance"),
    longest_run: bestOf(rows, "distance_km")
  }];
}));

function regionBreakdown(items) {
  const sorted = items
    .filter(d => d.value != null)
    .sort((a, b) => d3.descending(a.value, b.value));
  return htl.html`<div class="region-breakdown">${sorted.map(d => htl.html`
    <div class="region-row">
      <span class="region-swatch" style=${`background:${regionColor(d.region)}`}></span>
      <span class="region-name">${d.region}</span>
      <span class="region-value">${d.href ? htl.html`<a href=${d.href}>${d.text}</a>` : d.text}</span>
    </div>`)}</div>`;
}
```

<style>
  .region-breakdown {
    margin-top: 0.6rem;
    padding-top: 0.4rem;
    border-top: solid 1px var(--theme-foreground-faintest);
    display: flex;
    flex-direction: column;
    gap: 0.2rem;
    font-size: 0.7rem;
  }
  .region-row {
    display: flex;
    align-items: center;
    gap: 0.4rem;
    color: var(--theme-foreground-muted);
  }
  .region-swatch {
    display: inline-block;
    width: 0.6rem;
    height: 0.6rem;
    min-width: 0.6rem;
    border-radius: 50%;
  }
  .region-name {
    flex: 1 1 auto;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .region-value {
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  .region-value a {
    color: inherit;
  }
</style>

```js
// With every activity at once, the totals split by activity instead.
const scopeActivities = [...new Set(runCsv.map(d => d.activity))];
const activityTotals = new Map(scopeActivities.map(a => {
  const rows = runCsv.filter(d => d.activity === a);
  return [a, {sessions: rows.length, time: d3.sum(rows, d => d.duration_sec), dist: d3.sum(rows, d => d.distance_km)}];
}));
function regionBar(field) {
  if (show.all) {
    const total = d3.sum(scopeActivities, a => activityTotals.get(a)[field]);
    return htl.html`<div class="region-bar">${scopeActivities
      .filter(a => activityTotals.get(a)[field] > 0)
      .map(a => htl.html`<span title=${`${activityName(a)}: ${(activityTotals.get(a)[field] / total * 100).toFixed(0)}%`}
        style=${`flex: ${activityTotals.get(a)[field]}; background: ${activityColor(a)}`}></span>`)}</div>`;
  }
  const total = d3.sum(regions, r => regionStats.get(r)[field]);
  return htl.html`<div class="region-bar">${regions
    .filter(r => regionStats.get(r)[field] > 0)
    .map(r => htl.html`<span title=${`${r}: ${(regionStats.get(r)[field] / total * 100).toFixed(0)}%`}
      style=${`flex: ${regionStats.get(r)[field]}; background: ${regionColor(r)}`}></span>`)}</div>`;
}

const recordDate = hst.timeFormat("%b %-d, %Y");
function recordCard(title, run, text, field, fmtRegion) {
  const route = run.start_beach === run.end_beach ? run.start_beach : `${run.start_beach} → ${run.end_beach}`;
  const others = regions
    .map(r => [r, regionStats.get(r)[field]])
    .filter(([r, best]) => best && best.id !== run.id)
    .sort((a, b) => d3.descending(a[1][fmtRegion.key], b[1][fmtRegion.key]));
  return htl.html`<a class="card record-card" href=${`/run.html?id=${run.id}`}>
    <h2>${title}</h2>
    <span class="big">${text}</span>
    <div class="record-context"><span class="region-swatch" style=${`background:${regionColor(run.region)}`}></span>${route}</div>
    <div class="record-sub">${recordDate(run.ts)} · ${run.foil ? htl.html`<span style=${`color: ${foilColor(run.foil)}`}>${run.foil}</span>` : run.board ?? ""}</div>
    <div class="record-others">${others.map(([r, best], i) => htl.html`${i ? " · " : ""}<span class="region-swatch" style=${`background:${regionColor(r)}`}></span> ${fmtRegion.fmt(best)}`)}</div>
  </a>`;
}
const byId = new Map(runCsv.map(d => [d.id, d]));

// The newest run that set or matched a record, as a way into the full list.
const achievements = computeAchievements(runCsv);
function achievementsCard() {
  const {run, records} = achievements[0];
  const route = run.start_beach === run.end_beach ? run.start_beach : `${run.start_beach} → ${run.end_beach}`;
  return htl.html`<a class="card nav-card ach-card" href="achievements.html">
    <div class="nav-card-title"><h2>Achievements</h2><span class="nav-card-arrow">→</span></div>
    <div class="nav-lead">${route}</div>
    <div class="nav-muted">Latest, ${fmt.relativeTime(run.ts)}</div>
    <div class="nav-rows">${records.map(r => htl.html`<div class="nav-row">
      <span class="region-swatch" style=${`background:${r.category.color}`}></span>
      <span class="nav-row-name">${r.category.label}${r.group ? ` (${r.group})` : ""}</span>
      <span class="nav-row-value">${r.matched ? "= " : ""}${r.category.fmt(r.value)}</span></div>`)}</div>
    <div class="nav-muted ach-card-count">${achievements.length} of ${runCsv.filter(d => d.has_track).length} runs set or matched a record</div>
  </a>`;
}
```

<style>
  .stat-row-label { margin: 0.4rem 0 0.2rem; font-size: 0.75rem; text-transform: uppercase; letter-spacing: 0.06em; color: var(--theme-foreground-muted); display: flex; gap: 1rem; flex-wrap: wrap; align-items: center; }
  .stat-row-label .legend { text-transform: none; letter-spacing: 0; display: flex; gap: 0.8rem; flex-wrap: wrap; }
  .stat-row-label .legend span { display: inline-flex; align-items: center; gap: 0.3rem; }
  .region-bar { display: flex; height: 0.5rem; border-radius: 0.25rem; overflow: hidden; margin-top: 0.6rem; gap: 1px; }
  .region-bar span { min-width: 2px; }
  a.record-card { color: inherit; text-decoration: none; display: flex; flex-direction: column; }
  a.record-card .big { color: var(--theme-foreground-focus); }
  a.record-card:hover { border-color: var(--theme-foreground-focus); }
  .record-context { margin-top: 0.3rem; font-weight: 600; display: flex; align-items: center; gap: 0.4rem; }
  .record-sub { font-size: 0.8rem; color: var(--theme-foreground-muted); }
  .record-others { margin-top: auto; padding-top: 0.5rem; font-size: 0.7rem; color: var(--theme-foreground-muted); font-variant-numeric: tabular-nums; }
  /* Four records plus the achievements card: five across when there's room
     for the records not to wrap, otherwise the achievements card takes a
     row of its own. */
  @container (min-width: 640px) { .records-grid .ach-card { grid-column: 1 / -1; } .ach-card .nav-rows { max-width: 22rem; } }
  @container (min-width: 1300px) {
    .records-grid { grid-template-columns: repeat(5, minmax(0, 1fr)); }
    .records-grid .ach-card { grid-column: auto; }
  }
  .ach-card-count { margin-top: auto; padding-top: 0.3rem; font-size: 0.7rem; }
  .record-others .region-swatch { width: 0.5rem; height: 0.5rem; min-width: 0.5rem; vertical-align: 0; }
</style>

<div class="stat-row-label">Totals <span class="legend">${show.all ? scopeActivities.map(a => htl.html`<span><span class="region-swatch" style=${`background:${activityColor(a)}`}></span>${activityName(a)}</span>`) : regions.map(r => htl.html`<span><span class="region-swatch" style=${`background:${regionColor(r)}`}></span>${r}</span>`)}</span></div>

<div class="grid grid-cols-4" style="grid-auto-rows: auto;">
  <div class="card">
    <h2>Sessions</h2>
    <span class="big">${fmt.comma(totals.sessions)}</span>
    ${regionBar("sessions")}
  </div>
  <div class="card">
    <h2>Time on Water</h2>
    <span class="big">${fmt.comma(Math.round(totals.time / 3600))} h</span>
    ${regionBar("time")}
  </div>
  <div class="card">
    <h2>Distance</h2>
    <span class="big">${fmt.comma(Math.round(totals.dist))} km</span>
    <div class="muted only-foil">${fmt.comma(Math.round(totals.foil_dist))} km on foil (${(100 * totals.foil_dist / totals.dist).toFixed(0)}%)</div>
    ${regionBar("dist")}
  </div>
  <div class="card only-foil-downwind">
    <h2>Paddle Ups</h2>
    <span class="big">${fmt.comma(totals.paddle_ups)}</span>
    ${regionBar("paddle_ups")}
  </div>
</div>

<div class="not-all">

<div class="stat-row-label">Records</div>

<div class="grid grid-cols-4 records-grid" style="grid-auto-rows: auto;">
  ${recordCard("Max Speed", byId.get(totals.max_speed_id), `${totals.max_speed.toFixed(1)} kph`,
    "max_speed", {key: "max_speed_kmh", fmt: d => d.max_speed_kmh.toFixed(1)})}
  ${recordCard("Best 1k Pace", byId.get(totals.max_speed_1k_id), fmt.pace(totals.max_speed_1k),
    "max_speed_1k", {key: "max_speed_1k", fmt: d => fmt.paceNoUnit(d.max_speed_1k)})}
  ${show.foil && totals.longest_seg_id
    ? recordCard("Longest Foiling Segment", byId.get(totals.longest_seg_id), `${(totals.longest_seg / 1000).toFixed(1)} km`,
        "longest_seg", {key: "longest_segment_distance", fmt: d => (d.longest_segment_distance / 1000).toFixed(1)})
    : recordCard("Longest Run", byId.get(totals.longest_run_id), `${totals.longest_run.toFixed(1)} km`,
        "longest_run", {key: "distance_km", fmt: d => d.distance_km.toFixed(1)})}
  ${totals.max_dist_id ? recordCard("Furthest From Land", byId.get(totals.max_dist_id), `${(totals.max_dist / 1000).toFixed(1)} km`,
    "max_dist", {key: "max_distance", fmt: d => (d.max_distance / 1000).toFixed(1)}) : ""}
  ${show.foilDownwind && achievements.length ? achievementsCard() : ""}
</div>

</div>

```js
import {fetchBuoySnapshot} from "./components/data.js";
import {compassPoint, formatDirection, renderSpectrumSparkline, renderMiniRose} from "./components/spectrum.js";
import {SPOTS, STATIONS, fetchExtremes, heightAt, crossings} from "./components/tides.js";

// Live bits for the subpage cards; each card still renders if its fetch fails.
const buoyNow = fetchBuoySnapshot(new Date()).catch(() => null);
const tidesNow = (async () => {
  const start = hst.timeDay(new Date()), end = hst.timeDay.offset(start, 1);
  const stations = [...new Set(SPOTS.map(s => s.station))];
  return Object.fromEntries(await Promise.all(stations.map(async s => [s, await fetchExtremes(s, start, end)])));
})().catch(() => null);
```

```js
// Every outing per activity, for the Activities card (activities.html,
// dwp #120): shown only when there's more than one.
const activityCounts = d3.rollups(allRuns, v => v.length, d => d.activity).sort((a, b) => d3.descending(a[1], b[1]));

function navCard(href, title, body) {
  return htl.html`<a class="card nav-card" href=${href}>
    <div class="nav-card-title"><h2>${title}</h2><span class="nav-card-arrow">→</span></div>
    ${body}
  </a>`;
}

function tideRows(ex) {
  const now = new Date();
  return SPOTS.map(spot => {
    const e = ex?.[spot.station];
    const h = e ? heightAt(e, now) : null;
    if (h == null) return null;
    const rising = heightAt(e, new Date(+now + 6e5)) > h;
    let status = "";
    if (spot.enough != null) {
      const next = crossings(e, spot.enough).find(x => x.time > now);
      const ok = h >= spot.enough;
      status = htl.html`<span class=${ok ? "tide-ok" : "nav-muted"}>${ok ? "✓" : "·"}${next ? ` ${ok ? "until" : "from"} ${fmt.clock(next.time)}` : ""}</span>`;
    }
    return htl.html`<div class="nav-row"><span class="nav-row-name">${spot.name}</span>
      <span class="nav-row-value">${h.toFixed(1)}′ ${rising ? "↑" : "↓"}</span>${status}</div>`;
  });
}
```

<hr class="nav-rule">

<div class="grid grid-cols-4 nav-cards">
  ${navCard(`/run.html?id=${latestRun.id}`, "Most Recent Run", htl.html`
    <div class="nav-lead"><span style=${`color: ${beachColorNamed(latestRun.start_beach)}`}>${latestRun.start_beach}</span>${
      latestRun.end_beach !== latestRun.start_beach ? htl.html` → <span style=${`color: ${beachColorNamed(latestRun.end_beach)}`}>${latestRun.end_beach}</span>` : ""}</div>
    <div class="nav-muted">${fmt.relativeTime(latestRun.ts)} · ${latestRun.distance_km.toFixed(1)} km${show.foil ? ` · ${(latestRun.pct_dist_on_foil * 100).toFixed(0)}% on foil` : ""}</div>
    <div class="nav-muted" style=${`color: ${foilColor(latestRun.foil)}`}>${latestRun.foil || latestRun.board || ""}</div>`)}
  ${activityCounts.length < 2 ? "" : navCard("activities.html", "Activities", htl.html`
    <div class="nav-rows">${activityCounts.slice(0, 5).map(([a, n]) => htl.html`
      <div class="nav-row"><span class="region-swatch" style=${`background:${activityColor(a)}`}></span>
        <span class="nav-row-name">${activityName(a)}</span><span class="nav-row-value">${fmt.comma(n)}</span></div>`)}</div>`)}
  ${!allDownwinds ? "" : navCard("foils.html", "Foils", htl.html`
    <div class="nav-lead">${foilColor.domain().length} foils</div>
    <div class="nav-muted">Most used, last 3 months</div>
    <div class="nav-rows">${d3.rollups(runCsv.filter(d => d.ts >= hst.timeMonth.offset(latestRun.ts, -3)), v => d3.sum(v, d => d.distance_km), d => d.foil)
      .sort((a, b) => d3.descending(a[1], b[1])).slice(0, 4).map(([f, km]) => htl.html`
      <div class="nav-row"><span class="region-swatch" style=${`background:${foilColor(f)}`}></span>
        <span class="nav-row-name">${f}</span><span class="nav-row-value">${fmt.comma(Math.round(km))} km</span></div>`)}</div>`)}
  ${!allDownwinds ? "" : navCard("boards.html", "Boards", htl.html`
    <div class="nav-lead">${boardColor.domain().length} boards</div>
    <div class="nav-muted">Most used, last 3 months</div>
    <div class="nav-rows">${d3.rollups(runCsv.filter(d => d.board && d.ts >= hst.timeMonth.offset(latestRun.ts, -3)), v => d3.sum(v, d => d.distance_km), d => d.board)
      .sort((a, b) => d3.descending(a[1], b[1])).slice(0, 4).map(([b, km]) => htl.html`
      <div class="nav-row"><span class="region-swatch" style=${`background:${boardColor(b)}`}></span>
        <span class="nav-row-name">${b}</span><span class="nav-row-value">${fmt.comma(Math.round(km))} km</span></div>`)}</div>`)}
  ${buoyNow?.primary ? htl.html`<a class="card nav-card buoy-card" href="buoy.html">
    <div class="buoy-main">
      <div class="nav-card-title"><h2>Pauwela Buoy <span class="nav-age">${fmt.relativeTime(buoyNow.primaryTs)}</span></h2></div>
      <div class="nav-lead">${buoyNow.primary.height.toFixed(1)}′ @ ${buoyNow.primary.period.toFixed(0)}s ${compassPoint(buoyNow.primary.direction)}${
        buoyNow.primary.surflineKJ == null ? "" : htl.html` <span class="nav-age">${buoyNow.primary.surflineKJ.toFixed(0)} kJ</span>`}</div>
      <div class="buoy-spark">${resize((width, height) => renderSpectrumSparkline(buoyNow.spectrum, {width: Math.min(width, 200), height: Math.max(34, height)}))}</div>
    </div>
    <div class="buoy-side">
      <div class="buoy-rose">${renderMiniRose(buoyNow.spectrum)}</div>
      <span class="nav-card-arrow">→</span>
    </div>
  </a>` : navCard("buoy.html", "Pauwela Buoy", htl.html`
    <div class="nav-muted">Swell spectrum and partitions off Maui's North Shore</div>`)}
  ${navCard("tides.html", "Tides", tidesNow ? htl.html`<div class="nav-rows">${tideRows(tidesNow)}</div>` : htl.html`
    <div class="nav-muted">Today's tides at my spots</div>`)}
</div>

<style>
  .nav-rule { margin: 1.5rem 0 1rem; }
  .nav-cards { grid-auto-rows: auto; }
  a.nav-card {
    display: flex;
    flex-direction: column;
    gap: 0.3rem;
    color: var(--theme-foreground);
    text-decoration: none;
    background: color-mix(in srgb, var(--theme-foreground-focus) 6%, var(--theme-background-alt));
    border-color: color-mix(in srgb, var(--theme-foreground-focus) 25%, transparent);
    transition: border-color 0.15s, background 0.15s;
  }
  a.nav-card:hover { border-color: var(--theme-foreground-focus); }
  a.nav-card:active { background: color-mix(in srgb, var(--theme-foreground-focus) 14%, var(--theme-background-alt)); }
  .nav-card-title { display: flex; justify-content: space-between; align-items: baseline; }
  .nav-card-title h2 { margin: 0; }
  .nav-card-arrow { color: var(--theme-foreground-focus); font-weight: 600; }
  a.nav-card:hover .nav-card-arrow { transform: translateX(2px); }
  .nav-lead { font-size: 1.15rem; font-weight: 600; }
  .nav-muted { color: var(--theme-foreground-muted); font-size: 0.8rem; }
  .nav-rows { display: flex; flex-direction: column; gap: 0.15rem; font-size: 0.8rem; }
  .nav-row { display: flex; align-items: center; gap: 0.4rem; }
  .nav-row-name { flex: 1 1 auto; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .nav-row-value { font-variant-numeric: tabular-nums; white-space: nowrap; }
  .nav-rows .tide-ok, .nav-rows .nav-muted { white-space: nowrap; min-width: 5.5em; text-align: right; font-size: 0.8rem; }
  .nav-age { white-space: nowrap; font-size: 0.75rem; font-weight: 400; color: var(--theme-foreground-muted); }
  /* The rose fills whatever height the text column (or the row) gives the
     card, so it grows on wide cards without making the card taller. */
  a.nav-card.buoy-card { flex-direction: row; gap: 0.6rem; }
  .buoy-main { flex: 0 1 200px; min-width: 10.5rem; display: flex; flex-direction: column; gap: 0.3rem; }
  .buoy-spark { flex: 1 1 auto; min-height: 34px; position: relative; }
  .buoy-spark > div { position: absolute; inset: 0; }
  .buoy-side { flex: 1 1 0; min-width: 56px; position: relative; }
  .buoy-rose svg { position: absolute; inset: 0; width: 100%; height: 100%; color: var(--theme-foreground); }
  .buoy-side .nav-card-arrow { position: absolute; top: 0; right: 0; }
  .tide-ok { color: var(--theme-green, #3ca951); }
</style>

## Time on Water

```js
const outings = d3.rollups(runCsv,
  rows => ({ total: rows.length,
             totalDuration: d3.sum(rows, d => d.duration_sec),
             regionCounts: d3.rollup(rows, v => ({
             count: v.length, duration: d3.sum(v, d => d.duration_sec)
             }), d => d.region ) }),
  d => d.month
).flatMap(([ts, { total, totalDuration, regionCounts }]) =>
  Array.from(regionCounts, ([region, { count, duration }]) => ({
    ts,
    region,
    count,
    total,
    duration,
    totalDuration
  }))
);
```

<div class="grid grid-cols-2" style="grid-auto-rows: 504px;">
  <div class="card">${
    lazyResize((width) => Plot.plot({
                        title: "Outings",
                        color: { domain: regions, range: regions.map(r => regionColor(r)), legend: true },
                        width, x: { interval: Plot.utcInterval("month"), label: "" },
                        marks: [
                          Plot.barY(outings,{x:"ts",y:"count", fill: "region",
                                             title: d => `${fmt.mmYYYY(d.ts)}\n${d.region}\n${d.count} ` + (d.count == d.total ? `runs` : `of ${d.total} runs`)})
                        ]
                      })
                      )
  }</div>
  <div class="card">${
    lazyResize((width) => Plot.plot({
                        title: "Outings (Duration)",
                        color: { domain: regions, range: regions.map(r => regionColor(r)), legend: true },
                        width, x: { interval: Plot.utcInterval("month"), label: "" },
                        y: { tickFormat: d => fmt.seconds(d).split(' ')[0] },
                        marks: [
                          Plot.barY(outings,{x:"ts",y:"duration", fill: "region",
                                             title: d => `${fmt.mmYYYY(d.ts)}\n${d.region}\n${fmt.seconds(d.duration)}` +
                                             (d.duration != d.totalDuration ? ` of ${fmt.seconds(d.totalDuration)}` : "")})
                        ]
                      })
                      )
  }</div>
</div>

```js
import {fetchRiders, rider as riderName} from "./components/data.js";
import {runZones, zoneMixChart, hardVsWindChart, ZONE_COLORS, ZONE_NAMES} from "./components/hr-zones.js";
const zoneRider = (await fetchRiders()).find(r => r.rider === riderName);
const runZoneMix = runZones(runCsv, zoneRider?.maxHr);
```

```js
// Always display, if only nothing: a cell that displays nothing keeps
// what it showed before, so switching to SUP would leave the zones up.
display(runZoneMix.length < 2 ? html`` : html`<h2 id="heart-rate-zones">Heart Rate Zones</h2>
<div>${Plot.legend({color: {domain: ZONE_NAMES, range: ZONE_COLORS}, swatchSize: 12})}</div>
<div class="grid grid-cols-2" style="grid-auto-rows: auto;">
  <div class="card">${lazyResize(width => zoneMixChart(runZoneMix, width))}</div>
  <div class="card">${lazyResize(width => hardVsWindChart(runZoneMix, width, regionColorSpec))}</div>
</div>
<p class="muted">A run's zones are the ones its workout was recorded with when the phone sent them, else from a max heart rate of ${zoneRider?.maxHr} bpm (Z4 from 80%, Z5 from 90%). Tap a run to open it.</p>`);
```

## Calendar

<div class="card">
<div class="cal-legend">
  ${regions.map(r => htl.html`<span><span class="region-swatch" style=${`background:${regionColor(r)}`}></span>${r}</span>`)}
  <span><svg width="14" height="12"><path d="M7,1L13,11L1,11Z" fill="var(--theme-foreground-faint)" stroke="var(--theme-foreground)"/></svg> reverse Kihei run (${runCsv.filter(isReverse).length})</span>
  <span class="only-foil"><svg width="12" height="12"><circle cx="6" cy="6" r="6" fill="var(--theme-foreground-faint)"/><path d="M6,1.2L7.1,4.5L10.6,4.5L7.8,6.6L8.8,9.9L6,7.9L3.2,9.9L4.2,6.6L1.4,4.5L4.9,4.5Z" fill="white"/></svg> dry run</span>
  <span class="muted">dot size = distance</span>
</div>
${lazy(() => runCalendar(runCsv, regionColor), {height: 700})}
</div>

<style>
.cal-legend { display: flex; flex-wrap: wrap; gap: 0.4rem 1.2rem; font-size: 1rem; margin-bottom: 1rem; align-items: center; }
.cal-legend > span { display: inline-flex; gap: 0.35rem; align-items: center; }
.cal-grid { display: grid; grid-template-columns: repeat(auto-fill, 266px); gap: 1.75rem 1.5rem; }
.cal-grid.collapsed { grid-template-rows: auto; grid-auto-rows: 0; row-gap: 0; overflow: hidden; }
.cal-more { margin-top: 0.75rem; font: inherit; font-size: 0.9rem; padding: 0.3rem 0.8rem; cursor: pointer; }
.cal-month svg { display: block; overflow: visible; max-width: 100%; height: auto; }
.cal-title { font-size: 16px; font-weight: 600; fill: var(--theme-foreground); }
.cal-sum { font-size: 13px; fill: var(--theme-foreground-muted); }
.cal-dow { font-size: 12px; text-anchor: middle; fill: var(--theme-foreground-faint); }
.cal-num { font-size: 12px; text-anchor: middle; fill: var(--theme-foreground-faint); }
.cal-day { fill: var(--theme-foreground-faintest); }
.cal-day.on { fill: none; }
.cal-rev { stroke: var(--theme-foreground); stroke-width: 1; }
.cal-dry { fill: white; pointer-events: none; }
.cal-tip { position: absolute; font-family: var(--sans-serif); display: none; z-index: 10; pointer-events: none; max-width: 300px; padding: 0.6rem 0.75rem; font-size: 14px; line-height: 1.4;
  background: var(--theme-background-alt); color: var(--theme-foreground); border: 1px solid var(--theme-foreground-faint); border-radius: 6px; box-shadow: 0 2px 8px rgba(0,0,0,0.15); }
.cal-tip-when { color: var(--theme-foreground-muted); }
.cal-tip-route { font-weight: 600; }
.cal-tip-tags { font-weight: 400; color: var(--theme-foreground-muted); }
.cal-tip-gear { color: var(--theme-foreground-muted); }
</style>

<div class="only-foil">

## On Dry Runs

The starred ★ runs below indicate that the distance was "dry."  This typically means I paddled up
once and ran the whole thing without a mistake, but I calculate it a little differently because
I tend to play around early on some of my Kihei runs and it looks like I paddle up more than once.

Instead, I calculate a dry run by verifying that the longest segment is
${(dryLimit * 100).toFixed(1)}% of the total foiling distance.  Basically, are the times
where once I paddled up for real, I stayed up until I was done.  A run with a single paddle up
(at least 30 seconds on foil) only needs ${(onePaddleUpLimit * 100).toFixed(0)}%, so a few failed
attempts before it don't count against it.

So the following ${runCsv.filter(d => d.dry).length} runs are considered "dry":

<div class="card">${
lazy(() => responsiveRunsTable(Inputs, htl, beachColor, runCsv.filter(d => d.dry).sort((a, b) => b.ts - a.ts), {
    columns: [
      "date",
      "linkedDate",
      "start_beach",
      "end_beach",
      "distance_km",
      "distance_on_foil",
      "duration_sec",
      "duration_on_foil",
      "max_speed_1k",
      "foil"
    ],
    linkHref: d => `/run.html?id=${d.id}`
  }), {height: 500})
}</div>

</div>

## Distances

```js
function regress(x, y, src) {
  return Plot.linearRegressionY(src || runCsv, {x, y, stroke: "#808"})
}
```

${Plot.legend({color: regionColorSpec})}

<div class="grid grid-cols-2" style="grid-auto-rows: 504px;">
  <div class="card">${
    lazyResize(tl.tlRegion(runCsv, "Total Distance Traveled per Session", {y: {label: "km"}},
                 "ts", "distance_km" ,
                 regionColorSpec,
                 {title: d => ([fmt.date(d.ts) + ":", "from", d.start_beach, "to",
                                d.end_beach, "went", d.distance_km.toFixed(2), "km"
                                ].join(' '))})) }
  </div>
  <div class="card">${
    lazyResize(tl.tlRegion(runCsv, "Maximum Distance from Land", {y: { label: "km", tickFormat: d => (d/1000).toFixed(0) } },
                 "ts", "max_distance",
                 regionColorSpec,
                 {title: d => ([fmt.date(d.ts) + ":", "from", d.start_beach, "to",
                                d.end_beach, "hit", (d.max_distance / 1000).toFixed(2), "km"].join(' '))
                 })
    )
  }</div>
  <div class="card only-foil">${
    lazyResize(tl.tlRegion(runCsv, "Longest Segment on Foil",
      {y: { label: "km", tickFormat: d => (d/1000).toFixed(0) } },
      "longest_segment_start", "longest_segment_distance", regionColorSpec,
                 {title: d => ([fmt.date(d.longest_segment_start) + ":", "from", d.start_beach, "to",
                     d.end_beach, "went", (d.longest_segment_distance / 1000).toFixed(2), "km in",
                     fmt.timeDiff(d.longest_segment_start, d.longest_segment_end)
                     ].join(' '))
      }
    ))
    }</div>
    <div class="card only-foil-downwind">${
      lazyResize(tl.tlRegion(runCsv, "Distance to First Paddle Up", {y: { label: "meters" , domain: [0, 2000] }, clip: true },
        "ts", "distance_to_first_paddle_up",
        regionColorSpec,
                 {title: d => ([fmt.date(d.ts) + ":", "from", d.start_beach, "to",
                       d.end_beach, "paddled up within",
                       (d.distance_to_first_paddle_up || 0).toFixed(0), "meters", d.foil
                      ].join(' '))
        }
      ))
  }</div>

  <div class="card only-foil">${
    lazyResize(tl.tlRegion(runCsv, "Percentage of Distance on Foil",
        {y: { label: "percent", tickFormat: d => (d * 100).toFixed(0), domain: [0, 1] }},
        "ts", "pct_dist_on_foil", regionColorSpec,
                 {title: d => ([fmt.date(d.ts) + ":", "from", d.start_beach, "to",
                       d.end_beach, "on foil", (d.pct_dist_on_foil * 100).toFixed(0) + "%",
                       "on foil"
                      ].join(' '))
        }
      ))
  }</div>

  <div class="card only-foil">${
    lazyResize(tl.tlRegion(runCsv, "Percentage of Time on Foil",
                 {y: { label: "percent", tickFormat: d => (d * 100).toFixed(0), domain: [0, 1] }},
                 "ts", "pct_time_on_foil",
                 regionColorSpec,
                 {title: d => ([fmt.date(d.ts) + ":", "from", d.start_beach, "to",
                                d.end_beach, "on foil", (d.pct_time_on_foil * 100).toFixed(0) + "%",
                                "of the time foil"
                               ].join(' '))
                 }
    ))
  }</div>


</div>

Each dot is a run${show.foil ? "; ★ is a dry run" : ""}. The dark line is the median of the surrounding 25 runs.



## Odometer Milestones

Every time my lifetime odometer ticks over a round number, here's roughly when and where it happened.
The on-foil odometer counts only the distance up on foil, not the paddling.
Crossing times are interpolated across the run assuming a steady pace, so treat them as approximate.

```js
const odometerKind = show.foil ? view(Inputs.radio(["Total", "On foil"], {label: "Odometer", value: "Total"})) : "Total";
const odometerStepKm = view(Inputs.radio([100, 1000],
                            {label: "Milestone every", value: 1000, format: d => `${d} km`}));
```

```js
const odometerOnFoil = odometerKind === "On foil";
const odometerCrossings = computeOdometerCrossings(runCsv, odometerStepKm, odometerOnFoil)
  .slice()
  .reverse();
```

The ${odometerOnFoil ? "on-foil " : ""}odometer has crossed a ${odometerStepKm} km milestone ${fmt.comma(odometerCrossings.length)} times so far.

```js
function odometerCard(d) {
  const into = d.into_run_km;
  const route = d.start_beach === d.end_beach ? [d.start_beach] : [d.start_beach, d.end_beach];
  return htl.html`<a class="run-card" href=${`/run.html?id=${d.id}`}>
    <div class="run-card-top">
      <span class="run-card-when">${fmt.comma(d.milestone_km)} km</span>
      <span>${fmt.minuteStamp(d.ts)}</span>
    </div>
    <div class="run-card-route"><span style=${`color: ${beachColor(d.start_beach)}`}>${route[0]}</span>${
      route[1] ? htl.html` → ${route[1]}` : ""}</div>
    <div class="run-card-stats">
      <span class="run-card-stat" style=${`color: ${foilColor(d.foil)}`}>${d.foil || d.board || ""}</span> ·
      <span class="run-card-stat">${into.into.toFixed(1)} of ${into.total.toFixed(1)} km${odometerOnFoil ? " on foil" : ""} into the run</span>
    </div>
  </a>`;
}
```

<div class="card">${
lazy(() => responsive(htl, Inputs.table(odometerCrossings, {
  columns: ["milestone_km", "linked_ts", "region", "start_beach", "end_beach", ...(show.foil ? ["foil"] : []), "into_run_km"],
  header: {
    milestone_km: odometerOnFoil ? "On-foil Odometer (km)" : "Odometer (km)",
    linked_ts: "Crossed At",
    region: "Region",
    start_beach: "Start Beach",
    end_beach: "End Beach",
    foil: "Foil",
    into_run_km: "Progress Into Run"
  },
  format: {
    milestone_km: fmt.comma,
    linked_ts: d => htl.html`<a href="/run.html?id=${d.id}">${fmt.timestamp(d.date)}</a>`,
    region: d => htl.html`<span style="color: ${regionColor(d)}">${d}</span>`,
    start_beach: d => htl.html`<span style="color: ${beachColor(d)}">${d}</span>`,
    foil: d => htl.html`<span style="color: ${foilColor(d)}">${d}</span>`,
    into_run_km: d => `${d.into.toFixed(2)} km / ${d.total.toFixed(2)} km (${((d.into / d.total) * 100).toFixed(0)}%)`
  },
  select: false,
}), htl.html`<div class="runs-cards">${odometerCrossings.map(odometerCard)}</div>`), {height: 500})
}</div>

<div class="only-foil-downwind">

## Paddling

The number of times I've had to paddle up on a run has changed quite a bit from
the beginning.  At first, "I paddled up one time the whole outing" meant
something very different than it does now.

<div class="card">

```js
lazyResize(width => tl.tl(runCsv, "Paddle Ups", {color: { legend: true}},
      "ts", "paddle_up_count",
      {stroke: beachColorNamed("start_beach")},
      {fill: "foil",
        title: d => ([fmt.date(d.ts) + ":", "from", d.start_beach, "to",
                      d.end_beach, "paddled up",
                      d.paddle_up_count, "times using the", d.foil
                     ].join(' '))
      })(width))
```

</div>

</div>

## Speed

This is a measure of the fastest speed I could average over a full
kilometer.  My peak speed would be better, but this is an interesting
metric to me.

```js
const weekSpeed = Array.from(
  d3.rollup(
    runCsv,
    g => ({
      min_speed: d3.min(g, d => d.max_speed_1k),
      max_speed: d3.max(g, d => d.max_speed_1k),
      run_count: g.length,
      start_beach: g[0].start_beach,
      end_beach:   g[0].end_beach
    }),
    d => d.week
  ), ([w,o]) => ({week: w, ...o}));
```

<div class="card">

```js
lazyResize(width => Plot.plot({
  width,
  x: {type: "utc"}, y: { label: "kph" },
  marks: [
    regress("week", "max_speed", weekSpeed),
    Plot.rect(weekSpeed,
      {x: "week", y1: "min_speed", y2: "max_speed", strokeWidth: 5,
       fill: '#050', stroke: '#030', interval: d3.utcWeek,
       opacity: 0.3, tip: true,
       })
  ]
}))
```

</div>

<div class="only-foil-downwind">

## Heart Rate on Foil (weekly)

```js
const hrs_min = Array.from(
  d3.rollup(
    runCsv.filter(d => d.min_foiling_hr > 0),
    g => ({
      min_hr: d3.min(g, d => d.min_foiling_hr),
      max_hr: d3.max(g, d => d.min_foiling_hr),
    }),
    d => d.week
  ), ([w,o]) => ({week: w, ...o}));

const hrs_avg = Array.from(
  d3.rollup(
    runCsv.filter(d => d.min_foiling_hr > 0),
    g => ({
      min_hr: d3.min(g, d => d.avg_foiling_hr),
      max_hr: d3.max(g, d => d.avg_foiling_hr),
    }),
    d => d.week
  ), ([w,o]) => ({week: w, ...o}));
```

<div class="card">

```js
      lazyResize(width => Plot.plot({
        title: 'Lowest Heart Rate on Foil',
        width,
        x: {type: "utc"},
        y: {grid: true, label: "heart bpm"},
        marks: [
          Plot.rect(hrs_min,
                    {x: "week", y1: "min_hr", y2: "max_hr", stroke: "#100", fill: '#c00',
                     interval: d3.utcWeek, strokeWidth: 2,
                     opacity: 0.3, tip: true}),
          regress("week", "min_hr", hrs_min)
        ]
      }))
```

</div>

<div class="card">

```js
      lazyResize(width => Plot.plot({
        title: 'Average Heart Rate on Foil',
        width,
        x: {type: "utc"},
        y: {grid: true, label: "heart bpm"},
        marks: [
          Plot.rect(hrs_avg,
                    {x: "week", y1: "min_hr", y2: "max_hr", stroke: "#100", fill: '#c00',
                     interval: d3.utcWeek, strokeWidth: 2,
                     opacity: 0.3, tip: true}),
          regress("week", "min_hr", hrs_avg)
        ]
      }))
```

</div>

</div>

<div class="only-foil">

## Crash Density

```js
const crashes = (await riderFile('crashes.csv').csv({typed: true})).map(d => ({
    ...d,
    ts: new Date(d.ts),
    }));

// Recent enough, I guess
const recently = new Date(Date.now() - 80 * 24 * 60 * 60 * 1000);
const someCrashes = crashes.filter(d => d.ts > recently);
```

Below is a density map of recent crashes to identify hot spots.

<div class="card">${lazyResize(width => renderCrashes(width, someCrashes), {height: 600})}</div>

</div>

<div class="only-heatmap">

## Where I Ride

```js
import {rider} from "./components/data.js";
import {fetchRiderHeatmap, riderHeatmapCard} from "./components/trail-heatmap.js";
const riderHeat = await fetchRiderHeatmap(rider);
```

${riderHeatmapCard(riderHeat, runCsv, {resize})}

</div>

## Starts and Ends

This shows where I start and end my runs.

If you hover over a
beach's arc, it'll highlight the places I've gone from that beach.

<div class="card">${lazyResize(width => renderChord(width, runCsv), {height: 700})}</div>

## All Runs

Every run, downwind or not, newest first, with what was ridden. Click
through to view details.${downwindOnly ? " Only downwinds count toward the stats above." : ""}

```js
// What doesn't apply to a run is blank (dwp #118, relevance.js): foiling
// for an activity without a foil, paddle ups unless a foil downwind.
const tableRuns = allRuns.map(d => {
  const show = runRelevance(d, activityList);
  const name = d.activity ? (activityNames.get(d.activity) || d.activity) : null;
  return {
    ...d,
    activity_name: name && (d.downwind === false ? name : `${name} downwind`),
    distance_on_foil: show.foil ? d.distance_on_foil : null,
    duration_on_foil: show.foil ? d.duration_on_foil : null,
    paddle_up_count: show.foilDownwind ? d.paddle_up_count : null,
  };
});
// The activities this rider has runs of, for the filter.
const ridden = new Set(allRuns.map(d => d.activity));
```

```js
const runsKind = view(Inputs.radio(["All", "Downwind", "Not downwind"], {label: "Runs", value: "All"}));
const runsActivity = view(Inputs.select(
  [null, ...activityList.filter(a => ridden.has(a.slug)).map(a => a.slug)],
  {label: "Activity", format: s => s == null ? "All" : activityNames.get(s) || s}));
```

```js
const shownRuns = tableRuns.filter(d =>
  (runsKind === "All" || (runsKind === "Downwind") === (d.downwind !== false))
  && (runsActivity == null || d.activity === runsActivity));
```

<div class="card">${
lazy(() => responsiveRunsTable(Inputs, htl, beachColor, shownRuns.sort((a, b) => b.ts - a.ts), {
    columns: [
      "date",
      "linkedDate",
      "start_beach",
      "end_beach",
      "distance_km",
      "distance_on_foil",
      "duration_sec",
      "duration_on_foil",
      "max_speed_1k",
      "wind_data",
      "paddle_up_count",
      "foil",
      "activity_name"
    ],
    linkHref: d => `/run.html?id=${d.id}`
  }), {height: 500})
}</div>
