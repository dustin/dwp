---
theme: dashboard
title: downwind course
toc: false
---

```js
// A rider with no runs yet, or a name that isn't a rider, gets its own page.
import {riderGate} from "./components/empty-rider.js";
const gated = await riderGate();
```

```js
// One course (dwp #147): course.html?start=Maliko&end=Kahului+Harbor, the
// start beach's start line to the end beach's finish line (#138). What the
// apps' course page has (best, median, runs, the times graph), plus the
// lines on a map and the runs to tick for compare.
import * as fmt from "./components/formatters.js";
import {fetchMeta, fetchActivities, riderFile, fetchRun, fetchBeachLines, courseLinesFor} from "./components/data.js";
import {courses, courseName, courseGraph, standing, median, clock, diff} from "./components/courses.js";
import {renderRun} from "./components/map.js";
import {scopeRuns} from "./components/scope.js";
import {scopePicker, keepScopeInUrl} from "./components/scope-picker.js";

const params = new URLSearchParams(location.search);
const start = params.get("start"), end = params.get("end");
const allRuns = await fetchMeta(() => riderFile('runs.csv'), {all: true});
const onCourse = allRuns.filter(d => d.course_sec != null && d.start_beach === start && d.end_beach === end);
const activityList = await fetchActivities();
const activityNames = new Map(activityList.map(a => [a.slug, a.name]));
const activityName = s => activityNames.get(s) || s || "Unknown";
```

# ${courseName(start ?? "?", end ?? "?")}

```js
const scope = view(scopePicker(onCourse, activityName));
```

```js
keepScopeInUrl(scope);
const course = courses(scopeRuns(onCourse, scope.activity, scope.downwindOnly))[0] ?? null;
const bestRun = course?.runs[0];
const runHref = r => `run.html?id=${r.id}`;
```

<div>${course ? "" : html`<div class="card"><p>No times on this course yet. <a href="courses.html">All courses</a></p></div>`}</div>

<div class="grid grid-cols-3">${course ? [
  html`<a class="card stat" href=${runHref(bestRun)}><h2>Best</h2><span class="big">${clock(course.best)}</span><div class="sub">${fmt.date(bestRun.ts)}${bestRun.foil ? ` · ${bestRun.foil}` : ""}</div></a>`,
  html`<div class="card stat"><h2>Median</h2><span class="big">${clock(course.median)}</span><div class="sub">all runs${course.runs.length > 15 ? `; last 15: ${clock(median(course.byDate.slice(-15).map(r => r.course_sec)))}` : ""}</div></div>`,
  html`<div class="card stat"><h2>Runs</h2><span class="big">${fmt.comma(course.runs.length)}</span><div class="sub">since ${fmt.date(course.byDate[0].ts)}</div></div>`,
] : ""}</div>

```js
const lines = course ? courseLinesFor(await fetchBeachLines(), bestRun) : [];
const bestTrack = course ? fetchRun(bestRun).catch(() => null) : null;
```

<div class="grid grid-cols-2 course-row">${course ? [
  html`<div class="card"><h2>Times</h2>${resize(width => courseGraph(Plot, [{name: "", course, href: runHref}], {width, height: 300, date: fmt.date}))}
    <div class="sub">Each dot is a run; point at one to see it, click to open it. Lower is faster. Line: median of the last 15 runs. Slower than the axis top sits on its edge (▲). Orange: the best.</div></div>`,
  html`<div class="card"><h2>Start and finish lines</h2>${bestTrack ? resize(width => renderRun(width, [bestTrack], [], {courseLines: lines})) : ""}
    <div class="sub">With the best run's track.</div></div>`,
] : ""}</div>

```js
// The runs, fastest first; tick two to open them in compare.
const rows = course ? course.runs.map(r => {
  const s = standing(course, r);
  return {run: r, rank: s.rank, date: r.ts, time: r.course_sec, vsBest: s.vsBest, vsMedian: s.vsMedian,
          foil: r.foil ?? "", board: r.board ?? ""};
}) : [];
const table = Inputs.table(rows, {
  columns: ["rank", "date", "time", "vsBest", "vsMedian", "foil", "board"],
  header: {rank: "#", date: "Date", time: "Time", vsBest: "vs best", vsMedian: "vs median", foil: "Foil", board: "Board"},
  format: {
    date: (d, i, data) => html`<a href=${runHref(data[i].run)}>${fmt.date(d)}</a>`,
    time: clock,
    vsBest: v => v === 0 ? "best" : diff(v),
    vsMedian: diff,
  },
  align: {rank: "right", time: "right", vsBest: "right", vsMedian: "right"},
  width: {rank: 40},
  required: false,
  rows: 20,
  maxWidth: 2000,
});
```

```js
const picked = Generators.input(table);
```

```js
// Compare takes two runs, faster first (its Course Time card shows the gap).
const two = picked.length === 2 ? [...picked].sort((a, b) => a.time - b.time) : null;
const compareLink = two
  ? html`<a class="compare-btn" href=${`compare.html?id1=${two[0].run.id}&id2=${two[1].run.id}`}>Compare these two</a>`
  : html`<span class="compare-btn off">Compare</span><span class="sub"> ${picked.length > 2 ? "Compare takes two runs: untick some." : "Tick two runs to compare them."}</span>`;
```

<div class="card"><h2>Runs, fastest first</h2>
<div class="compare-row">${compareLink}</div>
${table}
</div>

<style>
  .stat { text-decoration: none; color: inherit; }
  .stat .sub, .sub { color: var(--theme-foreground-muted); font-size: 0.85rem; }
  .course-row { grid-template-columns: 3fr 2fr; }
  @media (max-width: 900px) { .course-row { grid-template-columns: 1fr; } }
  .compare-row { margin: 0.2rem 0 0.6rem; }
  .compare-btn { display: inline-block; background: var(--theme-foreground-focus); color: var(--theme-background); border-radius: 6px; padding: 0.3rem 0.8rem; font-size: 0.85rem; text-decoration: none; }
  .compare-btn.off { background: var(--theme-foreground-faint); }
</style>
