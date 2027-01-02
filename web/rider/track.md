---
title: track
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
import {fetchMeta, riderFile, fetchRun, fetchRunCurrent, fetchRunCurrentGrid, fetchRunJson, fetchWind, fetchSwell, fetchBeachLines, courseLinesFor, rider} from "./components/data.js";
import {lastAccount, canEdit} from "./components/sign-in.js";
import {runViewer} from "./components/run-viewer.js";
import {findCallouts} from "./components/callouts.js";
import {fastestKm} from "./components/fastest-km.js";
import {summarizeSwellPartition, formatIndividualSwells, representativeSwellReading, PAUWELA_BUOY} from "./components/swell.js";
import * as fmt from "./components/formatters.js";

const allRuns = await fetchMeta(() => riderFile('runs.csv'), {all: true});
const id = new URLSearchParams(location.search).get("id");
const meta = allRuns.find(d => d.id === id) ?? d3.greatest(allRuns, d => d.ts);
// run.json for the trim (dwp #142); null when it isn't there.
const [run, wind, swell, runJson, beachLines] = await Promise.all([fetchRun(meta), fetchWind(meta), fetchSwell(meta), fetchRunJson(meta), fetchBeachLines()]);
const points = run.filter(d => d.lat != null && d.lon != null);
// What the trim cut is the rider's own business (Dustin, 2026-12-22): only
// the run's rider, signed in on this browser, sees it and the trim button.
const trim = canEdit(lastAccount(), meta.rider ?? rider) ? runJson?.trim : null;

// The same annotations as the run page's map (run.md).
const fastestSegment = fastestKm(points);
const callouts = findCallouts(meta, points, [fastestSegment]);
const swellReading = meta.region === "Maui North Shore" ? representativeSwellReading(swell, meta) : null;
const buoy = swellReading && {
  ...PAUWELA_BUOY,
  summary: summarizeSwellPartition(swellReading.values),
  text: `🌊 Pauwela buoy, ${fmt.time(swellReading.ts)}:\n${formatIndividualSwells(new Map(swell.map(({ts, values}) => [ts.getTime(), values])), swellReading.ts)}`,
};

display(points.length > 0
  ? runViewer([meta], [points], {invalidation, backHref: `run.html?id=${meta.id}`, callouts, fastestSegments: [fastestSegment], winds: [wind], buoy, trim, courseLines: courseLinesFor(beachLines, meta),
      // The current model covers Kīhei and the north shore (dwp #257).
      current: meta.region === "Kihei" || meta.region === "Maui North Shore" ? {minutes: () => fetchRunCurrent(meta), grid: () => fetchRunCurrentGrid(meta)} : null})
  : html`<p style="padding: 1em">No track for this run. <a href="run.html?id=${meta.id}">Back to the run</a></p>`);
```
