---
theme: dashboard
title: Rider vs rider
toc: false
---

```js
import * as fmt from "./components/formatters.js";
import {spanSpeed} from "./components/speeds.js";
import * as hst from "./components/hst.js";
import {fetchMeta, riderFile, ridersWith} from "./components/data.js";
import {categories, computeAchievements} from "./components/achievements.js";
import {DEFAULT_ACTIVITY} from "./components/scope.js";
import {courses, courseGraph, median, clock as courseClock} from "./components/courses.js";

// ?a=dustin&b=walter picks the two riders; the pickers below rewrite the URL
// in place so the comparison can be shared.
const params = new URLSearchParams(location.search);
const versusRiders = await ridersWith("versus");
const RIDERS = versusRiders.map(r => r.rider);
const pick = (key, fallback) => RIDERS.includes(params.get(key)) ? params.get(key) : fallback;
const riderName = slug => versusRiders.find(r => r.rider === slug).name;
```

```js
const pickAInput = Inputs.select(RIDERS, {value: pick("a", RIDERS[0]), format: riderName});
const pickA = Generators.input(pickAInput);
```

```js
const pickBInput = Inputs.select(RIDERS, {value: pick("b", RIDERS[1]), format: riderName});
const pickB = Generators.input(pickBInput);
```

```js
{
  const q = new URLSearchParams(location.search);
  q.set("a", pickA);
  q.set("b", pickB);
  history.replaceState(null, "", `?${q}`);
}
```

```js
// SUP foil downwinds only (dwp #122): records are per activity, and this
// page compares downwinders.
const [runsA, runsB] = await Promise.all([pickA, pickB].map(slug =>
  fetchMeta(() => riderFile("runs.csv", slug))
    .then(runs => runs.filter(d => (d.activity ?? DEFAULT_ACTIVITY) === DEFAULT_ACTIVITY))
    .catch(() => [])));
```

```js
const now = new Date();
const thisYear = hst.year(now);
const since90 = hst.timeDay.offset(hst.timeDay(now), -90);
const route = d => d.end_beach && d.end_beach !== d.start_beach ? `${d.start_beach} → ${d.end_beach}` : d.start_beach;

// The rider's standing best in each achievement category (the same ones the
// rider site's achievements page tracks), as {value, run}. Per-region
// categories collapse to the best anywhere; milestones and events are left
// out since they aren't bests.
const recordCategories = categories.filter(c => !c.event && !c.allOnly && c.key !== "odometer");
function bestRecords(runs) {
  const records = computeAchievements(runs).flatMap(a => a.records).filter(r => !r.matched);
  return new Map(recordCategories.map(c => [c.key,
    d3.greatest(records.filter(r => r.category === c), r => c.score(r.value))]));
}

function averages(runs) {
  const hr = runs.filter(d => d.avg_foiling_hr > 0), minHr = runs.filter(d => d.min_foiling_hr > 0);
  const foiled = runs.filter(d => d.duration_on_foil > 0);
  return {
    speed: d3.mean(runs, d => d.avg_speed_kmh),
    foilSpeed: spanSpeed(d3.sum(foiled, d => d.distance_on_foil), d3.sum(foiled, d => d.duration_on_foil)),
    topSpeed: d3.mean(runs, d => d.max_speed_kmh),
    km: d3.mean(runs, d => d.distance_km),
    onFoil: d3.sum(runs, d => d.distance_on_foil) / 1000 / d3.sum(runs, d => d.distance_km),
    segment: d3.mean(runs, d => d.longest_segment_distance),
    paddleUps: d3.mean(runs, d => d.paddle_up_count),
    hr: d3.mean(hr, d => d.avg_foiling_hr), minHr: d3.mean(minHr, d => d.min_foiling_hr),
    wind: d3.mean(runs.filter(d => d.avg_wavg != null), d => d.avg_wavg)
  };
}

function summarize(slug, runs) {
  const year = runs.filter(d => hst.year(d.ts) === thisYear);
  const recent = runs.filter(d => d.ts >= since90);
  const best = f => d3.greatest(runs.filter(d => d[f] != null && !isNaN(d[f])), d => d[f]);
  const spots = d3.rollups(runs, v => v.length, route).sort((a, b) => d3.descending(a[1], b[1]));
  return {
    slug, name: riderName(slug), runs,
    first: d3.least(runs, d => d.ts), latest: d3.greatest(runs, d => d.ts),
    total: {n: runs.length, km: d3.sum(runs, d => d.distance_km), h: d3.sum(runs, d => d.duration_sec) / 3600,
      foilKm: d3.sum(runs, d => d.distance_on_foil) / 1000, foilH: d3.sum(runs, d => d.duration_on_foil) / 3600,
      paddleUps: d3.sum(runs, d => d.paddle_up_count), avgKm: d3.mean(runs, d => d.distance_km),
      onFoil: d3.sum(runs, d => d.distance_on_foil) / 1000 / d3.sum(runs, d => d.distance_km)},
    year: {n: year.length, km: d3.sum(year, d => d.distance_km), h: d3.sum(year, d => d.duration_sec) / 3600,
      foilKm: d3.sum(year, d => d.distance_on_foil) / 1000, foilH: d3.sum(year, d => d.duration_on_foil) / 3600},
    recent: {n: recent.length, km: d3.sum(recent, d => d.distance_km),
      foilKm: d3.sum(recent, d => d.distance_on_foil) / 1000, foilH: d3.sum(recent, d => d.duration_on_foil) / 3600,
      days: new Set(recent.map(d => +hst.timeDay(d.ts))).size},
    longestRun: best("distance_km"),
    records: bestRecords(runs),
    avg: averages(runs),
    spots: spots.slice(0, 5), spotCount: spots.length
  };
}

const A = summarize(pickA, runsA);
const B = summarize(pickB, runsB);
const runHref = (who, d) => `https://${who.slug}.downwind.pro/run.html?id=${d.id}`;
const colorA = "var(--theme-foreground-focus)", colorB = "#e8743b";
```

```js
display(htl.html`<h1><span style=${{color: colorA}}>${A.name}</span> vs <span style=${{color: colorB}}>${B.name}</span></h1>`);
display(htl.html`<div class="pickers"><span class="picker" style=${{"--rider": colorA}}>${pickAInput}</span><span class="vs">vs</span><span class="picker" style=${{"--rider": colorB}}>${pickBInput}</span></div>`);
```

```js
// One stat, both riders: the values either side of the label, the higher one
// highlighted, and a bar under each scaled to the larger of the two.
function versusRow(label, a, b, format, {lower = false, neutral = false} = {}) {
  const ok = v => v != null && !isNaN(v);
  const win = neutral || !ok(a) || !ok(b) || a === b ? 0 : (lower ? a < b : a > b) ? -1 : 1;
  const max = Math.max(ok(a) ? a : 0, ok(b) ? b : 0) || 1;
  const pct = v => ok(v) ? (lower ? Math.min(...[a, b].filter(ok)) / v : v / max) * 100 : 0;
  const cell = (v, side, w) => htl.html`<div class=${`vs-val vs-${side} ${win === w ? "vs-win" : ""}`}>
    <span>${ok(v) ? format(v) : "–"}</span>
    <span class="vs-bar"><span style=${`width:${pct(v)}%`}></span></span></div>`;
  return htl.html`<div class="vs-row">${cell(a, "a", -1)}<div class="vs-label">${label}</div>${cell(b, "b", 1)}</div>`;
}

// One achievement category, both riders' bests linked to the runs that set them.
function recordRow(c) {
  const ra = A.records.get(c.key), rb = B.records.get(c.key);
  const link = (who, r) => r ? htl.html`<a href=${runHref(who, r.run)}>${c.fmt(r.value)}</a>` : "–";
  // A category's score says which way is better (lower heart rate, say).
  const row = versusRow(c.label, ra?.value, rb?.value, c.fmt, {lower: c.score(1000) < c.score(100)});
  // Swap the plain values for links to the record runs.
  row.querySelector(".vs-a span").replaceWith(link(A, ra));
  row.querySelector(".vs-b span").replaceWith(link(B, rb));
  const sub = r => r ? `${route(r.run)} · ${hst.timeFormat("%b %-d, %Y")(r.run.ts)}` : "";
  return htl.html`<div>${row}<div class="vs-row vs-sub"><div class="vs-a">${sub(ra)}</div><div></div><div class="vs-b">${sub(rb)}</div></div></div>`;
}

const bpm = v => `${Math.round(v)} bpm`;
const km = v => `${fmt.comma(Math.round(v))} km`;
const km1 = v => `${v.toFixed(1)} km`;
const hrs = v => `${fmt.comma(Math.round(v))} h`;
const n = v => fmt.comma(v);
```

<div class="grid grid-cols-2">
  <div class="card">
    <h2>All time</h2>
    <div class="vs-head"><span style=${`color:${colorA}`}>${A.name}</span><span></span><span style=${`color:${colorB}`}>${B.name}</span></div>
    ${versusRow("Runs", A.total.n, B.total.n, n)}
    ${versusRow("Distance", A.total.km, B.total.km, km)}
    ${versusRow("Distance on foil", A.total.foilKm, B.total.foilKm, km)}
    ${versusRow("Time on water", A.total.h, B.total.h, hrs)}
    ${versusRow("Time on foil", A.total.foilH, B.total.foilH, hrs)}
    ${versusRow("Paddle ups", A.total.paddleUps, B.total.paddleUps, n)}
    ${versusRow("Routes ridden", A.spotCount, B.spotCount, n)}
    <div class="vs-foot">Since ${A.first ? fmt.mmYYYY(A.first.ts) : "–"} · since ${B.first ? fmt.mmYYYY(B.first.ts) : "–"}</div>
  </div>
  <div class="card">
    <h2>${thisYear} and lately</h2>
    <div class="vs-head"><span style=${`color:${colorA}`}>${A.name}</span><span></span><span style=${`color:${colorB}`}>${B.name}</span></div>
    ${versusRow(`Runs in ${thisYear}`, A.year.n, B.year.n, n)}
    ${versusRow(`Distance in ${thisYear}`, A.year.km, B.year.km, km)}
    ${versusRow(`Distance on foil in ${thisYear}`, A.year.foilKm, B.year.foilKm, km)}
    ${versusRow(`Hours in ${thisYear}`, A.year.h, B.year.h, hrs)}
    ${versusRow(`Hours on foil in ${thisYear}`, A.year.foilH, B.year.foilH, hrs)}
    ${versusRow("Runs, last 90 days", A.recent.n, B.recent.n, n)}
    ${versusRow("Distance, last 90 days", A.recent.km, B.recent.km, km)}
    ${versusRow("Distance on foil, last 90", A.recent.foilKm, B.recent.foilKm, km)}
    ${versusRow("Hours on foil, last 90", A.recent.foilH, B.recent.foilH, hrs)}
    ${versusRow("Days on water, last 90", A.recent.days, B.recent.days, n)}
    <div class="vs-foot">Last run ${A.latest ? fmt.relativeTime(A.latest.ts) : "–"} · ${B.latest ? fmt.relativeTime(B.latest.ts) : "–"}</div>
  </div>
</div>

<div class="grid grid-cols-2">
  <div class="card">
    <h2>Average run</h2>
    <div class="vs-head"><span style=${`color:${colorA}`}>${A.name}</span><span></span><span style=${`color:${colorB}`}>${B.name}</span></div>
    ${versusRow("Distance", A.avg.km, B.avg.km, km1)}
    ${versusRow("Speed", A.avg.speed, B.avg.speed, fmt.speed)}
    ${versusRow("Foiling speed", A.avg.foilSpeed, B.avg.foilSpeed, fmt.speed)}
    ${versusRow("Top speed", A.avg.topSpeed, B.avg.topSpeed, fmt.speed)}
    ${versusRow("On foil", A.avg.onFoil, B.avg.onFoil, v => `${(v * 100).toFixed(0)}%`)}
    ${versusRow("Longest foil", A.avg.segment, B.avg.segment, v => `${(v / 1000).toFixed(1)} km`)}
    ${versusRow("Paddle ups", A.avg.paddleUps, B.avg.paddleUps, v => v.toFixed(1), {lower: true})}
    ${versusRow("Foiling HR", A.avg.hr, B.avg.hr, bpm, {lower: true})}
    ${versusRow("Min foiling HR", A.avg.minHr, B.avg.minHr, bpm, {lower: true})}
    ${versusRow("Wind", A.avg.wind, B.avg.wind, v => `${v.toFixed(0)} kn`, {neutral: true})}
  </div>
  <div class="card">
    <h2>Distance by month <span class="nav-age">last 12 months</span></h2>
    ${resize(width => {
      const start = hst.timeMonth.offset(hst.timeMonth(now), -11);
      const rows = [A, B].flatMap(r => hst.timeMonths(start, hst.timeMonth.offset(start, 12)).map(month => ({
        rider: r.name, month,
        km: d3.sum(r.runs.filter(d => +d.month === +month), d => d.distance_km)
      })));
      return Plot.plot({
        width, height: 220, marginLeft: 40, marginBottom: 24,
        fx: {tickFormat: hst.timeFormat("%b"), label: null, padding: 0.15},
        x: {axis: null, domain: [A.name, B.name], padding: 0.05},
        y: {grid: true, label: "km"},
        color: {domain: [A.name, B.name], range: [colorA, colorB], legend: true},
        marks: [
          Plot.barY(rows, {fx: "month", x: "rider", y: "km", fill: "rider", tip: true,
            title: d => `${d.rider} · ${hst.timeFormat("%b %Y")(d.month)}\n${d.km.toFixed(0)} km`}),
          Plot.ruleY([0])
        ]
      });
    })}
  </div>
</div>

<div class="card">
  <h2>Records</h2>
  <div class="vs-head records-head"><span style=${`color:${colorA}`}>${A.name}</span><span></span><span style=${`color:${colorB}`}>${B.name}</span></div>
  <div class="records-cols">
    ${recordCategories.map(recordRow)}
    ${(() => {
      const row = versusRow("Longest run", A.longestRun?.distance_km, B.longestRun?.distance_km, km1);
      const sub = r => r ? `${route(r)} · ${hst.timeFormat("%b %-d, %Y")(r.ts)}` : "";
      return htl.html`<div>${row}<div class="vs-row vs-sub"><div class="vs-a">${sub(A.longestRun)}</div><div></div><div class="vs-b">${sub(B.longestRun)}</div></div></div>`;
    })()}
  </div>
</div>

<div class="grid grid-cols-2">
  <div class="card">
    <h2>Distance this year <span class="nav-age">cumulative</span></h2>
    ${resize(width => {
      const cum = r => {
        let total = 0;
        const rows = r.runs.filter(d => hst.year(d.ts) === thisYear).sort((a, b) => d3.ascending(a.ts, b.ts))
          .map(d => ({rider: r.name, ts: d.ts, km: total += d.distance_km}));
        return [{rider: r.name, ts: new Date(thisYear, 0, 1), km: 0}, ...rows, ...(rows.length ? [{rider: r.name, ts: now, km: total}] : [])];
      };
      const rows = [...cum(A), ...cum(B)];
      return Plot.plot({
        width, height: 220, marginLeft: 48,
        x: {type: "time", domain: [new Date(thisYear, 0, 1), now], label: null},
        y: {grid: true, label: "km"},
        color: {domain: [A.name, B.name], range: [colorA, colorB], legend: true},
        marks: [
          Plot.lineY(rows, {x: "ts", y: "km", stroke: "rider", curve: "step-after", strokeWidth: 2}),
          Plot.ruleY([0])
        ]
      });
    })}
  </div>
  <div class="card">
    <h2>Favorite routes</h2>
    <div class="spots">
      ${[[A, colorA], [B, colorB]].map(([r, c]) => htl.html`<div>
        <div class="spots-who" style=${`color:${c}`}>${r.name}</div>
        ${r.spots.map(([name, count]) => htl.html`<div class="spot-row"><span class="spot-name">${name}</span><span class="spot-n">${count}</span></div>`)}
      </div>`)}
    </div>
  </div>
</div>


```js
// Courses both riders have times on (dwp #147): each one's dots, 15-run
// median and best on one graph, as the course page draws one rider.
const coursesA = courses(A.runs), coursesB = courses(B.runs);
const shared = coursesA.map(ca => [ca, coursesB.find(cb => cb.name === ca.name)]).filter(([, cb]) => cb)
  .sort((x, y) => (y[0].runs.length + y[1].runs.length) - (x[0].runs.length + x[1].runs.length));
// Plot wants a plain color; colorA is the theme's focus color as a variable.
const hexA = getComputedStyle(document.documentElement).getPropertyValue("--theme-foreground-focus").trim() || "#3b5fc0";
const courseCard = ([ca, cb]) => {
  const row = (who, c, color) => htl.html`<tr><td style=${`color:${color}; font-weight: 600`}>${who.name}</td>
    <td class="n">${fmt.comma(c.runs.length)}</td>
    <td class="n"><a href=${runHref(who, c.runs[0])}>${courseClock(c.best)}</a></td>
    <td class="n">${courseClock(c.median)}</td>
    <td class="n">${courseClock(median(c.byDate.slice(-15).map(r => r.course_sec)))}</td></tr>`;
  return htl.html`<div class="card">
    <h2>${ca.name} <span class="nav-age">course times, lower is faster</span></h2>
    <div class="course-cols">
      <div>${resize(width => courseGraph(Plot, [
        {name: A.name, course: ca, color: hexA, href: r => runHref(A, r)},
        {name: B.name, course: cb, color: colorB, href: r => runHref(B, r)},
      ], {width, height: 260, date: hst.timeFormat("%Y-%m-%d")}))}</div>
      <div><table class="course-table">
        <thead><tr><th></th><th class="n">Runs</th><th class="n">Best</th><th class="n">Median</th><th class="n">Last 15</th></tr></thead>
        <tbody>${row(A, ca, colorA)}${row(B, cb, colorB)}</tbody></table>
        <div class="vs-foot" style="text-align: left">Dots are runs, lines the median of each rider's last 15, rings their bests. Slower than the axis top sits on its edge (▲). Click a dot to open the run.</div></div>
    </div>
  </div>`;
};
```

<div>${shared.map(courseCard)}</div>

<div class="card">
  <h2>Who went when <span class="nav-age">last 12 months</span></h2>
  <div class="cal-key"><span><i class="cal-a"></i>${A.name}</span><span><i class="cal-b"></i>${B.name}</span><span><i class="cal-a-b"></i>Both</span></div>
  ${resize(width => {
    // One cell per day: the left half lit if rider A went, the right half if
    // B did. Weeks run across on a wide screen and down on a phone.
    const end = hst.timeDay(now), start = hst.timeWeek(hst.timeDay.offset(end, -364));
    const kmBy = runs => d3.rollup(runs, v => d3.sum(v, d => d.distance_km), d => +hst.timeDay(d.ts));
    const kmA = kmBy(A.runs), kmB = kmBy(B.runs);
    const days = hst.timeDays(start, hst.timeDay.offset(end, 1)).map(day => ({
      day, week: hst.timeWeek.count(start, day), dow: hst.weekday(day), a: kmA.get(+day), b: kmB.get(+day)
    }));
    const weeks = d3.max(days, d => d.week) + 1;
    const across = width >= 640;
    const cell = across ? Math.min(22, Math.floor((width - 30) / weeks)) : Math.min(40, Math.floor((width - 50) / 7));
    const title = d => `${hst.timeFormat("%a %b %-d, %Y")(d.day)}\n${A.name}: ${d.a ? `${d.a.toFixed(1)} km` : "–"}\n${B.name}: ${d.b ? `${d.b.toFixed(1)} km` : "–"}`;
    // Cell edges in week/weekday units; `half` is 0 for A's half, 1 for B's.
    const pos = half => across
      ? {x1: d => d.week + 0.06 + half * 0.44, x2: d => d.week + 0.5 + half * 0.44, y1: d => d.dow + 0.06, y2: d => d.dow + 0.94}
      : {y1: d => d.week + 0.06, y2: d => d.week + 0.94, x1: d => d.dow + 0.06 + half * 0.44, x2: d => d.dow + 0.5 + half * 0.44};
    const whole = across
      ? {x1: d => d.week + 0.06, x2: d => d.week + 0.94, y1: d => d.dow + 0.06, y2: d => d.dow + 0.94}
      : {y1: d => d.week + 0.06, y2: d => d.week + 0.94, x1: d => d.dow + 0.06, x2: d => d.dow + 0.94};
    const monthTicks = days.filter(d => hst.dayOfMonth(d.day) === 1).map(d => d.week + 0.5);
    const monthLabel = w => hst.timeFormat("%b")(hst.timeWeek.offset(start, Math.floor(w) + 1));
    const dowAxis = {domain: [0, 7], ticks: d3.range(7).map(i => i + 0.5), tickFormat: i => "SMTWTFS"[Math.floor(i)], tickSize: 0, label: null};
    const weekAxis = {domain: [0, weeks], ticks: monthTicks, tickFormat: monthLabel, tickSize: 0, label: null};
    return Plot.plot({
      width: across ? 30 + cell * weeks : 50 + cell * 7,
      height: across ? cell * 7 + 24 : cell * weeks + 10,
      marginLeft: across ? 24 : 40, marginRight: across ? 6 : 10, marginTop: across ? 0 : 20, marginBottom: across ? 22 : 0,
      x: across ? weekAxis : {...dowAxis, axis: "top"},
      y: across ? {...dowAxis, reverse: true} : {...weekAxis, reverse: true},
      marks: [
        Plot.rect(days, {...whole, fill: "var(--theme-foreground-faintest)", title}),
        Plot.rect(days.filter(d => d.a), {...pos(0), fill: colorA, title}),
        Plot.rect(days.filter(d => d.b), {...pos(1), fill: colorB, title}),
        Plot.rect(days.filter(d => +d.day === +end), {...whole, fill: "none", stroke: "var(--theme-foreground)"})
      ]
    });
  })}
  <div class="vs-foot">${(() => {
    const dA = new Set(A.runs.filter(d => d.ts >= hst.timeDay.offset(now, -365)).map(d => +hst.timeDay(d.ts)));
    const dB = new Set(B.runs.filter(d => d.ts >= hst.timeDay.offset(now, -365)).map(d => +hst.timeDay(d.ts)));
    const both = [...dA].filter(d => dB.has(d)).length;
    return `${dA.size} days ${A.name} · ${dB.size} days ${B.name} · ${both} days both`;
  })()}</div>
</div>

<style>
  h1 { margin-bottom: 0.3rem; }
  h2 { margin: 0 0 0.5rem; display: flex; justify-content: space-between; align-items: baseline; gap: 0.5rem; }
  .nav-age { color: var(--theme-foreground-muted); font-size: 0.8rem; font-weight: 400; }
  .pickers { display: flex; align-items: center; gap: 0.6rem; margin-bottom: 1rem; }
  .pickers form { width: auto; margin: 0; }
  .picker select { color: var(--rider); font-weight: 600; border: 2px solid var(--rider); border-radius: 4px; }
  .pickers .vs { color: var(--theme-foreground-muted); }
  .vs-head, .vs-row { display: grid; grid-template-columns: 1fr 11rem 1fr; gap: 0.8rem; align-items: center; }
  .vs-head { font-weight: 600; font-size: 0.85rem; margin-bottom: 0.2rem; }
  .vs-head span:first-child, .vs-a { text-align: right; }
  .vs-row { padding: 0.25rem 0; border-bottom: 1px solid var(--theme-foreground-faintest); }
  .vs-label { text-align: center; font-size: 0.8rem; color: var(--theme-foreground-muted); }
  .vs-val { font-variant-numeric: tabular-nums; display: flex; flex-direction: column; gap: 0.15rem; }
  .vs-a { align-items: flex-end; }
  .vs-win > :first-child { font-weight: 700; }
  .vs-a.vs-win > :first-child { color: var(--theme-foreground-focus); }
  .vs-b.vs-win > :first-child { color: #e8743b; }
  .vs-val a { color: inherit; }
  .vs-bar { display: block; width: 100%; height: 4px; background: var(--theme-foreground-faintest); border-radius: 2px; overflow: hidden; }
  .vs-bar span { display: block; height: 100%; }
  .vs-a .vs-bar { transform: scaleX(-1); }
  .vs-a .vs-bar span { background: var(--theme-foreground-focus); }
  .vs-b .vs-bar span { background: #e8743b; }
  .vs-sub { border-bottom: none; padding: 0 0 0.3rem; font-size: 0.7rem; color: var(--theme-foreground-muted); }
  .vs-foot { margin-top: 0.5rem; font-size: 0.75rem; color: var(--theme-foreground-muted); text-align: center; }
  .records-cols { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(26rem, 100%), 1fr)); column-gap: 2.5rem; }
  .records-head { display: none; }
  .cal-key { display: flex; gap: 1rem; font-size: 0.8rem; color: var(--theme-foreground-muted); margin-bottom: 0.5rem; }
  .cal-key span { display: inline-flex; align-items: center; gap: 0.35rem; }
  .cal-a { background: var(--theme-foreground-focus); }
  .cal-b { background: #e8743b; }
  .cal-a-b { background: linear-gradient(90deg, var(--theme-foreground-focus) 50%, #e8743b 50%); }
  .cal-key i { display: inline-block; width: 0.8rem; height: 0.8rem; border-radius: 2px; }
  .spots { display: grid; grid-template-columns: 1fr 1fr; gap: 1.2rem; }
  .spots-who { font-weight: 600; margin-bottom: 0.3rem; }
  .spot-row { display: flex; justify-content: space-between; gap: 0.5rem; font-size: 0.85rem; padding: 0.15rem 0; border-bottom: 1px solid var(--theme-foreground-faintest); }
  .spot-name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .course-cols { display: grid; grid-template-columns: 3fr 2fr; gap: 1.2rem; align-items: start; }
  .course-table { width: 100%; max-width: none; border-collapse: collapse; font-variant-numeric: tabular-nums; font-size: 0.85rem; }
  .course-table th, .course-table td { padding: 0.25rem 0.4rem; border-bottom: 1px solid var(--theme-foreground-faintest); }
  .course-table .n { text-align: right; }
  .spot-n { font-variant-numeric: tabular-nums; color: var(--theme-foreground-muted); }
  @media (max-width: 640px) {
    .vs-head, .vs-row { grid-template-columns: 1fr 5.5rem 1fr; gap: 0.4rem; }
    .spots { grid-template-columns: 1fr; }
    .course-cols { grid-template-columns: 1fr; }
  }
</style>
