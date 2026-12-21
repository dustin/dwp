---
theme: dashboard
title: downwind equipment
toc: true
---

```js
// A rider with no runs yet, or a name that isn't a rider, gets its own page.
import {riderGate} from "./components/empty-rider.js";
const gated = await riderGate();
```

# Equipment

```js
// Every foil activity's foils (dwp #121), with the index's picker limited
// to activities that ride a foil: one or All, downwinds only or every
// outing, each offered only when it changes something. The default is
// the page as it was. Paddle ups and foiling heart rate are downwind
// figures and hide otherwise.
import * as fmt from "./components/formatters.js";
import {spanSpeed, foilingSpeed} from "./components/speeds.js";
import {fetchMeta, fetchActivities, riderFile} from "./components/data.js";
import {foilList, foilColorScale} from "./components/foils.js";
import {scopeRuns, scopeRelevance} from "./components/scope.js";
import {scopePicker, keepScopeInUrl, markScope} from "./components/scope-picker.js";

const activityList = await fetchActivities();
const takesFoil = s => activityList.find(a => a.slug === s)?.kinds.includes("foil") ?? true;
const allRuns = (await fetchMeta(() => riderFile('runs.csv'), {all: true})).filter(d => takesFoil(d.activity));
const activityNames = new Map(activityList.map(a => [a.slug, a.name]));
const activityName = s => activityNames.get(s) || s || "Unknown";
```

```js
// A rider with no foil runs: say so, and hide the rest of the page.
document.documentElement.classList.toggle("no-foil-runs", !allRuns.length);
if (!allRuns.length) display(html`<p class="no-foil-note">No foil runs yet. Your <a href="boards.html">boards</a> and <a href="activities.html">activities</a> have everything else.</p>`);
const scope = view(scopePicker(allRuns, activityName));
```

<style>
  .no-foil-runs #observablehq-main > :not(h1):not(:has(.no-foil-note)) { display: none; }
</style>

```js
keepScopeInUrl(scope);
const runCsv = scopeRuns(allRuns, scope.activity, scope.downwindOnly);
const show = scopeRelevance(runCsv, activityList, scope.activity);
markScope(show);
const latestRun = runCsv[runCsv.findIndex(d => d.ts === d3.max(runCsv, d => d.ts))];

const foils = foilList(runCsv);
// Colors from every run, so a foil keeps its color whatever is chosen.
const foilColor = foilColorScale(allRuns);
```

```js
const totals = {
  sessions: runCsv.length,
  time: d3.sum(runCsv, d => d.duration_sec),
  dist: d3.sum(runCsv, d => d.distance_km),
  paddle_ups: d3.sum(runCsv, d => d.paddle_up_count),
  max_speed: d3.max(runCsv, d => d.max_speed_kmh),
  max_speed_1k: d3.max(runCsv, d => d.max_speed_1k),
  longest_seg: d3.max(runCsv, d => d.longest_segment_distance),
  max_dist: d3.max(runCsv, d => d.max_distance)
};

totals.foil_time = d3.sum(runCsv, d => d.duration_on_foil);
totals.foil_dist = d3.sum(runCsv, d => d.distance_on_foil) / 1000;
totals.foil_speed = foilSpeedOf(runCsv);
totals.best_foil_speed = bestBy(runCsv, foilSpeed);
totals.avg_hr = d3.mean(runCsv, avgHr);
totals.pct_dist_on_foil = d3.mean(runCsv, d => d.pct_dist_on_foil);
totals.min_hr = lowestBy(runCsv, minHr);
totals.min_avg_hr = lowestBy(runCsv, avgHr);

totals.max_speed_id = runCsv.find(d => d.max_speed_kmh === totals.max_speed)?.id;
totals.max_speed_1k_id = runCsv.find(d => d.max_speed_1k === totals.max_speed_1k)?.id;
totals.longest_seg_id = runCsv.find(d => d.longest_segment_distance === totals.longest_seg)?.id;
totals.max_dist_id = runCsv.find(d => d.max_distance === totals.max_dist)?.id;
```

```js
function bestOf(rows, field) {
  return rows.reduce((best, d) => (d[field] > (best?.[field] ?? -Infinity) ? d : best), null);
}

// Average speed while up on foil, km/h (speeds.js): one run's, or a set of
// runs' together, all their distance on foil over all their time on it.
const foilSpeed = d => foilingSpeed(d) ?? undefined;
const foilSpeedOf = rows => spanSpeed(d3.sum(rows, d => d.distance_on_foil), d3.sum(rows, d => d.duration_on_foil));

function bestBy(rows, f) {
  return rows.reduce((best, d) => (f(d) > (best ? f(best) : -Infinity) ? d : best), null);
}

// Foiling heart rate per run (db run_foiling_hr: over 15 km/h, stale
// readings left out). Runs without heart rate have none.
const avgHr = d => d.avg_foiling_hr > 0 ? d.avg_foiling_hr : undefined;
const minHr = d => d.min_foiling_hr > 0 ? d.min_foiling_hr : undefined;

function lowestBy(rows, f) {
  return rows.reduce((low, d) => (f(d) != null && f(d) < (low ? f(low) : Infinity) ? d : low), null);
}

const foilStats = new Map(foils.map(f => {
  const rows = runCsv.filter(d => d.foil === f);
  return [f, {
    sessions: rows.length,
    time: d3.sum(rows, d => d.duration_sec),
    dist: d3.sum(rows, d => d.distance_km),
    paddle_ups: d3.sum(rows, d => d.paddle_up_count),
    avg_speed: d3.mean(rows, d => d.avg_speed_kmh),
    pct_dist_on_foil: d3.mean(rows, d => d.pct_dist_on_foil),
    foil_time: d3.sum(rows, d => d.duration_on_foil),
    foil_dist: d3.sum(rows, d => d.distance_on_foil) / 1000,
    foil_speed: foilSpeedOf(rows),
    best_foil_speed: bestBy(rows, foilSpeed),
    avg_hr: d3.mean(rows, avgHr),
    min_hr: lowestBy(rows, minHr),
    min_avg_hr: lowestBy(rows, avgHr),
    max_speed: bestOf(rows, "max_speed_kmh"),
    max_speed_1k: bestOf(rows, "max_speed_1k"),
    longest_seg: bestOf(rows, "longest_segment_distance"),
    max_dist: bestOf(rows, "max_distance"),
    first: d3.min(rows, d => d.ts),
    last: d3.max(rows, d => d.ts)
  }];
}));

function foilBreakdown(items, order = d3.descending) {
  const sorted = items
    .filter(d => d.value != null)
    .sort((a, b) => order(a.value, b.value));
  return htl.html`<div class="foil-breakdown">${sorted.map(d => htl.html`
    <div class="foil-row">
      <span class="foil-swatch" style=${`background:${foilColor(d.foil)}`}></span>
      <span class="foil-name">${d.foil}</span>
      <span class="foil-value">${d.href ? htl.html`<a href=${d.href}>${d.text}</a>` : d.text}</span>
    </div>`)}</div>`;
}
```

<style>
  .foil-breakdown {
    margin-top: 0.6rem;
    padding-top: 0.4rem;
    border-top: solid 1px var(--theme-foreground-faintest);
    display: flex;
    flex-direction: column;
    gap: 0.2rem;
    font-size: 0.7rem;
  }
  .foil-row {
    display: flex;
    align-items: center;
    gap: 0.4rem;
    color: var(--theme-foreground-muted);
  }
  .foil-swatch {
    display: inline-block;
    width: 0.6rem;
    height: 0.6rem;
    min-width: 0.6rem;
    border-radius: 50%;
  }
  .foil-name {
    flex: 1 1 auto;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .foil-value {
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  .foil-value a {
    color: inherit;
  }
</style>

<div class="grid grid-cols-4">
  <div class="card">
    <h2>Total Sessions</h2>
    <span class="big">${fmt.comma(totals.sessions)}</span>
    ${foilBreakdown(foils.map(f => ({
      foil: f, value: foilStats.get(f).sessions, text: fmt.comma(foilStats.get(f).sessions)
    })))}
  </div>
  <div class="card only-foil-downwind">
    <h2>Paddle Ups</h2>
    <span class="big">${fmt.comma(totals.paddle_ups)}</span>
    ${foilBreakdown(foils.map(f => ({
      foil: f, value: foilStats.get(f).paddle_ups, text: fmt.comma(foilStats.get(f).paddle_ups)
    })))}
  </div>
  <div class="card">
    <h2>Total Time</h2>
    <span class="big">${fmt.seconds(totals.time)}</span>
    ${foilBreakdown(foils.map(f => ({
      foil: f, value: foilStats.get(f).time, text: fmt.seconds(foilStats.get(f).time)
    })))}
  </div>
  <div class="card">
    <h2>Time on Foil</h2>
    <span class="big">${fmt.seconds(totals.foil_time)}</span>
    ${foilBreakdown(foils.map(f => ({
      foil: f, value: foilStats.get(f).foil_time, text: fmt.seconds(foilStats.get(f).foil_time)
    })))}
  </div>
  <div class="card">
    <h2>Distance Traveled</h2>
    <span class="big">${fmt.comma(totals.dist.toFixed(2))} km</span>
    ${foilBreakdown(foils.map(f => ({
      foil: f, value: foilStats.get(f).dist, text: fmt.comma(foilStats.get(f).dist.toFixed(2)) + " km"
    })))}
  </div>
  <div class="card">
    <h2>Distance on Foil</h2>
    <span class="big">${fmt.comma(totals.foil_dist.toFixed(2))} km</span>
    ${foilBreakdown(foils.map(f => ({
      foil: f, value: foilStats.get(f).foil_dist, text: fmt.comma(foilStats.get(f).foil_dist.toFixed(2)) + " km"
    })))}
  </div>
  <div class="card">
    <h2>Longest Continuous Foiling Segment</h2>
    <span class="big">${totals.longest_seg_id ? htl.html`<a href="/run.html?id=${totals.longest_seg_id}">
        ${(totals.longest_seg / 1000).toFixed(2)} km</a>` : "?"}</span>
    ${foilBreakdown(foils.map(f => {
      const best = foilStats.get(f).longest_seg;
      return best ? {
        foil: f, value: best.longest_segment_distance,
        text: (best.longest_segment_distance / 1000).toFixed(2) + " km",
        href: `/run.html?id=${best.id}`
      } : { foil: f, value: null };
    }))}
  </div>
  <div class="card">
    <h2>Furthest From Land</h2>
    <span class="big">${totals.max_dist_id ? htl.html`<a href="/run.html?id=${totals.max_dist_id}">
        ${(totals.max_dist / 1000).toFixed(2)} km</a>` : "?"}</span>
    ${foilBreakdown(foils.map(f => {
      const best = foilStats.get(f).max_dist;
      return best ? {
        foil: f, value: best.max_distance,
        text: (best.max_distance / 1000).toFixed(2) + " km",
        href: `/run.html?id=${best.id}`
      } : { foil: f, value: null };
    }))}
  </div>
  <div class="card">
    <h2>Max Speed</h2>
    <span class="big">${htl.html`<a href="/run.html?id=${totals.max_speed_id}">
        ${fmt.speed(totals.max_speed)}</a>`}</span>
    ${foilBreakdown(foils.map(f => {
      const best = foilStats.get(f).max_speed;
      return best ? {
        foil: f, value: best.max_speed_kmh,
        text: `${fmt.speed(best.max_speed_kmh)}`,
        href: `/run.html?id=${best.id}`
      } : { foil: f, value: null };
    }))}
  </div>
  <div class="card">
    <h2>Avg Foiling Speed</h2>
    <span class="big">${totals.foil_speed != null ? fmt.speed(totals.foil_speed) : "?"}</span>
    ${foilBreakdown(foils.map(f => {
      const v = foilStats.get(f).foil_speed;
      return { foil: f, value: v, text: v != null ? `${fmt.speed(v)}` : "" };
    }))}
  </div>
  <div class="card">
    <h2>Best Avg Foiling Speed</h2>
    <span class="big">${totals.best_foil_speed ? htl.html`<a href="/run.html?id=${totals.best_foil_speed.id}">
        ${fmt.speed(foilSpeed(totals.best_foil_speed))}</a>` : "?"}</span>
    ${foilBreakdown(foils.map(f => {
      const best = foilStats.get(f).best_foil_speed;
      return best ? {
        foil: f, value: foilSpeed(best),
        text: `${fmt.speed(foilSpeed(best))}`,
        href: `/run.html?id=${best.id}`
      } : { foil: f, value: null };
    }))}
  </div>
  <div class="card">
    <h2>Best km</h2>
    <span class="big">${htl.html`<a href="/run.html?id=${totals.max_speed_1k_id}">
        ${fmt.paceNoUnit(totals.max_speed_1k)}</a>`}</span>
    ${foilBreakdown(foils.map(f => {
      const best = foilStats.get(f).max_speed_1k;
      return best ? {
        foil: f, value: best.max_speed_1k,
        text: fmt.paceNoUnit(best.max_speed_1k),
        href: `/run.html?id=${best.id}`
      } : { foil: f, value: null };
    }))}
  </div>
  <div class="card">
    <h2>Avg % of Distance on Foil</h2>
    <span class="big">${totals.pct_dist_on_foil != null ? `${(totals.pct_dist_on_foil * 100).toFixed(0)}%` : "—"}</span>
    ${foilBreakdown(foils.map(f => {
      const v = foilStats.get(f).pct_dist_on_foil;
      return { foil: f, value: v, text: v != null ? `${(v * 100).toFixed(0)}%` : "" };
    }))}
  </div>
  <div class="card only-foil-downwind">
    <h2>Avg Foiling Heart Rate</h2>
    <span class="big">${totals.avg_hr != null ? fmt.hr(totals.avg_hr) : "—"}</span>
    ${foilBreakdown(foils.map(f => {
      const v = foilStats.get(f).avg_hr;
      return { foil: f, value: v, text: v != null ? fmt.hr(v) : "" };
    }), d3.ascending)}
  </div>
  <div class="card only-foil-downwind">
    <h2>Lowest Foiling Heart Rate</h2>
    <span class="big">${totals.min_hr ? htl.html`<a href="/run.html?id=${totals.min_hr.id}">
        ${fmt.hr(totals.min_hr.min_foiling_hr)}</a>` : "—"}</span>
    ${foilBreakdown(foils.map(f => {
      const low = foilStats.get(f).min_hr;
      return low ? {
        foil: f, value: low.min_foiling_hr,
        text: fmt.hr(low.min_foiling_hr),
        href: `/run.html?id=${low.id}`
      } : { foil: f, value: null };
    }), d3.ascending)}
  </div>
  <div class="card only-foil-downwind">
    <h2>Lowest Avg Foiling Heart Rate</h2>
    <span class="big">${totals.min_avg_hr ? htl.html`<a href="/run.html?id=${totals.min_avg_hr.id}">
        ${fmt.hr(totals.min_avg_hr.avg_foiling_hr)}</a>` : "—"}</span>
    ${foilBreakdown(foils.map(f => {
      const low = foilStats.get(f).min_avg_hr;
      return low ? {
        foil: f, value: low.avg_foiling_hr,
        text: fmt.hr(low.avg_foiling_hr),
        href: `/run.html?id=${low.id}`
      } : { foil: f, value: null };
    }), d3.ascending)}
  </div>
</div>

I'm currently riding ${htl.html`<span style="color: ${foilColor(latestRun.foil)}">${latestRun.foil}</span>`},
last taken out ${fmt.relativeTime(latestRun.ts)}.

## Usage Over Time

```js
const foilOutings = d3.rollups(runCsv,
  rows => ({ total: rows.length,
             foilCounts: d3.rollup(rows, v => ({ count: v.length }), d => d.foil) }),
  d => d.month
).flatMap(([ts, { total, foilCounts }]) =>
  Array.from(foilCounts, ([foil, { count }]) => ({ ts, foil, count, total }))
);
```

<div class="card">${
  resize((width) => Plot.plot({
                      title: "Sessions by Month",
                      color: { domain: foils, range: foils.map(f => foilColor(f)), legend: true },
                      width, x: { interval: Plot.utcInterval("month"), label: "" },
                      marks: [
                        Plot.barY(foilOutings,{x:"ts",y:"count", fill: "foil",
                                           title: d => `${fmt.mmYYYY(d.ts)}\n${d.foil}\n${d.count} ` + (d.count == d.total ? `runs` : `of ${d.total} runs`)})
                      ]
                    })
                    )
}</div>

## By Foil

<div class="card">${
Inputs.table(
  foils.map(f => {
    const s = foilStats.get(f);
    return {
      foil: f,
      sessions: s.sessions,
      time: s.time,
      dist: s.dist,
      paddle_ups: s.paddle_ups,
      avg_speed: s.avg_speed,
      max_speed: { v: s.max_speed?.max_speed_kmh, id: s.max_speed?.id },
      max_speed_1k: { v: s.max_speed_1k?.max_speed_1k, id: s.max_speed_1k?.id },
      longest_seg: { v: s.longest_seg?.longest_segment_distance, id: s.longest_seg?.id },
      max_dist: { v: s.max_dist?.max_distance, id: s.max_dist?.id },
      pct_dist_on_foil: s.pct_dist_on_foil,
      avg_hr: s.avg_hr,
      min_hr: { v: s.min_hr?.min_foiling_hr, id: s.min_hr?.id },
      min_avg_hr: { v: s.min_avg_hr?.avg_foiling_hr, id: s.min_avg_hr?.id },
      first: s.first,
      last: s.last
    };
  }).sort((a, b) => d3.descending(a.sessions, b.sessions)),
  {
    columns: [
      "foil", "sessions", "time", "dist", ...(show.foilDownwind ? ["paddle_ups"] : []), "avg_speed",
      "max_speed", "max_speed_1k", "longest_seg", "max_dist",
      "pct_dist_on_foil", ...(show.foilDownwind ? ["avg_hr", "min_hr", "min_avg_hr"] : []), "first", "last"
    ],
    header: {
      foil: "Foil",
      sessions: "Sessions",
      time: "Total Time",
      dist: "Distance (km)",
      paddle_ups: "Paddle Ups",
      avg_speed: "Avg Speed",
      max_speed: "Max Speed",
      max_speed_1k: "Best km",
      longest_seg: "Longest Segment",
      max_dist: "Furthest Land",
      pct_dist_on_foil: "Avg % on Foil",
      avg_hr: "Avg Foiling HR",
      min_hr: "Lowest Foiling HR",
      min_avg_hr: "Lowest Avg Foiling HR",
      first: "First Used",
      last: "Last Used"
    },
    format: {
      foil: d => htl.html`<span style="color: ${foilColor(d)}">${d}</span>`,
      time: fmt.seconds,
      dist: d => d.toFixed(2),
      avg_speed: d => d ? `${fmt.speed(d)}` : "?",
      max_speed: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${fmt.speed(d.v)}</a>` : "?",
      max_speed_1k: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${fmt.paceNoUnit(d.v)}</a>` : "?",
      longest_seg: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${(d.v / 1000).toFixed(2)} km</a>` : "?",
      max_dist: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${(d.v / 1000).toFixed(2)} km</a>` : "?",
      pct_dist_on_foil: d => d ? `${(d * 100).toFixed(0)}%` : "?",
      avg_hr: d => d != null ? fmt.hr(d) : "?",
      min_hr: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${fmt.hr(d.v)}</a>` : "?",
      min_avg_hr: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${fmt.hr(d.v)}</a>` : "?",
      first: fmt.date,
      last: fmt.date
    }
  }
)
}</div>
