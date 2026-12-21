---
theme: dashboard
title: downwind boards
toc: true
---

```js
// A rider with no runs yet, or a name that isn't a rider, gets its own page.
import {riderGate} from "./components/empty-rider.js";
const gated = await riderGate();
```

# Boards

```js
// Every activity's boards (dwp #121), with the index's picker: one
// activity or All, downwinds only or every outing, each offered only when
// it changes something. The default (SUP foil downwinds for most riders)
// is the page as it was. Foil-only parts hide without a foil.
import * as fmt from "./components/formatters.js";
import {spanSpeed, foilingSpeed} from "./components/speeds.js";
import {fetchMeta, fetchActivities, riderFile} from "./components/data.js";
import {foilColorScale, boardList, boardColorScale} from "./components/foils.js";
import {scopeRuns, scopeRelevance} from "./components/scope.js";
import {scopePicker, keepScopeInUrl, markScope} from "./components/scope-picker.js";

const allRuns = await fetchMeta(() => riderFile('runs.csv'), {all: true});
const activityList = await fetchActivities();
const activityNames = new Map(activityList.map(a => [a.slug, a.name]));
const activityName = s => activityNames.get(s) || s || "Unknown";
```

```js
const scope = view(scopePicker(allRuns, activityName));
```

```js
keepScopeInUrl(scope);
const runCsv = scopeRuns(allRuns, scope.activity, scope.downwindOnly);
const show = scopeRelevance(runCsv, activityList, scope.activity);
markScope(show);
const latestRun = runCsv[runCsv.findIndex(d => d.ts === d3.max(runCsv, d => d.ts))];

const boards = boardList(runCsv);
// Colors from every run, so a board keeps its color whatever is chosen.
const boardColor = boardColorScale(allRuns);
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
  max_dist: d3.max(runCsv, d => d.max_distance),
  longest_run: d3.max(runCsv, d => d.distance_km)
};

totals.foil_time = d3.sum(runCsv, d => d.duration_on_foil);
totals.foil_dist = d3.sum(runCsv, d => d.distance_on_foil) / 1000;
totals.foil_speed = foilSpeedOf(runCsv);
totals.best_foil_speed = bestBy(runCsv, foilSpeed);

totals.max_speed_id = runCsv.find(d => d.max_speed_kmh === totals.max_speed)?.id;
totals.max_speed_1k_id = runCsv.find(d => d.max_speed_1k === totals.max_speed_1k)?.id;
totals.longest_seg_id = runCsv.find(d => d.longest_segment_distance === totals.longest_seg)?.id;
totals.max_dist_id = runCsv.find(d => d.max_distance === totals.max_dist)?.id;
totals.longest_run_id = runCsv.find(d => d.distance_km === totals.longest_run)?.id;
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

const boardStats = new Map(boards.map(f => {
  const rows = runCsv.filter(d => d.board === f);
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
    max_speed: bestOf(rows, "max_speed_kmh"),
    max_speed_1k: bestOf(rows, "max_speed_1k"),
    longest_seg: bestOf(rows, "longest_segment_distance"),
    longest_run: bestOf(rows, "distance_km"),
    max_dist: bestOf(rows, "max_distance"),
    first: d3.min(rows, d => d.ts),
    last: d3.max(rows, d => d.ts)
  }];
}));

function boardBreakdown(items) {
  const sorted = items
    .filter(d => d.value != null)
    .sort((a, b) => d3.descending(a.value, b.value));
  return htl.html`<div class="board-breakdown">${sorted.map(d => htl.html`
    <div class="board-row">
      <span class="board-swatch" style=${`background:${boardColor(d.board)}`}></span>
      <span class="board-name">${d.board}</span>
      <span class="board-value">${d.href ? htl.html`<a href=${d.href}>${d.text}</a>` : d.text}</span>
    </div>`)}</div>`;
}
```

<style>
  .board-breakdown {
    margin-top: 0.6rem;
    padding-top: 0.4rem;
    border-top: solid 1px var(--theme-foreground-faintest);
    display: flex;
    flex-direction: column;
    gap: 0.2rem;
    font-size: 0.7rem;
  }
  .board-row {
    display: flex;
    align-items: center;
    gap: 0.4rem;
    color: var(--theme-foreground-muted);
  }
  .board-swatch {
    display: inline-block;
    width: 0.6rem;
    height: 0.6rem;
    min-width: 0.6rem;
    border-radius: 50%;
  }
  .board-name {
    flex: 1 1 auto;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .board-value {
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  .board-value a {
    color: inherit;
  }
</style>

<div class="grid grid-cols-4">
  <div class="card">
    <h2>Total Sessions</h2>
    <span class="big">${fmt.comma(totals.sessions)}</span>
    ${boardBreakdown(boards.map(f => ({
      board: f, value: boardStats.get(f).sessions, text: fmt.comma(boardStats.get(f).sessions)
    })))}
  </div>
  <div class="card only-foil-downwind">
    <h2>Paddle Ups</h2>
    <span class="big">${fmt.comma(totals.paddle_ups)}</span>
    ${boardBreakdown(boards.map(f => ({
      board: f, value: boardStats.get(f).paddle_ups, text: fmt.comma(boardStats.get(f).paddle_ups)
    })))}
  </div>
  <div class="card">
    <h2>Total Time</h2>
    <span class="big">${fmt.seconds(totals.time)}</span>
    ${boardBreakdown(boards.map(f => ({
      board: f, value: boardStats.get(f).time, text: fmt.seconds(boardStats.get(f).time)
    })))}
  </div>
  <div class="card only-foil">
    <h2>Time on Foil</h2>
    <span class="big">${fmt.seconds(totals.foil_time)}</span>
    ${boardBreakdown(boards.map(f => ({
      board: f, value: boardStats.get(f).foil_time, text: fmt.seconds(boardStats.get(f).foil_time)
    })))}
  </div>
  <div class="card">
    <h2>Distance Traveled</h2>
    <span class="big">${fmt.comma(totals.dist.toFixed(2))} km</span>
    ${boardBreakdown(boards.map(f => ({
      board: f, value: boardStats.get(f).dist, text: fmt.comma(boardStats.get(f).dist.toFixed(2)) + " km"
    })))}
  </div>
  <div class="card only-foil">
    <h2>Distance on Foil</h2>
    <span class="big">${fmt.comma(totals.foil_dist.toFixed(2))} km</span>
    ${boardBreakdown(boards.map(f => ({
      board: f, value: boardStats.get(f).foil_dist, text: fmt.comma(boardStats.get(f).foil_dist.toFixed(2)) + " km"
    })))}
  </div>
  <div class="card only-foil">
    <h2>Longest Continuous Foiling Segment</h2>
    <span class="big">${totals.longest_seg_id ? htl.html`<a href="/run.html?id=${totals.longest_seg_id}">
        ${(totals.longest_seg / 1000).toFixed(2)} km</a>` : ""}</span>
    ${boardBreakdown(boards.map(f => {
      const best = boardStats.get(f).longest_seg;
      return best ? {
        board: f, value: best.longest_segment_distance,
        text: (best.longest_segment_distance / 1000).toFixed(2) + " km",
        href: `/run.html?id=${best.id}`
      } : { board: f, value: null };
    }))}
  </div>
  <div class="card no-foil">
    <h2>Longest Run</h2>
    <span class="big">${htl.html`<a href="/run.html?id=${totals.longest_run_id}">
        ${totals.longest_run.toFixed(2)} km</a>`}</span>
    ${boardBreakdown(boards.map(f => {
      const best = boardStats.get(f).longest_run;
      return best ? {
        board: f, value: best.distance_km,
        text: best.distance_km.toFixed(2) + " km",
        href: `/run.html?id=${best.id}`
      } : { board: f, value: null };
    }))}
  </div>
  <div class="card">
    <h2>Furthest From Land</h2>
    <span class="big">${totals.max_dist_id ? htl.html`<a href="/run.html?id=${totals.max_dist_id}">
        ${(totals.max_dist / 1000).toFixed(2)} km</a>` : "?"}</span>
    ${boardBreakdown(boards.map(f => {
      const best = boardStats.get(f).max_dist;
      return best ? {
        board: f, value: best.max_distance,
        text: (best.max_distance / 1000).toFixed(2) + " km",
        href: `/run.html?id=${best.id}`
      } : { board: f, value: null };
    }))}
  </div>
  <div class="card">
    <h2>Max Speed</h2>
    <span class="big">${htl.html`<a href="/run.html?id=${totals.max_speed_id}">
        ${fmt.speed(totals.max_speed)}</a>`}</span>
    ${boardBreakdown(boards.map(f => {
      const best = boardStats.get(f).max_speed;
      return best ? {
        board: f, value: best.max_speed_kmh,
        text: `${fmt.speed(best.max_speed_kmh)}`,
        href: `/run.html?id=${best.id}`
      } : { board: f, value: null };
    }))}
  </div>
  <div class="card only-foil">
    <h2>Avg Foiling Speed</h2>
    <span class="big">${totals.foil_speed != null ? fmt.speed(totals.foil_speed) : "?"}</span>
    ${boardBreakdown(boards.map(f => {
      const v = boardStats.get(f).foil_speed;
      return { board: f, value: v, text: v != null ? `${fmt.speed(v)}` : "" };
    }))}
  </div>
  <div class="card only-foil">
    <h2>Best Avg Foiling Speed</h2>
    <span class="big">${totals.best_foil_speed ? htl.html`<a href="/run.html?id=${totals.best_foil_speed.id}">
        ${fmt.speed(foilSpeed(totals.best_foil_speed))}</a>` : ""}</span>
    ${boardBreakdown(boards.map(f => {
      const best = boardStats.get(f).best_foil_speed;
      return best ? {
        board: f, value: foilSpeed(best),
        text: `${fmt.speed(foilSpeed(best))}`,
        href: `/run.html?id=${best.id}`
      } : { board: f, value: null };
    }))}
  </div>
  <div class="card">
    <h2>Best km</h2>
    <span class="big">${htl.html`<a href="/run.html?id=${totals.max_speed_1k_id}">
        ${fmt.paceNoUnit(totals.max_speed_1k)}</a>`}</span>
    ${boardBreakdown(boards.map(f => {
      const best = boardStats.get(f).max_speed_1k;
      return best ? {
        board: f, value: best.max_speed_1k,
        text: fmt.paceNoUnit(best.max_speed_1k),
        href: `/run.html?id=${best.id}`
      } : { board: f, value: null };
    }))}
  </div>
</div>

I'm currently riding ${htl.html`<span style="color: ${boardColor(latestRun.board)}">${latestRun.board}</span>`},
last taken out ${fmt.relativeTime(latestRun.ts)}.

## Usage Over Time

```js
const boardOutings = d3.rollups(runCsv,
  rows => ({ total: rows.length,
             boardCounts: d3.rollup(rows, v => ({ count: v.length }), d => d.board) }),
  d => d.month
).flatMap(([ts, { total, boardCounts }]) =>
  Array.from(boardCounts, ([board, { count }]) => ({ ts, board, count, total }))
);
```

<div class="card">${
  resize((width) => Plot.plot({
                      title: "Sessions by Month",
                      color: { domain: boards, range: boards.map(f => boardColor(f)), legend: true },
                      width, x: { interval: Plot.utcInterval("month"), label: "" },
                      marks: [
                        Plot.barY(boardOutings,{x:"ts",y:"count", fill: "board",
                                           title: d => `${fmt.mmYYYY(d.ts)}\n${d.board}\n${d.count} ` + (d.count == d.total ? `runs` : `of ${d.total} runs`)})
                      ]
                    })
                    )
}</div>

```js
const boardMiles = boards.flatMap(b => {
  let km = 0;
  return runCsv.filter(d => d.board === b).sort((x, y) => d3.ascending(x.ts, y.ts))
    .map(d => ({ ts: d.ts, board: b, km: (km += d.distance_km) }));
});
const boardFoils = d3.rollups(runCsv.filter(d => d.board),
  v => d3.sum(v, d => d.distance_km), d => d.board, d => d.foil || "unknown"
).flatMap(([board, fs]) => fs.map(([foil, km]) => ({ board, foil, km })));
```

<div class="grid grid-cols-2">
<div class="card">${
  resize((width) => Plot.plot({
    title: "Mileage by Board",
    width, color: { domain: boards, range: boards.map(f => boardColor(f)), legend: true },
    x: { label: "" }, y: { label: "km", grid: true },
    marks: [
      Plot.lineY(boardMiles, { x: "ts", y: "km", stroke: "board", curve: "step-after" }),
      Plot.tip(boardMiles, Plot.pointerX({ x: "ts", y: "km", z: "board",
        title: d => `${d.board}\n${fmt.date(d.ts)}\n${fmt.comma(d.km.toFixed(0))} km` }))
    ]
  }))
}</div>
<div class="card only-foil">${
  resize((width) => Plot.plot({
    title: "Foils Ridden on Each Board (km)",
    width, marginLeft: 160, color: { domain: foilColor.domain(), range: foilColor.range(), unknown: "#999", legend: true },
    x: { label: "km", grid: true }, y: { label: "", domain: boards },
    marks: [
      Plot.barX(boardFoils, { y: "board", x: "km", fill: "foil", sort: { fill: "-x" },
        title: d => `${d.board}\n${d.foil}\n${fmt.comma(d.km.toFixed(0))} km` })
    ]
  }))
}</div>
<div class="card no-foil">${
  resize((width) => Plot.plot({
    title: "Best km by Board (km/h)",
    width, marginLeft: 160,
    x: { label: "km/h", grid: true }, y: { label: "", domain: boards },
    marks: [
      Plot.barX(boards.filter(b => boardStats.get(b).max_speed_1k), {
        y: b => b, x: b => boardStats.get(b).max_speed_1k.max_speed_1k, fill: b => boardColor(b),
        title: b => `${b}\n${fmt.paceNoUnit(boardStats.get(b).max_speed_1k.max_speed_1k)}` })
    ]
  }))
}</div>
</div>

## By Board

<div class="card">${
Inputs.table(
  boards.map(f => {
    const s = boardStats.get(f);
    return {
      board: f,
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
      first: s.first,
      last: s.last
    };
  }).sort((a, b) => d3.descending(a.sessions, b.sessions)),
  {
    columns: [
      "board", "sessions", "time", "dist", ...(show.foilDownwind ? ["paddle_ups"] : []), "avg_speed",
      "max_speed", "max_speed_1k", ...(show.foil ? ["longest_seg"] : []), "max_dist",
      ...(show.foil ? ["pct_dist_on_foil"] : []), "first", "last"
    ],
    header: {
      board: "Board",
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
      first: "First Used",
      last: "Last Used"
    },
    format: {
      board: d => htl.html`<span style="color: ${boardColor(d)}">${d}</span>`,
      time: fmt.seconds,
      dist: d => d.toFixed(2),
      avg_speed: d => d ? `${fmt.speed(d)}` : "?",
      max_speed: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${fmt.speed(d.v)}</a>` : "?",
      max_speed_1k: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${fmt.paceNoUnit(d.v)}</a>` : "?",
      longest_seg: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${(d.v / 1000).toFixed(2)} km</a>` : "?",
      max_dist: d => d.v != null ? htl.html`<a href="/run.html?id=${d.id}">${(d.v / 1000).toFixed(2)} km</a>` : "?",
      pct_dist_on_foil: d => d ? `${(d * 100).toFixed(0)}%` : "?",
      first: fmt.date,
      last: fmt.date
    }
  }
)
}</div>
