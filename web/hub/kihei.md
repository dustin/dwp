---
theme: dashboard
title: Kīhei conditions
toc: false
---

<style>
  .muted { color: var(--theme-foreground-muted); }
  .lead { font-size: 1.6rem; font-weight: 600; line-height: 1.2; }
  .lead .unit { font-size: 1rem; font-weight: normal; color: var(--theme-foreground-muted); }
  .rating-row { display: flex; flex-wrap: wrap; gap: 0.25rem 1.5rem; align-items: baseline; }
  .rating-best { color: var(--theme-foreground-focus); }
  .cam-img { width: 100%; border-radius: 4px; display: block; margin-top: 0.5rem; }
  .similar { width: 100%; border-collapse: collapse; font-variant-numeric: tabular-nums; }
  .similar td, .similar th { padding: 0.25rem 0.5rem 0.25rem 0; text-align: left; white-space: nowrap; }
  .similar th { font-weight: normal; color: var(--theme-foreground-muted); }
  .similar .num { text-align: right; }
  .similar-wrap { overflow-x: auto; }
  /* One width for every card, so the wind charts don't stretch across a wide screen. */
  .kihei-col { max-width: 1100px; }
  .fc-days { display: flex; flex-wrap: wrap; gap: 0.5rem; margin: 0.75rem 0 0.25rem; }
  .fc-day { display: flex; flex-direction: column; min-width: 6.5rem; padding: 0.35rem 0.6rem; border-radius: 6px; font-size: 0.85rem;
    background: color-mix(in srgb, var(--wq) 16%, transparent); border: 1px solid color-mix(in srgb, var(--wq) 45%, transparent); }
  .fc-day b { font-size: 1rem; }
  .wq-badge { display: inline-block; font-size: 0.75rem; font-weight: 600; padding: 0.05rem 0.45rem; border-radius: 999px; vertical-align: 0.2rem;
    color: var(--wq); background: color-mix(in srgb, var(--wq) 16%, transparent); border: 1px solid color-mix(in srgb, var(--wq) 45%, transparent); }
  /* Readings and forecasts in their own sections, forecast cards tinted
     and dashed (like the forecast lines) so they don't read as readings. */
  .section-head { display: flex; align-items: baseline; gap: 0.75rem; max-width: 1100px; margin: 2rem 0 0.25rem;
    border-bottom: 1px solid var(--theme-foreground-faint); padding-bottom: 0.25rem; }
  .section-head h2 { margin: 0; font-size: 1.15rem; }
  .section-head .muted { font-size: 0.85rem; }
  .card.fc-card { background: color-mix(in srgb, var(--theme-foreground-focus) 6%, var(--theme-background-alt));
    border: 1px dashed color-mix(in srgb, var(--theme-foreground-focus) 55%, transparent); }
</style>

# Kīhei

Kīhei conditions: present, future, and past.

```js
// Every Maui NWS High Surf Advisory or Warning, north shore ones too.
import {fetchSurfAlerts, surfAlertBanner} from "./components/surf-alerts.js";
display(surfAlertBanner(await fetchSurfAlerts()));
```

```js
import * as fmt from "./components/formatters.js";
import {fetchMeta, riderFile, ridersWith, fetchRecentWind, fetchLiveWind, runCountsFeed, fetchCamReadings, fetchCamImages, fetchWindForecast, fetchCurrentForecast} from "./components/data.js";
import {currentForecastCard} from "./components/current-forecast.js";
import {forecastCard, finishCard} from "./components/forecast.js";
import {ratingCard, runsCard, stationCard, similarRuns, similarRunsCard, camCard, panoCard} from "./components/conditions.js";
import {tideCardData, tideCard} from "./components/tides.js";
const tide = tideCardData("Kaipukaihina");

const RIDER_NAMES = (await ridersWith("hub")).map(r => [r.rider, r.name]);
// Top and bottom of a north run.
const STATIONS = [
  {site: "kihei", name: "Top: Kīhei", where: "Sugar Beach"},
  {site: "wailea", name: "Bottom: Wailea", where: "inland of Wailea Beach"},
];
// Cams down the coast, north to south (db/cams/cams.py), each with its cam_motion/cam_images
// published under its own site. px/s isn't comparable between cams, so only
// Wailea's chart has colored bands. left/right say where dx < 0 / > 0 goes.
const DOWN_COAST = {left: "toward Mākena", right: "toward Kīhei"};
// The run rating's Wailea cam thresholds (live/rating finish()): dx from lo
// (exclusive) to hi. Mirrors CamBand in apps/apple DwpFeed and apps/android shared.
const WAILEA_BANDS = [
  {lo: -Infinity, hi: -6, label: "Carries strongly", color: "#15803d", opacity: 0.35},
  {lo: -6, hi: -2, label: "Carries", color: "#22c55e", opacity: 0.25},
  {lo: -2, hi: -1.5, label: "Carries if Wailea has wind", color: "#86efac", opacity: 0.3},
  {lo: -1.5, hi: -1, label: "Doubtful", color: "#facc15", opacity: 0.25},
  {lo: -1, hi: 0, label: "Dies", color: "#9ca3af", opacity: 0.12},
  {lo: 0, hi: Infinity, label: "Opposed (up the coast)", color: "#ef4444", opacity: 0.1},
];
const CAMS = [
  {site: "ulua", name: "Ulua cam", url: "https://www.ozolio.com/explore/GQRS00000091", ...DOWN_COAST, hourly: true},
  {site: "wailea", name: "Grand Wailea cam", url: "https://www.grandwailea.com/grand-wailea-maui-webcam", ...DOWN_COAST, hourly: true, bands: WAILEA_BANDS},
  {site: "poolenalena", name: "Poʻolenalena cam", url: "https://makenasurf.org/makena-surf-beach-camera/", left: "offshore", right: "inshore"},
];
// AlertWest's panorama from up the hill above Wailea: crops of its water
// (db/cams/cams.py "wailea_pano"), north to south. Pictures only.
const PANO = {site: "wailea_pano", name: "Wailea hillside panorama", url: "https://alertwest.live/cam-console/15812",
  crops: [{kind: "kihei", label: "Kīhei to Maʻalaea"}, {kind: "wailea", label: "Wailea coast"}, {kind: "makena", label: "Mākena and Puʻu Ōlaʻi"}]};
const LIVE_STALE = 15 * 60e3;
const HOURS = 6;

async function loadWind() {
  const live = await fetchLiveWind();
  const since = Date.now() - HOURS * 3600e3;
  const stations = await Promise.all(STATIONS.map(async s => {
    const rows = live?.stations[s.site]?.filter(d => d.ts >= since) ?? [];
    if (rows.length && Date.now() - rows.at(-1).ts < LIVE_STALE) return {...s, rows, live: true};
    return fetchRecentWind(s.site, HOURS).then(rows => ({...s, rows})).catch(() => ({...s, rows: []}));
  }));
  return {stations, rating: live?.rating ?? null, vision: live?.cams ?? {}};
}
const runsNow = runCountsFeed("kihei");
const windNow = (async function* () {
  while (true) {
    yield await loadWind();
    do await new Promise(resolve => setTimeout(resolve, 60e3));
    while (document.hidden);
  }
})();
```

```js
// HST days for today and yesterday, so the night still shows the last
// daylight readings.
const hstDay = t => new Date(t - 10 * 3600e3).toISOString().slice(0, 10);
const camDays = [hstDay(Date.now() - 86400e3), hstDay(Date.now())];
const cams = await Promise.all(CAMS.map(async c => {
  const readings = (await fetchCamReadings(c.site, camDays)).filter(d => d.ts <= Date.now());
  return {...c, readings};
}));
const pano = {...PANO, shots: (await fetchCamImages(PANO.site, camDays)).filter(d => d.ts <= Date.now())};
// Forecasts for today and the coming week, and the top station since
// before sunrise for the forecast card.
const currentFc = fetchCurrentForecast("kihei", d3.range(3).map(k => hstDay(Date.now() + k * 86400e3)));
const forecastRows = await fetchWindForecast("kihei", d3.range(8).map(k => hstDay(Date.now() + k * 86400e3)));
const kiheiToday = await fetchRecentWind("kihei", 14).catch(() => []);
const waileaForecast = await fetchWindForecast("wailea", d3.range(2).map(k => hstDay(Date.now() + k * 86400e3))).catch(() => []);
const waileaToday = await fetchRecentWind("wailea", 14).catch(() => []);
const allRuns = (await Promise.all(RIDER_NAMES.map(async ([slug, name]) =>
  (await fetchMeta(() => riderFile("runs.csv", slug)).catch(() => [])).map(d => ({...d, riderSlug: slug, riderName: name}))
))).flat();
```

```js
const {stations, rating, vision} = windNow;
const top = stations[0].rows.at(-1);
```

```js

```

<div class="section-head" id="now"><h2>Now</h2><span class="muted">readings from the stations and cams</span></div>

<div class="grid grid-cols-1 kihei-col">${ratingCard(rating, "kihei")}</div>

<div class="grid grid-cols-1 kihei-col">${runsCard(runsNow)}</div>

<div class="grid grid-cols-1 kihei-col">${(() => {
  // Same scales, one above the other, so the drop from top to bottom reads
  // straight down.
  const yMax = Math.max(25, d3.max(stations.flatMap(s => s.rows), d => d.wgust) ?? 0);
  const xDomain = [new Date(Date.now() - HOURS * 3600e3), new Date()];
  return stations.map(s => stationCard(s, yMax, xDomain, {resize, hours: HOURS}));
})()}</div>

<div class="grid grid-cols-1 kihei-col">${tideCard(tide, {resize, html})}</div>

<div class="grid grid-cols-1 kihei-col">${cams.map(c => camCard(c, vision[c.site], {resize}))}</div>

<div class="grid grid-cols-1 kihei-col">${panoCard(pano)}</div>

<div class="section-head" id="forecast"><h2>Forecast</h2><span class="muted">models, not readings</span></div>

<div class="grid grid-cols-1 kihei-col">${(() => {
  // The page's live readings are newer than the day's file; use them where they overlap.
  const live = stations[0].rows;
  const obs = [...kiheiToday.filter(d => !live.length || d.ts < live[0].ts), ...live];
  return forecastCard("kihei", forecastRows, obs, {name: "Kīhei forecast", resize});
})()}</div>

<div class="grid grid-cols-1 kihei-col">${currentForecastCard("kihei", currentFc, {name: "Current along the Kīhei run", resize})}</div>

<div class="grid grid-cols-1 kihei-col">${(() => {
  const live = stations[1].rows;
  const obs = [...waileaToday.filter(d => !live.length || d.ts < live[0].ts), ...live];
  return finishCard(waileaForecast, obs, {resize});
})()}</div>

```js
// The cards above load their data after the browser has jumped to a #forecast
// link, so jump again once they're in (only the first time; the wind refreshes).
cams, pano, similar;
if (location.hash && !window.hashJumped) {
  window.hashJumped = true;
  requestAnimationFrame(() => document.getElementById(location.hash.slice(1))?.scrollIntoView());
}
```

## Runs in wind like now

```js
// Only the last year's runs: older ones are too stale to compare with.
const yearAgo = Date.now() - 365 * 86400e3;
const similar = similarRuns(allRuns.filter(d => d.ts >= yearAgo), "Kihei", top);
```

${similarRunsCard(similar, top, {station: "Kīhei", region: "Kīhei"})}

<a href="where.html?spot=kihei">See where people ride →</a>
