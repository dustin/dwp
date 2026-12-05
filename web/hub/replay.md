---
theme: dashboard
title: Downwind replay
toc: false
---

# Downwind replay

Experimental: every run in a spot, all started at the same moment and played sped up on one clock.

```js
import {fetchRiders} from "./components/data.js";
import {fetchReplay, replayCard} from "./components/downwind-replay.js";
// ?spot=maliko for the north shore; Kīhei otherwise.
const SPOTS = [["kihei", "Kīhei"], ["maliko", "North Shore"]];
const asked = new URLSearchParams(location.search).get("spot");
const spot = view(Inputs.radio(new Map(SPOTS.map(([k, v]) => [v, k])), {value: SPOTS.some(([k]) => k === asked) ? asked : "kihei"}));
const order = (await fetchRiders().catch(() => [])).map(r => r.rider);
```

```js
const replay = await fetchReplay(spot);
```

<div class="grid grid-cols-1" style="max-width: 1100px;">${replay.runs.length
  ? replayCard(replay, {resize, order, maxHeight: spot === "kihei" ? 900 : undefined})
  : html`<div class="card"><div class="muted">No replay yet.</div></div>`}</div>
