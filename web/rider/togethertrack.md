---
title: together track
toc: false
sidebar: false
header: false
footer: false
pager: false
---

<style>
  /* The viewer (run-viewer.js) covers the whole screen; nothing behind it should scroll. */
  html, body { overflow: hidden; overscroll-behavior: none; }
  #observablehq-main { margin: 0; padding: 0; min-height: 0; }
</style>

```js
import {fetchMeta, riderFile, rider, ridersWith, riderNamer, withRider, fetchRun, fetchWind, fetchTogether, fetchBeachLines, courseLinesForRuns} from "./components/data.js";
import {runViewer} from "./components/run-viewer.js";
import {findCallouts} from "./components/callouts.js";
import {fastestKm} from "./components/fastest-km.js";
import {createColorizer} from "./components/color.js";
import * as fmt from "./components/formatters.js";

// The same riders as together.html (?id= or ?runs=rider:id,...).
const urlParams = new URLSearchParams(location.search);
const together = (await ridersWith("together")).map(r => r.rider);
const picked = urlParams.get("runs")
  ? urlParams.get("runs").split(",").map(s => s.split(":")).filter(([r]) => r === rider || together.includes(r))
  : [[rider, urlParams.get("id")],
     ...((await fetchTogether()).get(urlParams.get("id")) ?? []).map(t => [t.other_rider, t.other_id])];
const lists = new Map(await Promise.all([...new Set(picked.map(([r]) => r))].map(async r =>
  [r, new Map(withRider(await fetchMeta(() => riderFile('runs.csv', r), {all: true}), r).map(m => [m.id, m]))])));
const metas = picked.map(([r, id]) => lists.get(r).get(id)).filter(Boolean);
const csvs = await Promise.all(metas.map(fetchRun));
const courseLines = courseLinesForRuns(await fetchBeachLines(), metas);
// One wind for everyone, covering every rider's run from the first launch
// to the last finish, so a rider who started earlier or finished later than
// metas[0] still gets the wind at their own moment (dwp #115).
const windSpan = metas.length ? (() => {
  const start = d3.min(metas, m => +m.ts);
  const end = d3.max(metas, m => +m.ts + m.duration_sec * 1000);
  return {...metas[0], ts: new Date(start), duration_sec: (end - start) / 1000};
})() : null;
const wind = windSpan ? await fetchWind(windSpan) : [];

// Same hues as together.html.
const HUES = [140, 30, 210, 280, 340, 55];
const hue = i => HUES[i % HUES.length];
const colors = metas.map((m, i) => `hsl(${hue(i)}, 80%, 55%)`);
const nameOf = await riderNamer();
const names = metas.map(m => nameOf(m.rider));
const colorizers = csvs.map((c, i) => createColorizer(c, hue(i)));
const fastestSegments = csvs.map(fastestKm);
const callouts = metas.flatMap((m, i) =>
  findCallouts(m, csvs[i], [fastestSegments[i]])
    .filter(c => !["💯", "🎉"].includes(c.icon))
    .map(c => ({...c, run: i, color: colors[i], text: `${names[i]}: ${c.text}`})));
const pointsArr = csvs.map(r => r.filter(d => d.lat != null && d.lon != null));
const back = `together.html?${urlParams}`;
const first = metas[0];
const titles = [
  html`<div class="track-route">${first.start_beach} → ${first.end_beach} <span class="track-sub">${fmt.date(first.ts)}</span></div>`,
  html`<div class="track-route" style="font-weight: 400">${metas.map((m, i) => html`<b style=${`color: ${colors[i]}`}>${names[i]}</b> `)}</div>`,
];

display(pointsArr.some(p => p.length)
  ? runViewer(metas, pointsArr, {
      invalidation, colorizers, backHref: back, backLabel: "Back to rode together",
      callouts, fastestSegments, winds: [wind], colors, names, titles, sameClock: true, trailSec: 180, courseLines,
    })
  : html`<p style="padding: 1em">No tracks for these runs. <a href=${back}>Back</a></p>`);
```
