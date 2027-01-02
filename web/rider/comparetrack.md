---
title: compare track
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
import {fetchMeta, riderFile, fetchRun, fetchWind, fetchSwell, fetchBeachLines, courseLinesForRuns} from "./components/data.js";
import {runViewer} from "./components/run-viewer.js";
import {findCallouts} from "./components/callouts.js";
import {fastestKm} from "./components/fastest-km.js";
import {compareColorizers} from "./components/color.js";
import {summarizeSwellPartition, formatIndividualSwells, representativeSwellReading, PAUWELA_BUOY} from "./components/swell.js";
import * as fmt from "./components/formatters.js";

const allRuns = await fetchMeta(() => riderFile('runs.csv'), {all: true});
const runMetaMap = allRuns.reduce((m, r) => { m[r.id] = r; return m; }, {});

const urlParams = new URLSearchParams(location.search);
const id1 = urlParams.get("id1");
const id2 = urlParams.get("id2");
const runMeta1 = runMetaMap[id1] ?? d3.greatest(allRuns, d => d.ts);
const runMeta2 = runMetaMap[id2] ?? d3.greatest(allRuns, d => d.ts);
const metas = [runMeta1, runMeta2];

const [runCsv1, runCsv2, wind1, wind2, swell1, swell2] = await Promise.all([
  fetchRun(runMeta1), fetchRun(runMeta2),
  fetchWind(runMeta1), fetchWind(runMeta2),
  fetchSwell(runMeta1), fetchSwell(runMeta2),
]);
const runs = [runCsv1, runCsv2];
const winds = [wind1, wind2];
const swells = [swell1, swell2];

const colorizers = compareColorizers(runCsv1, runCsv2);
const fastestSegments = runs.map(fastestKm);
// The same callouts as the run page's map (run.md), per run, tagged with
// which run they belong to so the marker is colored to match.
const callouts = metas.flatMap((m, i) =>
  findCallouts(m, runs[i], [fastestSegments[i]]).map(c => ({ ...c, run: i }))
);

// The Pauwela buoy only describes North Shore conditions. Both runs share
// the same buoy location, so at most one marker is drawn; its text lists
// whichever run(s) qualify, and its arrows come from the first that does.
const swellReadings = metas.map((m, i) => (m.region === "Maui North Shore" ? representativeSwellReading(swells[i], m) : null));
const firstReading = swellReadings.find(Boolean);
const buoy = firstReading && {
  ...PAUWELA_BUOY,
  summary: summarizeSwellPartition(firstReading.values),
  text: swellReadings
    .map((r, i) =>
      r
        ? `🌊 Pauwela buoy (run ${i + 1}), ${fmt.time(r.ts)}:\n${formatIndividualSwells(new Map(swells[i].map(({ ts, values }) => [ts.getTime(), values])), r.ts)}`
        : null
    )
    .filter(Boolean)
    .join("\n\n"),
};

const anyTrack = runs.some(r => r.filter(d => d.lat != null && d.lon != null).length > 0);
const pointsArr = runs.map(r => r.filter(d => d.lat != null && d.lon != null));

display(anyTrack
  ? runViewer(metas, pointsArr, {
      invalidation, colorizers, backLabel: "Back to the comparison",
      backHref: `compare.html?id1=${runMeta1.id}&id2=${runMeta2.id}`,
      callouts,
      fastestSegments,
      winds,
      buoy,
      courseLines: courseLinesForRuns(await fetchBeachLines(), metas),
    })
  : html`<p style="padding: 1em">No track for either run. <a href="compare.html?id1=${runMeta1.id}&id2=${runMeta2.id}">Back to the comparison</a></p>`);
```
