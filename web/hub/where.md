---
theme: dashboard
title: Where people ride
toc: false
---

# Where people ride

Every rider's runs in a spot: where they go, and every run replayed at once.

```js
import {fetchRiders} from "./components/data.js";
import {fetchHeatmap, heatmapCard} from "./components/trail-heatmap.js";
import {fetchReplay, replayCard} from "./components/downwind-replay.js";
// ?spot=maliko for the north shore; Kīhei otherwise.
const SPOTS = [["kihei", "Kīhei"], ["maliko", "North Shore"]];
const asked = new URLSearchParams(location.search).get("spot");
const spot = view(Inputs.radio(new Map(SPOTS.map(([k, v]) => [v, k])), {value: SPOTS.some(([k]) => k === asked) ? asked : "kihei"}));
const siteRiders = await fetchRiders().catch(() => []);
const order = siteRiders.map(r => r.rider);
const names = Object.fromEntries(siteRiders.map(r => [r.rider, r.name]));
```

```js
const [heat, replay] = await Promise.all([fetchHeatmap(spot), fetchReplay(spot)]);
const maxHeight = spot === "kihei" ? 900 : undefined;
```

## Heat map

<div class="grid grid-cols-1" style="max-width: 1100px;">${heat.cells.length
  ? heatmapCard(heat, {resize, maxHeight})
  : html`<div class="card"><div class="muted">No trail map yet.</div></div>`}</div>

## Every run at once

Every run started at the same moment and played sped up on one clock.

<div class="grid grid-cols-1" style="max-width: 1100px;">${replay.runs.length
  ? replayCard(replay, {resize, order, names, maxHeight})
  : html`<div class="card"><div class="muted">No replay yet.</div></div>`}</div>
