---
theme: dashboard
title: Maliko conditions
toc: false
---

<style>
  .buoy-body { display: flex; align-items: center; gap: 0.75rem; }
  .buoy-chart { flex: 1; min-width: 0; }
  .buoy-rose { flex: none; color: var(--theme-foreground); }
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
  .spot-col { max-width: 1100px; }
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

# Maliko

Maliko conditions: present, future, and past.

```js
// NWS High Surf Advisories and Warnings for these shores, up top.
import {fetchSurfAlerts, surfAlertBanner} from "./components/surf-alerts.js";
display(surfAlertBanner(await fetchSurfAlerts("maliko")));
```

```js
// The wave model's heads-up when a big north shore swell is on the way.
import {fetchSwellForecast, swellHeadsUp, swellForecastCard} from "./components/swell-forecast.js";
const swellFc = await fetchSwellForecast();
display(swellHeadsUp(swellFc));
```

```js
import * as fmt from "./components/formatters.js";
import {fetchMeta, riderFile, ridersWith, fetchRecentWind, fetchLiveWind, runCountsFeed, fetchCamReadings, fetchWindForecast, fetchCurrentForecast, fetchSwellPartitionWindow, fetchSwellSpectrumWindow, fetchBuoySnapshot, runBuoySnapshots} from "./components/data.js";
import {currentForecastCard} from "./components/current-forecast.js";
import {forecastCard, blendRows} from "./components/forecast.js";
import {ratingCard, runsCard, stationCard, similarRuns, similarRunsCard, similarBuoyRuns, BUOY_LIMITS, camCard} from "./components/conditions.js";
import {tideCardData, tideCard} from "./components/tides.js";
const tide = tideCardData("Kaʻa");
import {snapshotCard} from "./components/buoy-snapshot.js";
import {directionColor, renderSpectrumHistogram, renderMiniRose} from "./components/spectrum.js";
import {partitionReading, spectralPartitions} from "./components/spectral-partitions.js";
import {renderSwellEnergy} from "./components/swell-energy.js";

const RIDER_NAMES = (await ridersWith("hub")).map(r => [r.rider, r.name]);
// Top and bottom of the run.
const STATIONS = [
  {site: "hookipa", name: "Top: Hoʻokipa", where: "Hoʻokipa Beach Park"},
  {site: "kanaha", name: "Bottom: Kanaha", where: "Kanaha Beach Park"},
];
const LIVE_STALE = 15 * 60e3;
const HOURS = 6;
// How far back to look for the buoy's last report when it's been offline.
const BUOY_LOOKBACK_DAYS = 7;

async function loadWind() {
  const live = await fetchLiveWind();
  const since = Date.now() - HOURS * 3600e3;
  const stations = await Promise.all(STATIONS.map(async s => {
    const rows = live?.stations[s.site]?.filter(d => d.ts >= since) ?? [];
    if (rows.length && Date.now() - rows.at(-1).ts < LIVE_STALE) return {...s, rows, live: true};
    return fetchRecentWind(s.site, HOURS).then(rows => ({...s, rows})).catch(() => ({...s, rows: []}));
  }));
  return {stations, rating: live?.rating ?? null};
}
const runsNow = runCountsFeed("maliko");
const windNow = (async function* () {
  while (true) {
    yield await loadWind();
    do await new Promise(resolve => setTimeout(resolve, 60e3));
    while (document.hidden);
  }
})();
```

```js
const hstDay = t => new Date(t - 10 * 3600e3).toISOString().slice(0, 10);
const currentFc = fetchCurrentForecast("maliko", d3.range(3).map(k => hstDay(Date.now() + k * 86400e3)));
const forecastRows = await fetchWindForecast("hookipa", d3.range(8).map(k => hstDay(Date.now() + k * 86400e3)));
const hookipaToday = await fetchRecentWind("hookipa", 14).catch(() => []);
// Kanaha's blend: PacIOOS from its own cell, the other models from Hoʻokipa's.
// PacIOOS runs about 5 days out and the blend needs it, so only ask for
// today and the next 5 (a missing day just reads as no rows).
const kanahaForecast = blendRows("kanaha", {
  kanaha: await fetchWindForecast("kanaha", d3.range(6).map(k => hstDay(Date.now() + k * 86400e3))).catch(() => []),
  hookipa: forecastRows,
});
const kanahaToday = await fetchRecentWind("kanaha", 14).catch(() => []);
// Kahului Harbor cam (db/cams/cams.py): whitecaps in and outside the harbor
// and the swell coming in. Today and yesterday, so night shows the last daylight.
const HARBOR_CAM = {site: "kahului_harbor", name: "Kahului Harbor cam", url: "https://www.surfline.com/surf-report/kahului-harbor/5842041f4e65fad6a7708de6", left: "westward", right: "eastward"};
const harborCam = {...HARBOR_CAM, readings: (await fetchCamReadings(HARBOR_CAM.site, [hstDay(Date.now() - 86400e3), hstDay(Date.now())]).catch(() => [])).filter(d => d.ts <= Date.now())};
// The buoy's readings over the last week (NDBC's own summary, rank 1),
// and the spectrum at its last report, however old.
const buoyRows = await fetchSwellPartitionWindow("pauwela", new Date(Date.now() - BUOY_LOOKBACK_DAYS * 86400e3), new Date()).catch(() => []);
const buoyReadings = buoyRows
  .map(d => ({ts: d.ts, ...d.values.find(v => v.rank === 1)}))
  .filter(d => d.height != null);
const buoyLast = buoyReadings.at(-1);
const buoySnap = buoyLast ? await fetchBuoySnapshot(buoyLast.ts).catch(() => null) : null;
// The spectra over the 48 hours up to the last report, for the swell
// energy chart (as on the buoy page).
const BUOY_ENERGY_HOURS = 48;
const buoySpectra = buoyLast ? await fetchSwellSpectrumWindow("pauwela", new Date(+buoyLast.ts - BUOY_ENERGY_HOURS * 3600e3), buoyLast.ts).catch(() => []) : [];
const buoyEnergyRows = buoyLast ? buoyRows.filter(d => d.ts >= +buoyLast.ts - BUOY_ENERGY_HOURS * 3600e3) : [];
const nsRuns = (await Promise.all(RIDER_NAMES.map(async ([slug, name]) =>
  (await fetchMeta(() => riderFile("runs.csv", slug)).catch(() => []))
    .filter(d => d.region === "Maui North Shore")
    .map(d => ({...d, riderSlug: slug, riderName: name}))
))).flat();
// Each run's mid-run buoy report (run_buoy.csv), merged across riders.
const runBuoy = new Map((await Promise.all(RIDER_NAMES.map(([slug]) =>
  runBuoySnapshots(riderFile("run_buoy.csv", slug), nsRuns.filter(d => d.riderSlug === slug)).catch(() => new Map())
))).flatMap(m => [...m]));
// The buoy counts as "now" only while it's reporting.
const BUOY_FRESH = 3 * 3600e3;
const buoyNow = buoyLast && Date.now() - buoyLast.ts < BUOY_FRESH ? buoyLast : null;
// Waimea (off Oʻahu's North Shore) says something about what's coming,
// mostly NW swell, which reaches it a few hours before Maui.
const waimeaReadings = (await fetchSwellPartitionWindow("waimea", new Date(Date.now() - BUOY_LOOKBACK_DAYS * 86400e3), new Date()).catch(() => []))
  .map(d => ({ts: d.ts, ...d.values.find(v => v.rank === 1)}))
  .filter(d => d.height != null);
const waimeaSnap = waimeaReadings.length ? await fetchBuoySnapshot(waimeaReadings.at(-1).ts, "waimea").catch(() => null) : null;
```

```js
const {stations, rating} = windNow;
const station = stations[0];
const top = station.rows.at(-1);
```

```js
// NDBC's height, period and direction over the last two days of reports.
// The rose is the spectrum at the last report (snap), as on the hub's
// card, as tall as the chart; the chart takes what width is left.
const BUOY_CHART_HEIGHT = 140;
function buoyCard(readings, {snap = null, site = "pauwela", name = "Pauwela buoy", note = ""} = {}) {
  const last = readings.at(-1);
  if (!last) return html`<div class="card"><h2><a href="buoy/${site}.html">${name}</a></h2><div class="muted">No reports in the last ${BUOY_LOOKBACK_DAYS} days.</div></div>`;
  // Old readings say nothing about now, so only say when the last one was.
  if (Date.now() - last.ts > BUOY_FRESH)
    return html`<div class="card"><h2><a href="buoy/${site}.html">${name}</a></h2><div class="muted">No reports since ${fmt.minuteStamp(last.ts)} (${fmt.relativeTime(last.ts)})</div></div>`;
  const recent = readings.filter(d => d.ts >= +last.ts - 48 * 3600e3);
  return html`<div class="card">
    <h2><a href="buoy/${site}.html">${name}</a> <span class="muted" style="font-weight: normal">${fmt.relativeTime(last.ts)}</span></h2>
    <div class="lead">${fmt.heightShort(last.height)} <span class="unit">@ ${last.period.toFixed(0)}s from ${Math.round(last.direction)}°</span></div>
    <div class="buoy-body">
    <div class="buoy-chart">${resize(width => Plot.plot({
      width, height: BUOY_CHART_HEIGHT, marginLeft: 28, marginRight: 12, marginBottom: 20,
      x: {type: "time", ticks: Math.max(2, Math.min(6, Math.floor(width / 70))), tickFormat: fmt.timeTick, label: null},
      y: {...fmt.heightScale, grid: true, domain: [0, fmt.heightOf(Math.max(6, d3.max(recent, d => d.height)))]},
      marks: [
        Plot.lineY(recent, {x: "ts", y: "height", stroke: "var(--theme-foreground-focus)", curve: "basis"}),
        Plot.dot(recent, {x: "ts", y: "height", r: d => d.period / 3, fill: d => directionColor(d.direction), fillOpacity: 0.7}),
        Plot.tip(recent, Plot.pointerX({x: "ts", y: "height", title: d => `${fmt.minuteStamp(d.ts)}  ${fmt.heightShort(d.height)} @ ${d.period.toFixed(0)}s from ${Math.round(d.direction)}°`})),
      ],
    }))}</div>
    ${snap?.spectrum.length ? html`<div class="buoy-rose">${renderMiniRose(snap.spectrum, {size: BUOY_CHART_HEIGHT})}</div>` : ""}
    </div>
    <div class="muted" style="font-size: 0.85em">Last 48 hours: height, dots sized by period and colored by direction.${note}</div>
  </div>`;
}
```

<div class="section-head" id="now"><h2>Now</h2><span class="muted">readings from the stations, cam and buoy</span></div>

<div class="grid grid-cols-1 spot-col">${ratingCard(rating, "ns")}</div>

<div class="grid grid-cols-1 spot-col">${runsCard(runsNow)}</div>

<div class="grid grid-cols-1 spot-col">${(() => {
  // Same scales, one above the other, as on the Kīhei page.
  const yMax = Math.max(25, d3.max(stations.flatMap(s => s.rows), d => d.wgust) ?? 0);
  const xDomain = [new Date(Date.now() - HOURS * 3600e3), new Date()];
  return stations.map(s => stationCard(s, yMax, xDomain, {resize, hours: HOURS}));
})()}</div>

<div class="grid grid-cols-1 spot-col">${tideCard(tide, {resize, html})}</div>

<div class="grid grid-cols-1 spot-col">${camCard(harborCam, null, {resize})}</div>

<div class="grid grid-cols-1 spot-col">${buoyCard(buoyReadings, {snap: buoySnap})}</div>

<div class="grid grid-cols-1 spot-col">${buoyCard(waimeaReadings, {snap: waimeaSnap, site: "waimea", name: "Waimea Bay buoy (Oʻahu)", note: " NW swell reaches Oʻahu a few hours before Maui."})}</div>

<div class="grid grid-cols-1 spot-col">${buoyNow && buoySnap ? snapshotCard({...buoySnap, label: "Swells at the last report", color: "inherit"}, {resize}) : ""}</div>

<div class="grid grid-cols-1 spot-col">${buoyNow && buoySnap?.spectrum.length ? html`<div class="card">${resize(renderSpectrumHistogram(buoySnap.spectrum, {
  title: `Spectral energy, measured ${fmt.minuteStamp(buoySnap.sampleTs ?? buoySnap.spectrumTs)}`,
  partitions: partitionReading(buoySnap.spectrum)
}))}</div>` : ""}</div>

<div class="grid grid-cols-1 spot-col">${buoyNow && (buoySpectra.length || buoyEnergyRows.length) ? html`<div class="card">${resize(renderSwellEnergy(spectralPartitions(buoySpectra), buoyEnergyRows))}
  <div class="muted" style="font-size: 0.85em;">The ${BUOY_ENERGY_HOURS} hours up to the last report. Surfline-style kJ: height² × period², so long-period swell counts for a lot more. The line is the total; the bars split it by swell, colored by direction.</div>
</div>` : ""}</div>

<div class="section-head" id="forecast"><h2>Forecast</h2><span class="muted">models, not readings</span></div>

<div class="grid grid-cols-1 spot-col" id="swell-forecast">${swellForecastCard(swellFc, {resize})}</div>

<div class="grid grid-cols-1 spot-col">${(() => {
  // The page's live readings are newer than the day's file; use them where they overlap.
  const live = station.rows;
  const obs = [...hookipaToday.filter(d => !live.length || d.ts < live[0].ts), ...live];
  return forecastCard("hookipa", forecastRows, obs, {name: "Hoʻokipa forecast", resize});
})()}</div>

<div class="grid grid-cols-1 spot-col">${(() => {
  const live = stations[1].rows;
  const obs = [...kanahaToday.filter(d => !live.length || d.ts < live[0].ts), ...live];
  return forecastCard("kanaha", kanahaForecast, obs, {name: "Kanaha forecast", resize});
})()}</div>

<div class="grid grid-cols-1 spot-col">${currentForecastCard("maliko", currentFc, {name: "Current along Maliko → Kahului", resize})}</div>

```js
// The cards above load their data after the browser has jumped to a #forecast
// link, so jump again once they're in (only the first time; the wind refreshes).
buoyRows, swellLike, swellFc;
if (location.hash && !window.hashJumped) {
  window.hashJumped = true;
  requestAnimationFrame(() => document.getElementById(location.hash.slice(1))?.scrollIntoView());
}
```

## Runs in conditions similar to now

```js
// Only the last year's runs: older ones are too stale to compare with.
const yearAgo = Date.now() - 365 * 86400e3;
const recentRuns = nsRuns.filter(d => d.ts >= yearAgo);
const swellLike = similarBuoyRuns(recentRuns, runBuoy, buoyNow, top);
const windLike = similarRuns(recentRuns, "Maui North Shore", top).map(d => ({...d, buoy: runBuoy.get(d.id)?.primary}));
const withBuoy = nsRuns.filter(d => runBuoy.get(d.id)?.primary).length;
```

${buoyNow
  ? similarRunsCard(swellLike, top, {buoy: true, note: `Buoy like now: north shore runs whose mid-run Pauwela report was within ${fmt.height(BUOY_LIMITS.ft)}, ${BUOY_LIMITS.s} s and ${BUOY_LIMITS.deg}° of ${fmt.heightShort(buoyNow.height)} @ ${buoyNow.period.toFixed(0)}s from ${Math.round(buoyNow.direction)}°: ${swellLike.length} of the ${withBuoy} runs with buoy data, closest ${Math.min(10, swellLike.length)} shown.`})
  : html`<div class="card"><div class="muted">Buoy like now: the Pauwela buoy isn't reporting${buoyLast ? ` (no reports since ${fmt.minuteStamp(buoyLast.ts)}, ${fmt.relativeTime(buoyLast.ts)})` : ""}, so there's nothing to match. ${withBuoy} north shore runs have buoy data.</div></div>`}

${similarRunsCard(windLike, top, {station: "Hoʻokipa", region: "North shore", buoy: true})}

<a href="where.html?spot=maliko">See where people ride →</a>
