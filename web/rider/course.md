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
import {runViewer} from "./components/run-viewer.js";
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
  html`<div class="card"><h2>Start and finish lines</h2>${bestTrack?.some(d => d.lat != null) ? runViewer([bestRun], [bestTrack.filter(d => d.lat != null && d.lon != null)], {inline: true, courseLines: lines}) : ""}
    <div class="sub">With the best run's track.</div></div>`,
] : ""}</div>

```js
// The runs, fastest first; tick two to open them in compare.
const rows = course ? course.runs.map(r => {
  const s = standing(course, r);
  return {run: r, rank: s.rank, date: r.ts, time: r.course_sec, vsBest: s.vsBest, vsMedian: s.vsMedian,
          foil: r.foil ?? "", board: r.board ?? ""};
}) : [];
// Its own list rather than Inputs.table, so it works on a phone: each run
// one row with a tick box; below 640 px the foil and board drop to a second
// line. Its value is the ticked rows, for the Compare button.
const table = (() => {
  const picked = new Set();
  const root = html`<div class="course-runs"></div>`;
  const head = html`<div class="cr-row cr-head"><span></span><span class="cr-rank">#</span><span class="cr-date">Date</span>
    <span class="cr-time">Time</span><span class="cr-best">vs best</span><span class="cr-med">vs median</span><span class="cr-gear">Foil · Board</span></div>`;
  const list = html`<div></div>`;
  const more = html`<button type="button" class="cr-more"></button>`;
  const PAGE = 25;
  let shown = 0;
  const row = d => {
    const box = html`<input type="checkbox" aria-label=${`Pick the run on ${fmt.date(d.date)}`}>`;
    box.onchange = () => {
      box.checked ? picked.add(d) : picked.delete(d);
      root.value = rows.filter(r => picked.has(r));
      root.dispatchEvent(new Event("input", {bubbles: true}));
    };
    return html`<label class="cr-row">${box}<span class="cr-rank">${d.rank}</span>
      <span class="cr-date"><a href=${runHref(d.run)} onclick=${e => e.stopPropagation()}>${fmt.date(d.date)}</a></span>
      <span class="cr-time">${clock(d.time)}</span>
      <span class="cr-best">${d.vsBest === 0 ? "best" : diff(d.vsBest)}</span>
      <span class="cr-med">${diff(d.vsMedian)}</span>
      <span class="cr-gear">${[d.foil, d.board].filter(Boolean).join(" · ")}</span></label>`;
  };
  const showMore = () => {
    list.append(...rows.slice(shown, shown + PAGE).map(row));
    shown = Math.min(rows.length, shown + PAGE);
    more.textContent = `Show more (${rows.length - shown} left)`;
    more.style.display = shown < rows.length ? "" : "none";
  };
  more.onclick = showMore;
  showMore();
  root.value = [];
  root.append(head, list, more);
  return root;
})();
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
  .course-runs { font-variant-numeric: tabular-nums; }
  .cr-row { display: grid; grid-template-columns: 1.5rem 2.5rem 7rem 5rem 5rem 5.5rem 1fr; gap: 0.5rem; align-items: center;
            padding: 0.35rem 0.25rem; border-bottom: 1px solid var(--theme-foreground-faintest); cursor: pointer; }
  .cr-row:has(input:checked) { background: var(--theme-foreground-faintest); }
  .cr-head { font-weight: 600; font-size: 0.85rem; cursor: default; }
  .cr-rank, .cr-time, .cr-best, .cr-med { text-align: right; }
  .cr-gear { color: var(--theme-foreground-muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .cr-row input { width: 1.1rem; height: 1.1rem; margin: 0; }
  .cr-more { margin-top: 0.6rem; }
  @media (max-width: 640px) {
    .cr-row { grid-template-columns: 1.5rem 2rem 1fr auto auto; grid-template-areas: "box rank date time best" "box rank gear gear gear";
              row-gap: 0.1rem; padding: 0.5rem 0.25rem; }
    .cr-row > input { grid-area: box; } .cr-rank { grid-area: rank; } .cr-date { grid-area: date; } .cr-time { grid-area: time; font-weight: 600; }
    .cr-best { grid-area: best; min-width: 3.5rem; } .cr-gear { grid-area: gear; font-size: 0.8rem; } .cr-med { display: none; }
    .cr-head .cr-gear { display: none; }
  }
  .compare-row { margin: 0.2rem 0 0.6rem; position: sticky; top: 0; z-index: 1; background: var(--theme-background-alt); padding: 0.3rem 0; }
  a.compare-btn, a.compare-btn:visited, a.compare-btn:hover, .compare-btn { display: inline-block; background: var(--theme-foreground-focus); color: #fff; border-radius: 6px; padding: 0.3rem 0.8rem; font-size: 0.85rem; text-decoration: none; }
  .compare-btn.off { background: var(--theme-foreground-faint); }
</style>
