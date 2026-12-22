---
theme: dashboard
title: overlay downwind runs
toc: true
---

```js
// A rider with no runs yet, or a name that isn't a rider, gets its own page.
import {riderGate} from "./components/empty-rider.js";
const gated = await riderGate();
```

```js
import {renderRun} from "./components/map.js";
import {findCallouts} from "./components/callouts.js";
import {fastestKm} from "./components/fastest-km.js";
import * as fmt from "./components/formatters.js";
import * as tl from "./components/timeline.js";
import {fetchMeta, riderFile, fetchRun} from "./components/data.js";
import {beachColorScale} from "./components/beaches.js";
import {runsTableOptions} from "./components/runs-table.js";

const allRuns = await fetchMeta(() => riderFile('runs.csv'));

const beachColor = beachColorScale(allRuns);

const runMetaMap = allRuns.reduce((m, r) => {
  m[r.id] = r
  return m;
}, {});

const urlParams = new URLSearchParams(window.location.search);
const thisId = urlParams.get("id");

const runMeta = runMetaMap[thisId] || d3.greatest(allRuns, d => d.ts);
```

# Overlay All The Things

Select runs to map.

```js
const runLink = d => `/run.html?id=${d.id}`;
const selection = view(Inputs.table(allRuns.sort((a, b) => b.ts - a.ts), {
      ...runsTableOptions(beachColor, htl, {
        columns: [
          "date",
          "linkedDate",
          "region",
          "start_beach",
          "end_beach",
          "distance_km",
          "distance_on_foil",
          "duration_sec",
          "duration_on_foil",
          "max_speed_1k",
          "foil"
        ],
        linkHref: runLink
      }),
      required: false}))
```

```js
const csvs = await Promise.all(selection.map(d => fetchRun(d).then(r => ({id: d.id, ps: r}))));
const callouts = csvs.flatMap(o => findCallouts(runMetaMap[o.id], o.ps, [fastestKm(o.ps)]));
```

<div class="card">${resize(width => {
    if (csvs.length == 0) {
        return;
    }
    const fastestSegments = csvs.map(o => fastestKm(o.ps));
    return renderRun(width, csvs.map(c => c.ps), callouts, { fastestSegments: fastestSegments });
    })
}</div>
