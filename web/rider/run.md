---
theme: dashboard
title: a downwind run
toc: true
---

```js
import {renderRun, createBuoySwellMarker} from "./components/map.js";
import {findCallouts} from "./components/callouts.js";
import {fastestKm} from "./components/fastest-km.js";
import {findWaves, MIN_SEC as WAVE_MIN_SEC} from "./components/waves.js";
import {beachColorScale} from "./components/beaches.js";
import {responsiveRunsTable} from "./components/runs-table.js";
import {responsiveSplitsTable} from "./components/splits-table.js";
import {responsiveSegmentTable} from "./components/segment-table.js";
import {lazy, lazyResize} from "./components/lazy.js";
import {LIVE_BUOYS, REGION_BUOYS} from "./components/buoy-map.js";
import {FOIL_THRESHOLD_KPH} from "./components/color.js";
import {zonesCard, zonesChart, zoneBounds, workoutBounds} from "./components/hr-zones.js";
import {windRoseOrigin, windRoseScale, addWindRose, WIND_SPEED_COLORS} from "./components/wind-rose.js";
import {summarizeSwellPartition, formatPrimaryLine, formatComponentLine, formatIndividualSwells as formatSwells, representativeSwellReading, primarySwell, PAUWELA_BUOY} from "./components/swell.js";
import {renderSpectrumHistogram, readingNear} from "./components/spectrum.js";
import {partitionReading, spectralPartitions} from "./components/spectral-partitions.js";
import {renderPartitionBubbles, renderPartitionCompass} from "./components/partitions.js";
import * as fmt from "./components/formatters.js";
import * as tl from "./components/timeline.js";
import {foilingSpeed} from "./components/speeds.js";
import {runRelevance} from "./components/relevance.js";
import {courses, courseOf, courseHref, standing, clock as courseClock, diff as courseDiff} from "./components/courses.js";
import {currentSummary, currentTile, currentChart} from "./components/current.js";
import {fetchMeta, fetchActivities, fetchRiders, riderNamer, rider, riderFile, fetchTogether, fetchRun, fetchWind, fetchSwell, fetchSwellSpectrum, fetchSwellPartitionWindow, buoySite, runMidpoint, BUOY_DATA_START, toHstParam, spectrumSampleTime, reportTimes, fetchCamReport, fetchPanoReport, fetchBeachLines, courseLinesFor, fetchRunJson, gearPhrase, fetchRunCurrent} from "./components/data.js";

// Every run, downwind or not: any run's page opens (the lists elsewhere
// show downwinds only).
const allRuns = await fetchMeta(() => riderFile('runs.csv'), {all: true});

const beachColor = beachColorScale(allRuns);

const runMetaMap = allRuns.reduce((m, r) => {
  m[r.id] = r
  return m;
}, {});

const urlParams = new URLSearchParams(window.location.search);
const thisId = urlParams.get("id");

const runMeta = runMetaMap[thisId] || d3.greatest(allRuns.filter(d => d.downwind !== false), d => d.ts);
// Which of the page's parts apply to this run (dwp #118, relevance.js):
// show.foil, show.downwind, show.foilDownwind.
const show = runRelevance(runMeta, await fetchActivities());
// Its activity's name ("SUP foil"), said at the top of the page.
const activityName = (await fetchActivities()).find(a => a.slug === runMeta.activity)?.name;
// Other riders who did this run too, if any.
const rodeWith = (await fetchTogether()).get(runMeta.id);
const nameOf = await riderNamer();
// Entered by hand (db/import-manual.sql): summary numbers only, and the map
// shows an approximate route.
const noTrack = !runMeta.has_track;
// Stats that come from the GPS track are empty for a run without one.
const known = (v, f) => (v == null || Number.isNaN(v) ? "—" : f(v));
```

# From ${runMeta.start_beach} to ${runMeta.end_beach}

<div>
    ${activityName ? `${activityName}${show.downwind ? " downwind" : ""} ·` : ""}
    ${fmt.date(runMeta.ts)} at ${fmt.time(runMeta.ts)}
    ${gearPhrase(runMeta) ? `on ${gearPhrase(runMeta)}` : ""}
    · ${html`<a href="track.html?id=${runMeta.id}">Open map</a>`}${runMeta.has_track ? (() => {
      // A quiet ▾ after Open map: the track and pins as a file.
      let pins = [];
      try { pins = runMeta.pins ? JSON.parse(runMeta.pins) : []; } catch {}
      const get = kind => e => { e.preventDefault(); e.target.closest("details").open = false; downloadGpx(runMeta, runCsv, savedPins ?? pins, kind,
        {callouts, courseLines, fastest: fastestSegment, waves}); };
      return html`<details class="dwp-download"><summary title="Download the track and pins">▾</summary><div>
        <a href="#" onclick=${get("gpx")}>GPX</a>
        <a href="#" onclick=${get("kml")} title="Shows each pin's icon in Google My Maps and Google Earth">KML</a></div></details>`;
    })() : ""}
    · ${editMenu}
    ${rodeWith ? html`· <a href="together.html?id=${runMeta.id}">Compare with ${rodeWith.map(t => nameOf(t.other_rider)).join(", ")}</a>` : ""}
</div>

```js
// The Edit menu (dwp #112), for the run's rider signed in on this browser
// (signin.md): equipment (#97), trim, top speed, split / join (#148) and pins (#192). Its panels open below
// the header; a change is on its way until the next publish shows it.
const editMenu = html`<details class="dwp-edit"><summary>Edit ▾</summary><div class="dwp-edit-items"></div></details>`;
const editBox = display(html`<div></div>`);
```

```js
import {deviceKey, lastAccount, refresh, canEdit, pendingGear, setRunGear, pendingEdits, editRun, editPins, editHistory, sendAgain, flush, watch, deleteRun, restoreRun, recentlyDeleted} from "./components/sign-in.js";
import {trimPanel, topSpeedPanel, splitPanel, pinsPanel} from "./components/run-edit.js";
import {downloadGpx} from "./components/gpx.js";
{
  const key = await deviceKey();
  const kinds = (await fetchActivities()).find(a => a.slug === runMeta.activity)?.kinds ?? [];
  const gearKinds = kinds.length ? kinds : ["board", "foil"];
  const runJson = runMeta.has_track ? fetchRunJson(runMeta) : Promise.resolve(null);
  let account = key ? lastAccount() : null;
  let gear = null;
  let open = null; // activity | gear | trim | speed | split | pins | history
  let shown = null; // the open panel, for its dispose
  let note = "";
  const back = `run.html?id=${runMeta.id}`;
  const signInHref = `signin.html?back=${encodeURIComponent(back)}`;
  const items = editMenu.querySelector(".dwp-edit-items");
  const refused = (_, why) => { note = `Not changed: ${why}`; draw(); };
  const saved = "Saved. The run shows it once it's published, in a minute or two.";

  const gearPanel = () => {
    const pending = pendingGear()[runMeta.id] ?? {};
    const picker = kind => {
      const mine = (gear ?? []).filter(g => g.kind === kind && !g.retired &&
        (!g.for || String(g.for).split(",").includes(runMeta.activity ?? "sup_foil"))).map(g => g.name);
      // fetchMeta shortens foil names and calls a missing foil "unknown foil"
      const shown = runMeta[kind] === "unknown foil" ? "" : runMeta[kind] ?? "";
      const full = mine.find(n => n.replace(/\s+\d+\.\d+ cm2/, "") === shown);
      const now = pending[kind] ?? full ?? shown;
      // what it was, for the edit: unsure when the published name is shortened and isn't one of theirs
      const was = pending[kind] !== undefined || (shown && !full) ? undefined : full ?? null;
      const names = [...new Set([now, ...mine].filter(n => n && n !== "unspecified"))];
      const select = html`<select>
        ${names.map(n => html`<option value=${n} selected=${n === now}>${n.replace(/^new /, "")}</option>`)}
        <option value="unspecified" selected=${!now || now === "unspecified"}>None</option>
        <option value="">New…</option>
      </select>`;
      select.onchange = () => {
        let name = select.value;
        if (!name) {
          const typed = prompt(`The new ${kind}'s full name, e.g. Kalama Gator 95`);
          if (!typed?.trim()) return draw();
          name = `new ${typed.trim()}`;
        }
        note = saved;
        setRunGear(runMeta.id, kind, name, refused, was).then(draw);
        draw();
      };
      return html`<label style="margin-right: 1rem">${kind[0].toUpperCase() + kind.slice(1)} ${select}</label>`;
    };
    return html`<div>${gearKinds.map(picker)}</div>`;
  };

  // The run's activity and whether it was a downwind (the phone apps' Edit
  // sheet has the same two). Only a downwind counts toward stats.
  const activityPanel = async () => {
    const acts = await fetchActivities();
    const pending = pendingEdits(runMeta.id);
    const nowAct = pending.activity?.to ?? runMeta.activity ?? "sup_foil";
    const nowDw = pending.downwind?.to ?? runMeta.downwind !== false;
    const select = html`<select>${acts.map(a => html`<option value=${a.slug} selected=${a.slug === nowAct}>${a.name}</option>`)}</select>`;
    select.onchange = () => {
      note = saved;
      editRun(runMeta.id, "activity", {action: "set", to: select.value}, refused, pending.activity?.to ?? runMeta.activity ?? undefined);
      draw();
    };
    const box = html`<input type="checkbox" checked=${nowDw}>`;
    box.onchange = () => {
      note = saved;
      editRun(runMeta.id, "downwind", {action: "set", to: box.checked}, refused, nowDw);
      draw();
    };
    return html`<div>
      <label style="margin-right: 1rem">Activity ${select}</label>
      <label>${box} Downwind</label>
      <p class="muted" style="margin: 0.4rem 0 0">Only downwinds count toward your stats.</p>
    </div>`;
  };

  const close = () => { open = null; draw(); };
  // The rider's runs that end right where this one starts and start right
  // where it ends: a split's two parts, which a join puts back together
  // (the bot checks it to the second: run_edits.split_off).
  const endOf = r => +r.ts / 1000 + (r.duration_sec ?? 0);
  const touching = (a, b) => a.has_track && b.has_track && Math.abs(+b.ts / 1000 - endOf(a)) <= 90;
  const prevRun = allRuns.find(r => r.id !== runMeta.id && touching(r, runMeta)) ?? null;
  const nextRun = allRuns.find(r => r.id !== runMeta.id && touching(runMeta, r)) ?? null;
  const ask = (what, fields, was) => {
    note = saved;
    open = null;
    editRun(runMeta.id, what, fields, refused, was).then(draw);
    draw();
  };
  const panels = {
    activity: {title: "Activity", make: activityPanel},
    gear: {title: "Equipment", make: async () => gearPanel()},
    trim: {title: "Trim", make: async () => trimPanel({
      meta: runMeta, recorded: runCsv, trim: (await runJson)?.trim, pending: pendingEdits(runMeta.id).trim,
      on: {
        save: async (start, end) => ask("trim", {action: "set", start: Math.round(start), end: Math.round(end)}, (await runJson)?.trim),
        auto: async () => ask("trim", {action: "auto"}, (await runJson)?.trim),
        undo: async () => ask("trim", {action: "undo"}, (await runJson)?.trim),
        cancel: close,
      }})},
    speed: {title: "Top speed", make: async () => topSpeedPanel({
      meta: runMeta, recorded: runCsv, dropped: (await runJson)?.dropped, pending: pendingEdits(runMeta.id).glitch,
      on: {
        drop: at => ask("glitch", {action: "drop", at: Math.round(at)}),
        restore: async () => ask("glitch", {action: "restore"}, (await runJson)?.dropped),
        cancel: close,
      }})},
    split: {title: "Split / join", make: async () => splitPanel({
      meta: runMeta, recorded: runCsv, prev: prevRun, next: nextRun, pending: pendingEdits(runMeta.id).split,
      on: {
        split: at => ask("split", {action: "split", at: Math.round(at)}),
        // A join is asked of the first part; this page may be the second.
        join: first => {
          note = first === runMeta.id ? saved
            : html`<span>Saved. Once it's published, the joined run is <a href="run.html?id=${first}">the first part</a>; this one goes away.</span>`;
          open = null;
          const second = first === runMeta.id ? nextRun?.id : runMeta.id;
          editRun(first, "split", {action: "join", with: second}, refused).then(draw);
          draw();
        },
        cancel: close,
      }})},
    pins: {title: "Pins", make: async () => pinsPanel({
      meta: runMeta, recorded: runCsv, trim: (await runJson)?.trim, pending: pendingEdits(runMeta.id).pins,
      host: document.querySelector(".run-map-slot [data-run-map]")?.glMap,
      on: {
        save: (edits, pins) => {
          note = saved;
          open = null;
          editPins(runMeta.id, edits, pins, refused).then(draw);
          pinsSaved(pins);
          draw();
        },
        cancel: close,
      }})},
    history: {title: "History", make: async () => historyPanel()},
  };

  // This run's edits from any of the rider's devices: what's waiting and how each went (dwp #175).
  const historyPanel = () => {
    const rows = editHistory(runMeta.id);
    const color = s => ["conflict", "refused", "failed"].includes(s) ? "var(--theme-red, #d73a49)"
      : ["applied", "same"].includes(s) ? "var(--theme-green, #2ea043)" : "var(--theme-foreground-muted)";
    const day = t => fmt.minuteStamp(t * 1000);
    return html`<div>
      ${rows.length ? rows.map(r => html`<div style="margin: 0 0 8px">
        <div>${r.what}</div>
        <div style="font-size: 0.85rem"><span style=${{color: color(r.replaced ? "replaced" : r.state)}}>${r.outcome}</span>
          <span class="muted"> · ${day(r.made)}${r.mine ? "" : " · another device"}</span>
          ${r.again ? html` <button class="dwp-edit-inline" onclick=${() => { note = saved; open = null; sendAgain(r.again, refused).then(draw); draw(); }}>Use mine</button>` : ""}</div>
      </div>`) : html`<p class="muted">No edits to this run in the last 30 days.</p>`}
      <div class="dwp-edit-buttons"><button class="dwp-edit-quiet" onclick=${close}>Close</button></div>
    </div>`;
  };

  // Delete (the deleted field): asked once, then gone from the lists at the
  // next publish. Restore here, or under Recently deleted on the rider's
  // page, imports its upload again.
  const day = fmt.minuteStamp(+runMeta.ts);
  const summary = {label: `${day}${runMeta.start_beach ? ` from ${runMeta.start_beach}` : ""}`, km: runMeta.distance_km, sec: runMeta.duration_sec};
  const deleteItem = () => html`<a href="#" class="dwp-edit-delete" onclick=${e => {
    e.preventDefault();
    editMenu.open = false;
    if (!confirm(`Delete ${summary.label}, ${fmt.distanceKm(summary.km ?? 0)}, ${fmt.seconds(summary.sec)}?\n\nYou can bring it back from Recently deleted for 30 days, without trims, top speed fixes, activity or pin changes made since.`)) return;
    deleteRun(runMeta.id, summary, refused).then(draw);
    open = null;
    note = html`<span>Deleted. It leaves your runs once published. <button class="dwp-edit-inline" onclick=${() => {
      note = "Bringing it back: it's imported again, as a new run.";
      restoreRun(runMeta.id, refused).then(draw);
      draw();
    }}>Undo</button></span>`;
    draw();
  }}>Delete…</a>`;

  const item = (label, what, hint) => html`<a href="#" onclick=${e => {
    e.preventDefault();
    editMenu.open = false;
    open = what;
    note = "";
    draw();
  }}>${label}${hint ? html`<span>${hint}</span>` : ""}</a>`;

  let pinCount = 0;
  try { pinCount = runMeta.pins ? JSON.parse(runMeta.pins).length : 0; } catch { pinCount = 0; }
  let drawn = 0;
  async function draw() {
    const mine = key && canEdit(account, rider);
    const pending = {...pendingEdits(runMeta.id), ...(Object.keys(pendingGear()[runMeta.id] ?? {}).length ? {gear: true} : {})};
    const onItsWay = what => pending[what] ? "on its way" : "";
    items.replaceChildren(...(mine ? [
      item("Activity…", "activity", onItsWay("activity") || onItsWay("downwind") || (activityName ? `${activityName}${show.downwind ? " downwind" : ""}` : "")),
      item("Equipment…", "gear", onItsWay("gear")),
      ...(runMeta.has_track ? [
        item("Trim…", "trim", onItsWay("trim")),
        item("Top speed…", "speed", onItsWay("glitch") || (runMeta.max_speed_kmh ? fmt.speed(runMeta.max_speed_kmh) : "")),
        item("Split / join…", "split", onItsWay("split") || (prevRun || nextRun ? "can join" : "")),
        item("Pins…", "pins", onItsWay("pins") || (pinCount ? `${pinCount}` : "")),
      ] : []),
      ...(editHistory(runMeta.id).length ? [item("History…", "history")] : []),
      ...(recentlyDeleted().some(d => d.run === runMeta.id) ? [] : [deleteItem()]),
    ] : [html`<a href=${signInHref}>${key && account?.status === "pending" ? "Finish signing in" : "Sign in"} to edit</a>`]));
    const n = ++drawn;
    shown?.dispose?.();
    shown = null;
    pinSlot.replaceChildren();
    if (!mine || !open) {
      editBox.replaceChildren(note || (mine && Object.keys(pending).length)
        ? html`<p class="muted" style="font-size: 0.85rem">${note || "A change is on its way; the run shows it once it's published."}</p>` : "");
      return;
    }
    const panel = await panels[open].make();
    if (n !== drawn) return panel.dispose?.(); // drawn again meanwhile
    shown = panel;
    if (open === "pins") {
      // Under the run's map, which it works on, scrolled to.
      editBox.replaceChildren();
      pinSlot.replaceChildren(html`<div class="card dwp-edit-card"><h3>Pins</h3>${panel}
        ${note ? html`<p class="muted" style="font-size: 0.85rem">${note}</p>` : ""}</div>`);
      document.querySelector(".run-map-card")?.scrollIntoView({behavior: "smooth", block: "start"});
      return;
    }
    editBox.replaceChildren(html`<div class="card dwp-edit-card">
      <h3>${panels[open].title}</h3>${panel}
      ${open === "gear" || open === "activity" ? html`<div class="dwp-edit-buttons"><button class="dwp-edit-quiet" onclick=${close}>Close</button></div>` : ""}
      ${note ? html`<p class="muted" style="font-size: 0.85rem">${note}</p>` : ""}
    </div>`);
  }
  draw();
  if (key) {
    riderFile("gear.csv").csv({typed: true}).catch(() => []).then(g => { gear = g; if (open === "gear") draw(); });
    refresh().then(a => { account = a; draw(); });
    watch(refused);
    flush();
  }
}
```

<div>${noTrack ? html`<p style="color: var(--theme-foreground-muted)"><b>No GPS track for this run.</b> Entered by hand from the watch summary; the gray line on the map is an approximate route between the beaches, and stats that need the track are left blank.</p>` : ""}</div>

```js
const [runTrack, wind, swell, swellSpectrum] = await Promise.all([
  fetchRun(runMeta), fetchWind(runMeta), fetchSwell(runMeta), fetchSwellSpectrum(runMeta)
]);
// The map draws the whole track (runTrack), but the charts, splits and
// speeds only use what was recorded: a synthesized stretch (synth_points in
// db/schema.sql) has a place and time but no speed or heart rate.
const runCsv = runTrack.filter(d => !d.synthetic);
const synthetic = runTrack.filter(d => d.synthetic);
// A run whose whole route is synthesized: its recorder saved none, so the
// route is borrowed from another rider's track of the same ride (runs.csv
// borrowed_route says whose). Like a run with no track, nothing below
// derives speeds, heart rate or foiling from it.
const borrowed = !noTrack && !runCsv.length && synthetic.length > 0;
const noRecorded = noTrack || !runCsv.length;
const synthStart = runCsv.at(-1);
const synthSummary = synthetic.length && synthStart ? {
  km: (synthetic.at(-1).distance - synthStart.distance) / 1000,
  sec: (synthetic.at(-1).ts - synthStart.ts) / 1000,
  from: synthStart.ts,
} : null;
// What the app that recorded it saw, for a run with GPS gaps (run_recorder
// in db/schema.sql, runs.csv recorder): each gap with the events around it.
const recorderGaps = (() => {
  let rows = [];
  try { rows = runMeta.recorder ? JSON.parse(runMeta.recorder) : []; } catch { rows = []; }
  const events = rows.filter(r => r.kind !== "gap");
  // A gap that begins before Start was pressed runs from a stale cached fix
  // (older apps kept it) to the first real one: not a gap in the run.
  const started = d3.min(events.filter(e => e.kind === "start"), e => e.t) ?? -Infinity;
  return rows.filter(r => r.kind === "gap" && r.until != null && r.t >= started).map(g => ({
    ...g, events: events.filter(e => e.t >= g.t - 60 && e.t <= g.until + 60),
    // The app says when it wasn't running: watchOS/Android paused it
    // (logged on the next tick, so up to ~30 s after) or it died and came back.
    paused: events.some(e => ["suspended", "relaunched", "orphan"].includes(e.kind) && e.t >= g.t && e.t <= g.until + 30),
  }));
})();
const gapClock = t => fmt.time(new Date(t * 1000));
const swellPrimary = primarySwell(swell);
const midRunSpectrumReading = readingNear(swellSpectrum, runMidpoint(runMeta));
const midRunPartitions = partitionReading(midRunSpectrumReading);

const fastestSegment = fastestKm(runCsv);
// Waves ridden (dwp #215): on any run but a foil downwind. On a foil a
// wave is a ride up on it, so a SUP foil session lists its waves rather
// than foil segments.
const allWaves = show.foilDownwind || noRecorded ? [] : findWaves(runCsv, {foil: show.foil});
// The shortest wave the page lists, a choice by the Waves list kept in this
// browser: 10 s on a foil, where lots of short pops up aren't rides (Dustin
// 2026-12-27); every wave findWaves keeps on a paddle.
const waveMinKey = `dwp-wave-min-${show.foil ? "foil" : "paddle"}`;
const waveMinDefault = +(localStorage.getItem(waveMinKey) ?? (show.foil ? 10 : WAVE_MIN_SEC));
// The start and finish lines the run is timed on (dwp #143).
const courseLines = courseLinesFor(await fetchBeachLines(), runMeta);
// How it did against the rider's other times on the course, same
// activity (dwp #147): rank, and how far off the best and median.
const onCourse = (() => {
  const c = courseOf(courses(allRuns.filter(d => d.activity === runMeta.activity)), runMeta);
  return c && c.runs.length > 1 ? {course: c, ...standing(c, runMeta)} : null;
})();

// Pins just saved show on the map at once, before they're published (dwp #192).
const callouts = findCallouts(savedPins ? {...runMeta, pins: JSON.stringify(savedPins.filter(p => !p.deleted))} : runMeta,
  runCsv, [fastestSegment], {foiling: show.foilDownwind});

const swellPartitionsByTimestamp = new Map(
  swell.map(({ts, values}) => [ts.getTime(), values])
);

function formatIndividualSwells(ts) {
  return formatSwells(swellPartitionsByTimestamp, ts);
}
```

<div>${recorderGaps.length === 0 ? "" : html`<details style="color: var(--theme-foreground-muted)"><summary><b>${recorderGaps.length === 1 ? "A gap" : `${recorderGaps.length} gaps`} in the recording</b> (no GPS for ${fmt.seconds(d3.sum(recorderGaps, g => g.until - g.t))}), and what the app saw</summary><ul>${
  recorderGaps.map(g => html`<li>No GPS ${gapClock(g.t)}–${gapClock(g.until)} (${fmt.seconds(g.until - g.t)}): ${
    g.paused ? "the app wasn't running" : g.beats ? "the app kept running (heart rate kept coming); only GPS was missing" : "the app kept running; only GPS was missing (no heart rate either, which often means the watch was under water)"
  }${g.events.length ? html`<ul>${g.events.map(e => html`<li>${gapClock(e.t)} ${e.kind}${e.detail ? `: ${e.detail}` : ""}</li>`)}</ul>` : ""}</li>`)
}</ul></details>`}</div>

<div>${borrowed ? html`<p style="color: var(--theme-foreground-muted)"><b>This run has no recording of its own.</b> The gray dashed line is ${runMeta.borrowed_route || "another rider's track of the same ride"}. Distance and total time come from it; speeds, heart rate and foiling stats are left out, since they'd be someone else's.</p>` : ""}</div>

<div>${synthSummary ? html`<p style="color: var(--theme-foreground-muted)"><b>Part of this track is synthesized.</b> The recording stopped at ${fmt.time(synthSummary.from)}; the gray dashed line is a guess at the rest, from a similar run fitted to where and when the run ended. Distance and total time include its ${fmt.distanceKm(synthSummary.km, 2)} and ${fmt.seconds(synthSummary.sec)}; speeds, heart rate and foiling stats only use the recorded part.</p>` : ""}</div>

<div class="card run-map-card"><div class="run-map-slot">${resize(width => renderRun(width, [runTrack], callouts, {
  // The wind at the hovered point (dwp #115).
  winds: [wind],
  additionalMarks: ({ d3, svg, width, height }) => {
    const scale = windRoseScale(width);
    const { size, centerX, centerY } = windRoseOrigin(16, 130, 0, scale);
    const inset = addWindRose(d3, svg, wind, {
      x: centerX,
      y: centerY,
      title: "Wind (avg)",
      scheme: WIND_SPEED_COLORS,
      scale
    });
    let buoyMarker = null;
    if (swell.length > 0 && (runMeta.region === 'Maui North Shore')) {
      const reading = representativeSwellReading(swell, runMeta);
      const summary = summarizeSwellPartition(reading.values);
      if (reading) {
        buoyMarker = createBuoySwellMarker(d3, svg, {
          lon: PAUWELA_BUOY.lon,
          lat: PAUWELA_BUOY.lat,
          summary: summary,
          tooltipText: `${fmt.time(reading.ts)}:\n${formatIndividualSwells(reading.ts)}`,
        });
      }
    }
    return {
      updateOnZoom: ({ transform, width, height }) => {
        buoyMarker?.update({ transform, width, height });
      },
      update: () => {
        inset.update({ x: centerX, y: centerY });
      }
    };
  },
  fastestSegments: [fastestSegment],
  courseLines,
}))}</div></div>

```js
// The Pins editor (dwp #192) opens here, under the map it puts the pins on.
const pinSlot = display(html`<div></div>`);
```

```js
// The pins as last saved on this browser and not yet published (or null):
// the map's callouts and the GPX link use them.
// Its own import: the Edit cell sets it, so this cell mustn't need that one.
import {pendingEdits as pendingOf} from "./components/sign-in.js";
const savedPins = Mutable(pendingOf(runMeta.id).pins ?? null);
const pinsSaved = pins => { savedPins.value = pins; };
```

<style>
.dwp-edit { display: inline-block; position: relative; }
.dwp-edit summary { list-style: none; cursor: pointer; display: inline-block; border: 1px solid var(--theme-foreground-faint);
  border-radius: 5px; padding: 0 8px; font-size: 0.85rem; }
.dwp-edit summary::-webkit-details-marker { display: none; }
.dwp-edit[open] summary { border-color: var(--theme-foreground-focus); }
.dwp-edit-items { position: absolute; z-index: 10; left: 0; top: calc(100% + 4px); min-width: 210px;
  background: var(--theme-background-alt); border: 1px solid var(--theme-foreground-faint); border-radius: 8px;
  box-shadow: 0 8px 24px #0006; overflow: hidden; }
.dwp-edit-items a { display: flex; justify-content: space-between; gap: 1rem; padding: 7px 12px; color: inherit;
  text-decoration: none; border-bottom: 1px solid var(--theme-foreground-faintest); }
.dwp-edit-items a:last-child { border-bottom: none; }
.dwp-edit-items a:hover { background: var(--theme-foreground-faintest); }
.dwp-edit-items a.dwp-edit-delete { color: var(--theme-red, #d73a49); }
.dwp-edit-items a span { color: var(--theme-foreground-muted); font-size: 0.8rem; }
.dwp-edit-card h3 { margin: 0 0 8px; }
.dwp-edit-buttons { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 10px; }
.dwp-edit-buttons button { font: inherit; font-size: 0.85rem; padding: 3px 10px; border-radius: 5px; cursor: pointer;
  border: 1px solid var(--theme-foreground-faint); background: none; color: inherit; }
.dwp-edit-buttons button:disabled { opacity: 0.5; cursor: default; }
.dwp-edit-inline { font: inherit; font-size: 0.85rem; padding: 2px 9px; margin-left: 4px; border-radius: 5px; cursor: pointer;
  border: 1px solid var(--theme-foreground-faint); background: none; color: inherit; }
.dwp-edit-inline:disabled { opacity: 0.5; cursor: default; }
.dwp-edit-buttons .dwp-edit-primary { background: var(--theme-foreground-focus); border-color: var(--theme-foreground-focus); color: #fff; }
.dwp-edit-buttons .dwp-edit-quiet { color: var(--theme-foreground-muted); }
/* Hold the map's space while the track loads, so the page doesn't jump when
   it appears. Mirrors mapHeight() in components/map.js. */
.run-map-card { container-type: inline-size; }
.dwp-download { display: inline-block; position: relative; }
.dwp-download summary { list-style: none; cursor: pointer; color: var(--theme-foreground-muted); padding: 0 0.2em; }
.dwp-download summary::-webkit-details-marker { display: none; }
.dwp-download > div { position: absolute; z-index: 10; left: 0; top: 1.4em; background: var(--theme-background); border: 1px solid var(--theme-foreground-faintest);
  border-radius: 6px; padding: 4px 0; box-shadow: 0 2px 8px #0003; white-space: nowrap; }
.dwp-download > div a { display: block; padding: 2px 12px; }
.run-map-slot {
  min-height: 360px;
  min-height: min(max(50cqw, min(100cqw, 360px)), max(320px, 75vh));
}
</style>

```js
// The ocean current along the run (dwp #241): none for runs away from
// Kīhei and the north shore. Only its own tile and chart wait for it.
const runCurrent = await fetchRunCurrent(runMeta);
const currentSum = currentSummary(runCurrent);
```

## At a Glance

<div class="grid grid-cols-4" style="grid-auto-rows: auto;">
  <div class="card">
    <h2>Total Time${synthSummary ? "*" : ""}</h2>
    <span class="big">${fmt.seconds(runMeta.duration_sec)}</span>
    ${synthSummary ? html`<div style="color: var(--theme-foreground-muted); font-size: 0.85em">* includes ${fmt.seconds(synthSummary.sec)} synthesized</div>` : ""}
  </div>
  ${show.foil ? html`<div class="card">
    <h2>Foiling Time</h2>
    <span class="big">
        ${known(runMeta.duration_on_foil, d => `${fmt.seconds(d)} (${(runMeta.pct_time_on_foil * 100).toFixed(0)}%)`)}
    </span>
  </div>` : ""}
  <div class="card">
    <h2>Distance Traveled${synthSummary ? "*" : ""}</h2>
    <span class="big">${fmt.distanceKm(runMeta.distance_km, 2)}</span>
    ${synthSummary ? html`<div style="color: var(--theme-foreground-muted); font-size: 0.85em">* includes ${fmt.distanceKm(synthSummary.km, 2)} synthesized</div>` : ""}
  </div>
  ${show.foil ? html`<div class="card">
    <h2>Distance Traveled on Foil</h2>
    <span class="big">${known(runMeta.distance_on_foil, d => `${fmt.distanceKm(d / 1000, 2)} (${(runMeta.pct_dist_on_foil * 100).toFixed(0)}%)`)}</span>
  </div>` : ""}
  ${show.foilDownwind ? html`<div class="card">
    <h2>First Paddle Up</h2>
    <span class="big">${noRecorded ? "—" : runMeta.distance_to_first_paddle_up ? fmt.distanceM(runMeta.distance_to_first_paddle_up) : "LOL"}</span>
  </div>` : ""}
  ${show.foilDownwind ? html`<div class="card">
    <h2>Paddle Ups</h2>
    <span class="big">${noRecorded ? "—" : runMeta.paddle_up_count || 0}</span>
  </div>` : ""}
  <div class="card">
    <h2>Max Speed</h2>
    <span class="big">${known(runMeta.max_speed_kmh, fmt.speed)}</span>
  </div>
  <div class="card">
    <h2>Best km</h2>
    <span class="big">${known(runMeta.max_speed_1k, fmt.kmTime)}</span>
  </div>
  ${runMeta.course_sec != null ? html`<div class="card">
    <h2>Course Time</h2>
    <span class="big">${fmt.seconds(runMeta.course_sec)}</span>
    <div style="color: var(--theme-foreground-muted); font-size: 0.85em">${runMeta.start_beach} start line to ${runMeta.end_beach} finish line, ${fmt.distanceKm(runMeta.course_distance / 1000, 2)}</div>
  </div>` : ""}
  ${onCourse ? html`<a class="card" style="color: inherit; text-decoration: none" href=${courseHref(onCourse.course) + (runMeta.activity ? `&activity=${encodeURIComponent(runMeta.activity)}` : "")}>
    <h2>On This Course</h2>
    <span class="big">#${onCourse.rank} <span style="font-size: 0.6em; color: var(--theme-foreground-muted)">of ${fmt.comma(onCourse.n)}</span></span>
    <div style="color: var(--theme-foreground-muted); font-size: 0.85em">${onCourse.rank === 1 ? "The best" : `${courseDiff(onCourse.vsBest)} vs best`} · ${courseDiff(onCourse.vsMedian)} vs median ${courseClock(onCourse.course.median)} →</div>
  </a>` : ""}
  ${show.foilDownwind ? html`<div class="card">
    <h2>Longest Continuous Foiling Segment</h2>
    <span class="big">
        ${known(runMeta.longest_segment_distance, d => `${fmt.distanceKm(d / 1000, 2)} / ${fmt.timeDiff(runMeta.longest_segment_start, runMeta.longest_segment_end)}`)}
    </span>
  </div>` : ""}
  ${waves.length ? html`<div class="card">
    <h2>Waves</h2>
    <span class="big">${waves.length}</span>
    <div class="muted">longest ${fmt.seconds(d3.max(waves, w => w.sec))} · fastest ${fmt.speed(d3.max(waves, w => w.top))}</div>
  </div>` : ""}
  <div class="card">
    <h2>Furthest From Land</h2>
    <span class="big">${known(runMeta.max_distance, d => fmt.distanceKm(d / 1000, 2))}</span>
  </div>
  <div class="card">
    <h2>${noRecorded || !show.foilDownwind ? "Heart Rate" : "Foiling Heart Rate"}</h2>
    <span class="big">${noRecorded ? known(runMeta.avg_foiling_hr, d => `${fmt.hr(d)} avg`)
      : show.foilDownwind ? html`${fmt.hr(runMeta.avg_foiling_hr || 0)} (min: ${fmt.hr(runMeta.min_foiling_hr || 0)})`
      // Not a foil downwind: the whole run's, when there is any.
      : known(d3.mean(runCsv, d => d.hr), d => html`${fmt.hr(d)} avg (max: ${fmt.hr(d3.max(runCsv, d => d.hr))})`)}</span>
  </div>
  <div class="card">
      <h2>Conditions</h2>
      <span class="big">
          ${fmt.wind(runMeta.avg_wavg, runMeta.avg_wgust, runMeta.avg_wdir)}
      </span>
  </div>
  ${currentTile(currentSum)}
  ${show.downwind ? html`<div class="card">
    <h2>Experience Going In</h2>
    <span class="big">${fmt.hours(runMeta.sec_before)}</span>
    <div class="muted">${fmt.hours(runMeta.foil_sec_before)} on foil · ${fmt.distanceKm(runMeta.odometer_km, 0)} (${fmt.distanceKm(runMeta.foil_km_before, 0)} on foil) · run #${fmt.comma(runMeta.runs_before + 1)}</div>
  </div>` : ""}
</div>

```js
// Waves ridden (dwp #215), one line each so it wraps on a phone. Each
// links to itself (#wave-2): the run's map zooms to it and draws it.
function showWave(i, scroll = true) {
  const w = waves[i];
  const map = document.querySelector(".run-map-slot [data-run-map]")?.glMap;
  if (!w || !map) return;
  const coords = runCsv.slice(w.start, w.end + 1).filter(d => d.lat != null).map(d => [d.lon, d.lat]);
  if (!coords.length) return;
  const draw = () => {
    const data = {type: "Feature", geometry: {type: "LineString", coordinates: coords}};
    if (map.getSource("dwp-wave")) map.getSource("dwp-wave").setData(data);
    else {
      map.addSource("dwp-wave", {type: "geojson", data});
      map.addLayer({id: "dwp-wave", type: "line", source: "dwp-wave",
        paint: {"line-color": "#ff00c8", "line-width": 6, "line-opacity": 0.85}});
    }
    const lons = coords.map(c => c[0]), lats = coords.map(c => c[1]);
    map.fitBounds([[Math.min(...lons), Math.min(...lats)], [Math.max(...lons), Math.max(...lats)]],
      {padding: 80, maxZoom: 17});
  };
  if (map.isStyleLoaded()) draw(); else map.once("idle", draw);
  if (scroll) document.querySelector(".run-map-card")?.scrollIntoView({behavior: "smooth", block: "start"});
}
const waveAt = /^#wave-(\d+)$/.exec(location.hash);
// Once: changing the shortest wave redefines showWave, not the page's link.
if (waveAt && !globalThis.dwpWaveShown) { globalThis.dwpWaveShown = true; setTimeout(() => showWave(+waveAt[1] - 1), 500); }
```

```js
if (allWaves.length) display(html`<h2 id="waves">Waves</h2>`);
const waveMinInput = Inputs.select([...new Set([WAVE_MIN_SEC, 5, 10, 15, 20, 30, waveMinDefault])].sort((a, b) => a - b),
  {label: "Shortest", value: waveMinDefault, format: s => `${s} s`});
waveMinInput.addEventListener("input", () => localStorage.setItem(waveMinKey, waveMinInput.value));
const waveMin = allWaves.length ? view(waveMinInput) : waveMinDefault;
```

```js
const waves = allWaves.filter(w => w.sec >= waveMin);
```

```js
if (allWaves.length) display(html`<p class="muted">${show.foil ? `Rides up on the foil, over ${fmt.speedWhole(11)} for ${waveMin} s or more.` : `Rides at least twice the pace you were paddling around them, ${fmt.speedWhole(10)} or faster, for ${waveMin} s or more.`} ${waves.length ? "Tap one to see it on the map." : ""}</p>
<ol style="padding-left: 1.6em; max-width: 40em">${waves.map((w, i) => html`<li style="margin: 0.25em 0">
  <a href="#wave-${i + 1}" onclick=${e => { e.preventDefault(); history.replaceState(null, "", `#wave-${i + 1}`); showWave(i); }}><b>${fmt.time(new Date(w.t * 1000))}</b></a> · ${fmt.seconds(w.sec)} · ${fmt.distanceM(w.meters)} ·
  up to <b>${fmt.speed(w.top)}</b>${show.foil ? "" : html` <span class="muted">(${w.times.toFixed(1)}× your ${fmt.speed(w.pace)} paddling)</span>`}
</li>`)}</ol>`);
```

## Speed

```js
// On and off foil, for an activity that rides one. Without a foil it's
// all one line, in a color that doesn't say "off foil" (dwp #118).
const foilKph = show.foil ? FOIL_THRESHOLD_KPH : Infinity;
const offColors = show.foil ? {fill: "#500", stroke: "#900"} : {fill: "#123", stroke: "steelblue"};
const onFoil = runCsv.map(d => ({...d, speed: d.speed > foilKph ? d.speed : null}));
const offFoil = runCsv.map(d => ({...d, speed: d.speed > foilKph ? null : d.speed}));

const segments = tl.segmentStats(tl.computeSegments(runCsv));

// Plot evaluates a tip's title for every point up front, so describe each
// segment once and share the text across its points.
const segmentDescs = new Map();
function segmentTip(d) {
  if (!show.foil) return `${fmt.time(d.ts)}\n${fmt.speed(d.speed)}${d.hr ? `\n${fmt.hr(d.hr)}` : ""}`;
  const seg = segments.find(s => d.ts >= s.start && d.ts <= s.end);
  if (!seg) return null;
  if (!segmentDescs.has(seg)) {
    // A GPS spike can outrun the max the watch reported for the whole run.
    const maxSpeed = Math.min(seg.speed_max ?? Infinity, runMeta.max_speed_kmh ?? Infinity);
    segmentDescs.set(seg, [
      `${seg.label} segment`,
      `Duration: ${fmt.timeDiff(seg.start, seg.end)}`,
      `Distance Traveled: ${fmt.distanceM(seg.distance)}`,
      `Nearest Land: ${known(seg.land_avg, fmt.distanceM)}`,
      `Max speed: ${known(maxSpeed, fmt.speed)}`,
      `Average speed: ${known(seg.speed_avg, fmt.speed)}`,
      `Pace: ${seg.speed_avg ? fmt.pace(seg.speed_avg) : '—'}`,
      `Average HR: ${known(seg.hr_avg, fmt.hr)}`,
      `Max HR: ${known(seg.hr_max, fmt.hr)}`,
      `Min HR: ${known(seg.hr_min, fmt.hr)}`
    ].join('\n'));
  }
  return segmentDescs.get(seg);
}
```

<div class="card">${
    noRecorded ? html`<p>No GPS track, so no speed over time.</p>` :
    resize(width => Plot.plot({
        title: "Speed",
        width, x: {tickFormat: fmt.clock}, y: fmt.speedScale,
        marks: [
            Plot.areaY(runCsv, { x: "ts", y: d => d.speed <= foilKph ? d.speed : null, fill: offColors.fill, stroke: "none" }),
            Plot.areaY(runCsv, { x: "ts", y: d => d.speed > foilKph  ? d.speed : null, fill: "#030", stroke: "none" }),
            Plot.lineY(onFoil, { x: "ts", y: "speed", stroke: "#050" }),
            Plot.lineY(offFoil, { x: "ts", y: "speed", stroke: offColors.stroke }),
            Plot.lineY(runCsv, { x: "ts", y: "avg_speed_1k", stroke: "#808",
                                 opacity: 0.5, strokeWidth: 5 }),
            Plot.crosshair(runCsv, {x: "ts", y: "speed"}),
            Plot.tip(runCsv, Plot.pointer({
                x: "ts",
                y: "speed", fontSize: 15,
                title: segmentTip
            }))
        ]
    }))
}</div>

<!-- The same segments the tip above describes, without the hover (dwp #85). -->
```js
// Foil up and down segments: only for a foil downwind (a foil session
// that isn't one lists its waves instead).
if (show.foilDownwind) display(html`<div class="card">${
    noRecorded ? html`<p>No GPS track, so no segments.</p>` :
    lazy(() => responsiveSegmentTable(Inputs, htl, segments), {height: 400})
}</div>`);
```

```js
// Distance on foil over time on it (speeds.js), as the foils page and bot say.
const foilSpeed = foilingSpeed(runMeta);
```

<div class="grid grid-cols-4" style="grid-auto-rows: auto;">
    <div class="card">
      <h2>Average Speed</h2>
      <span class="big">${known(runMeta.avg_speed_kmh, fmt.speed)}</span>
    </div>
    ${show.foil ? html`<div class="card">
      <h2>Average Foiling Speed</h2>
      <span class="big">${noRecorded || foilSpeed == null ? "—" : `${fmt.speed(foilSpeed)} (${fmt.pace(foilSpeed)})`}</span>
    </div>` : ""}
    <div class="card">
      <h2>Max Speed</h2>
      <span class="big">${known(runMeta.max_speed_kmh, fmt.speed)}</span>
    </div>
    <div class="card">
      <h2>Best km</h2>
      <span class="big">${known(runMeta.max_speed_1k, fmt.kmTime)}</span>
    </div>
</div>

## Conditions

<div class="card">${
wind && wind.length > 0
  ? lazyResize((width) => Plot.plot({
      title: "Wind",
      color: { legend: true },
      width,
      x: {tickFormat: fmt.clock},
      y: { ...fmt.windScale, domain: [0, fmt.windOf(d3.max(wind, d => Math.max(d.wavg, d.wgust))) * 1.1] },
      marks: [
        Plot.areaY(wind, { x: "ts", y: "wgust", curve: 'basis', fill: "#dbeafe", fillOpacity: 0.3 }),
        Plot.areaY(wind, { x: "ts", y: "wavg",  curve: 'basis', fill: "#93c5fd", fillOpacity: 0.4 }),
        Plot.areaY(wind, { x: "ts", y: "wlull",  curve: 'basis', fill: "#3b82f6", fillOpacity: 0.5 }),
        //
        Plot.lineY(wind, { x: "ts", y: "wlull", curve: 'basis', stroke: "#2563eb", strokeWidth: 2 }),
        Plot.lineY(wind, { x: "ts", y: "wavg",  curve: 'basis', stroke: "#1e40af",  strokeWidth: 2.5 }),
        Plot.lineY(wind, { x: "ts", y: "wgust", curve: 'basis', stroke: "#1e3a8a", strokeWidth: 2 }),
        Plot.vector(wind, { x: "ts", y: "wavg",
          length: 30,
          rotate: d => d.wdir + 180,
          anchor: "middle",
          stroke: "#dc2626",
          strokeWidth: 4
        }),
        Plot.tip(wind, Plot.pointer({
          x: "ts",
          y: "wavg",
          fontSize: 15,
          title: d => `${fmt.time(d.ts)}: ${fmt.windValue(d.wavg)} @ ${Math.round(d.wdir)}°`
        }))
      ]
    }))
  : html`<p>No wind data found for this run.</p>`
}</div>

<div>${runCurrent.length && runCsv.length ? html`<div class="card">${lazyResize(width => currentChart(runCurrent, {start: runCsv[0].ts, end: runCsv.at(-1).ts, width}))}
  <div class="muted" style="font-size: 0.85em">Modeled current a few km offshore, along the way you were going each minute: above the line it pushed you along, below it held you back; the grey band is slack (under 0.2 kn). Gaps are stops.</div>
</div>` : ""}</div>

```js
const camReport = await fetchCamReport(runMeta, runCsv);
const panoReport = await fetchPanoReport(runMeta, runCsv);
```

<div>${camReport ? camCard(camReport) : ""}</div>

<div>${panoReport.length ? panoCard(panoReport) : ""}</div>

```js
// The Wailea cam's water motion near when the run passed it
// (fetchCamReport). dx < 0 is right to left in the picture: down the coast
// toward Makena, the way a north run goes.
// The hillside panorama's crops the run went through (fetchPanoReport),
// each from about when the rider was in it.
function panoCard(shots) {
  return html`<div class="card">
    <h2><a href="https://alertwest.live/cam-console/15812" target="_blank">Wailea hillside panorama</a></h2>
    ${shots.map(s => {
      const mins = Math.round((s.ts - s.at) / 60000);
      const when = mins === 0 ? "as you went through" : `${Math.abs(mins)} min ${mins < 0 ? "before" : "after"} you went through`;
      return html`<div style="margin-top: 0.5rem">
        <div style="color: var(--theme-foreground-muted); font-size: 0.85em">${s.label}, ${fmt.clock(s.ts)} (${when})</div>
        <a href=${s.url} target="_blank"><img src=${s.url} alt="${s.label} from the hillside panorama" style="width: 100%; border-radius: 4px; margin-top: 0.15rem"></a>
      </div>`;
    })}
  </div>`;
}

function camCard({reading: r, images, at, passed}) {
  const mins = Math.round((r.ts - at) / 60000);
  const when = mins === 0 ? "as you passed" : `${Math.abs(mins)} min ${mins < 0 ? "before" : "after"} ${passed ? "you passed" : "you finished"}`;
  const toward = r.dx < 0 ? "toward Makena" : "toward Kihei";
  const share = r.dx < 0 ? r.left : r.right;
  const img = images.flow ?? images.frame;
  return html`<div class="card">
    <h2><a href="https://www.grandwailea.com/grand-wailea-maui-webcam" target="_blank">Wailea cam</a>, ${fmt.clock(r.ts)} <span style="color: var(--theme-foreground-muted); font-weight: normal">(${when})</span></h2>
    <p style="margin: 0.25rem 0 0.5rem">Water moving ${toward} at ${Math.abs(r.dx).toFixed(1)} px/s
      (${Math.round(100 * share)}% of the moving water)${r.whitecaps != null ? html` · ${r.whitecaps} whitecap${r.whitecaps === 1 ? "" : "s"}` : ""}</p>
    ${img ? html`<a href=${images.frame ?? img} target="_blank"><img src=${img} alt="Wailea cam water with motion arrows" style="width: 100%; border-radius: 4px"></a>` : ""}
  </div>`;
}
```

<div>${
  // Swell comes from the Pauwela buoy, which only describes the North Shore.
  buoySite(runMeta) == null ? "" : html`<div class="card">${
swellPrimary && swellPrimary.length > 0
  ? lazyResize((width) => Plot.plot({
      title: "Swell",
      color: { legend: true },
      width,
      x: {tickFormat: fmt.clock},
      y: { domain: [0, d3.max(swellPrimary, d => d.wave_height * 1.1)] },
      marks: [
        Plot.areaY(swellPrimary, { x: "ts", y: "wave_height", curve: 'basis', fill: "#3b82f6", fillOpacity: 0.5 }),
        Plot.lineY(swellPrimary, { x: "ts", y: "wave_height", curve: 'basis', stroke: "#2563eb", strokeWidth: 2 }),
        Plot.vector(swellPrimary, { x: "ts", y: "wave_height",
          length: 30,
          rotate: d => d.wave_direction + 180,
          anchor: "middle",
          stroke: "#dc2626",
          strokeWidth: 4
        }),
        Plot.tip(swellPrimary, Plot.pointer({
          x: "ts",
          y: "wave_height",
          fontSize: 15,
          title: d => [
            `${fmt.time(d.ts)}:`,
            formatIndividualSwells(d.ts)
          ].filter(Boolean).join("\n")
        }))
      ]
    }))
  : html`<p>No swell data found for this run.</p>`
}</div>`
}</div>

```js
// Every buoy that reported during the run (or in the hour before it, since
// some report hourly), linked to its page on the hub at the run's end.
// The region's relevant buoys (REGION_BUOYS) come first.
const runEnd = new Date(runMeta.ts.getTime() + runMeta.duration_sec * 1000);
const buoyLinks = await (async () => {
  const from = new Date(runMeta.ts.getTime() - 3600 * 1000);
  const sites = Object.entries(LIVE_BUOYS).filter(([, b]) => runEnd >= b.start).map(([site]) => site);
  const had = await Promise.all(sites.map(async site => (await fetchSwellPartitionWindow(site, from, runEnd)).length > 0));
  const up = sites.filter((_, i) => had[i]);
  const nearby = (REGION_BUOYS[runMeta.region] ?? []).filter(s => up.includes(s));
  return {nearby, others: up.filter(s => !nearby.includes(s))};
})();
const buoyLink = site => html`<a href="https://downwind.pro/buoy/${site}.html?t=${toHstParam(runEnd)}">${LIVE_BUOYS[site].name}</a>`;
const buoyList = sites => sites.flatMap((s, i) => i ? [" · ", buoyLink(s)] : [buoyLink(s)]);
```

<div>${
  buoyLinks.nearby.length + buoyLinks.others.length === 0 ? "" : html`<p>Buoys during this run: ${
    buoyLinks.nearby.length ? html`<strong>${buoyList(buoyLinks.nearby)}</strong>` : ""
  }${buoyLinks.nearby.length && buoyLinks.others.length ? " · " : ""}${
    buoyLinks.others.length ? html`<span style="color: var(--theme-foreground-muted)">${buoyList(buoyLinks.others)}</span>` : ""
  }</p>`
}</div>

<div>${
  // The Pauwela buoy only describes North Shore conditions.
  buoySite(runMeta) == null ? "" :
  swellSpectrum.length === 0
    ? html`<p>No Pauwela buoy spectra for this run (captured since ${fmt.date(BUOY_DATA_START)}).</p>`
    : html`
<p>Buoy: <a href="buoy.html?t=${toHstParam(new Date(runMeta.ts.getTime() + runMeta.duration_sec * 1000))}">full report at the end of this run</a> · <a href="buoy.html?a=${runMeta.id}#compare">compare with now or another run</a>.</p>
<div class="grid grid-cols-2">
  <div class="card">${
  midRunPartitions.length > 0
    ? lazyResize(renderPartitionCompass(midRunPartitions, {
        title: `Swell Direction — ${fmt.clock(spectrumSampleTime(midRunSpectrumReading[0].ts, reportTimes(swell)))}`
      }))
    : ""
  }</div>
  <div class="card">${lazyResize(renderSpectrumHistogram(midRunSpectrumReading, {
    title: `Spectral Energy — ${fmt.clock(spectrumSampleTime(midRunSpectrumReading[0].ts, reportTimes(swell)))}`,
    partitions: midRunPartitions
  }))}</div>
</div>
<div class="card">${lazyResize(renderPartitionBubbles(spectralPartitions(swellSpectrum), {
  title: "Wave Partitions (faded: the hours before the run)",
  run: {start: runMeta.ts, end: new Date(runMeta.ts.getTime() + runMeta.duration_sec * 1000)}
}))}</div>`
}</div>

<div>${
  // Pauwela buoy partitions, North Shore only.
  buoySite(runMeta) == null ? "" : html`<div class="card">${
swell.length > 0
  ? html`<h2>Individual Swells</h2><div>${
      swell.map(({ts, values}) => {
        const { primary, components } = summarizeSwellPartition(values);
        return html`
        <div style="margin-bottom: 1em;">
          <strong>${fmt.time(ts)}${primary ? html` — ${formatPrimaryLine(primary)}` : ''}</strong>
          <ul style="margin: 0.25em 0 0 1em;">
            ${components.map(d => html`
              <li>${formatComponentLine(d)}</li>
            `)}
          </ul>
        </div>
      `})
    }</div>`
  : html`<p>No individual swell data found for this run.</p>`
}</div>`
}</div>


## Splits

```js
const splits = tl.computeSplits(runCsv, fmt.distanceUnitM);
```

```js
noRecorded ? html`<p>No GPS track, so no splits.</p>` : lazy(() => responsiveSplitsTable(Inputs, htl, splits), {height: 500})
```

<div class="card">${
  noRecorded ? html`<p>No GPS track, so no speed by ${fmt.distanceLabel}.</p>` : lazyResize((width) => Plot.plot({
      title: "Speed",
      color: { legend: true },
      width, x: { interval: 1, label: fmt.distanceLabel }, y: fmt.speedScale,
      marks: [
        Plot.rect(splits,{x:"split",y1:"min_speed",y2:"max_speed", fill: "green", opacity: 0.2,
          title: d => `${fmt.speedNoUnit(d.min_speed)}–${fmt.speed(d.max_speed)}\n${fmt.pace(d.avg_speed)}\n${fmt.speed(d.avg_speed)} avg`
        }),
        Plot.line(splits, {x: "split", y: "avg_speed", stroke: "green", strokeWidth: 2})
      ]
    })
    )
}</div>

<div class="card">${
  noRecorded ? html`<p>No GPS track, so no pace by ${fmt.distanceLabel}.</p>` : lazyResize((width) => Plot.plot({
      title: "Pace",
      color: { legend: true },
      clip: true,
      // Foil paces sit under 5 min/km; a paddle's are slower (dwp #118).
      // avg_pace is per split, so per mile in miles.
      y: { domain: [1, show.foil ? Math.min(5 * fmt.distanceUnitM / 1000, Math.max(...splits.map(d => d.avg_pace))) : Math.max(...splits.map(d => d.avg_pace))]},
      width, x: { interval: 1, label: fmt.distanceLabel },
      marks: [
        Plot.barY(splits,{x:"split",y:"avg_pace", fill: "green", opacity: 0.2,
          title: (d => `${fmt.pace(d.avg_speed)}\n${fmt.speed(d.avg_speed)}`) }),
        // Plot.line(splits, {x: "split", y: "max_pace", stroke: "green", strokeWidth: 2})
      ]
    })
    )
}</div>

<div class="card">${
  noRecorded ? html`<p>No GPS track, so no heart rate by ${fmt.distanceLabel}.</p>` : !hasHr ? html`<p>No heart rate recorded.</p>` : lazyResize((width) => Plot.plot({
      title: "Heart Rate",
      color: { legend: true },
      width, x: { interval: 1, label: fmt.distanceLabel },
      marks: [
        Plot.rect(splits,{x:"split",y1:"min_hr",y2:"max_hr", fill: 'red', opacity: 0.2,
          title: d => `${d.min_hr} - ${d.max_hr} bpm`
        }),
        Plot.line(splits, {x: "split", y: "avg_hr", stroke: "red", strokeWidth: 2})
      ]
    })
    )
}</div>

<div class="card">${
noRecorded ? html`<p>No GPS track, so no heart rate over time.</p>` : !hasHr ? html`<p>No heart rate recorded.</p>` :
lazyResize((width) => {
  const maxSpeed = d3.max([...onFoil, ...offFoil], d => d.speed);
  const maxHr = d3.max(runCsv, d => d.hr);
  const y2 = d3.scaleLinear([0, maxHr], [0, maxSpeed]);
  return Plot.plot({
    title: "Heart Rate vs. Speed",
    color: { legend: true },
    width,
    x: {tickFormat: fmt.clock},
    y: { ...fmt.speedScale, label: `Speed (${fmt.speedLabel})` },
    marks: [
    Plot.areaY(runCsv, { x: "ts", y: d => d.speed <= foilKph ? d.speed : null, fill: offColors.fill, stroke: "none" }),
    Plot.areaY(runCsv, { x: "ts", y: d => d.speed > foilKph  ? d.speed : null, fill: "#030", stroke: "none" }),
    Plot.lineY(onFoil,  { x: "ts", y: "speed", stroke: "#050" }),
    Plot.lineY(offFoil, { x: "ts", y: "speed", stroke: offColors.stroke }),
    Plot.axisY({ anchor: "left", label: `Speed (${fmt.speedLabel})` }),
      Plot.axisY(y2.ticks(), {
        anchor: "right",
        label: "Heart Rate (bpm)",
        y: y2,
        tickFormat: y2.tickFormat(),
        // color: "red"
      }),
      Plot.line(runCsv, Plot.mapY((D) => D.map(y2), {
        x: "ts",
        y: d => d.hr,
        stroke: "red",
        strokeWidth: 2
      })),
      Plot.tip(runCsv, Plot.pointer({
        x: "ts",
        y: d => y2(d.hr),
        fontSize: 15,
        title: d => `${fmt.time(d.ts)}\n${fmt.hr(d.hr)}\n${fmt.speed(d.speed)}`
      }))
    ]
  });
})
}</div>

```js
// Heart rate zones: the ones the run's workout was recorded with (Apple
// Health, sent by the phone) when there are some, else from the rider's
// max heart rate (riders.csv): theirs from the bot's !maxhr, else worked
// out from their runs.
const hrRider = (await fetchRiders()).find(r => r.rider === (runMeta.rider ?? rider));
const maxHr = hrRider?.maxHr;
const appleBounds = workoutBounds(runMeta.hr_zones);
const hrBounds = appleBounds ?? (maxHr ? zoneBounds(maxHr) : null);
const hrNote = appleBounds
  ? "Zones from Apple Health, as the workout was recorded with them."
  : `Zones from a max heart rate of ${maxHr} bpm (${hrRider?.maxHrSet ? "set with the bot's !maxhr" : "the highest in a year of runs, unless set with the bot's !maxhr"}): Z1 under 60%, Z2 60–70%, Z3 70–80%, Z4 80–90%, Z5 90% and up.`;
const hasHr = !noRecorded && runCsv.some(d => d.hr != null);
// The phone's health extras for the run, those it has.
const extras = [
  ["Resting heart rate that day", runMeta.resting_hr, v => fmt.hr(v)],
  ["Heart rate recovery", runMeta.hr_recovery, v => `${Math.round(v)} bpm in 1 min`],
  ["Active energy", runMeta.active_kcal, v => `${Math.round(v)} kcal`],
  ["Water temperature", runMeta.water_temp_c, fmt.temperature],
  ["Effort", runMeta.effort, v => `${Math.round(v)} / 10`],
].filter(([, v]) => v != null && !Number.isNaN(v));
```

```js
// The zones card on the left, two columns wide, with the heart rate and
// health cards beside it; the zones chart full width below.
const hrCards = [
  ...extras.map(([label, v, f]) => [label, f(v)]),
  // Foiling heart rate is a foil downwind's (dwp #118); the rest only
  // when there's heart rate at all.
  ...(show.foilDownwind && (noRecorded || hasHr) ? [
    ["Min Foiling Heart Rate", noRecorded ? "—" : fmt.hr(runMeta.min_foiling_hr || 0)],
    ["Average Foiling Heart Rate", noRecorded ? "—" : fmt.hr(runMeta.avg_foiling_hr || 0)],
  ] : []),
  ...(noRecorded || hasHr ? [
    ["Overall Average Heart Rate", noRecorded ? known(runMeta.avg_foiling_hr, fmt.hr) : fmt.hr(d3.mean(runCsv.map(d => d.hr)))],
    ["Max Heart Rate", noRecorded ? known(runMeta.max_hr, fmt.hr) : fmt.hr(d3.max(runCsv.map(d => d.hr)))],
  ] : []),
];
const showZones = hasHr && hrBounds;
display(html`<div class="grid grid-cols-4 hr-grid">
  ${showZones ? html`<div class="card hr-zones-card">${zonesCard(runCsv, hrBounds, hrNote)}</div>` : ""}
  ${hrCards.map(([label, v]) => html`<div class="card"><h2>${label}</h2><span class="big">${v}</span></div>`)}
</div>`);
if (showZones) display(html`<div class="card">${lazyResize(width => zonesChart(runCsv, hrBounds, width))}</div>`);
```

<style>
  .hr-grid { grid-auto-rows: auto; }
  .hr-grid .hr-zones-card { grid-column: span 2; grid-row: span 2; }
  .hr-grid .card { margin: 0; }
</style>

```js
// Compare is for downwinds (dwp #118): the list holds only those.
if (show.downwind) display(html`<h2 id="compare">Compare</h2>
<p>You can compare this run to a similar run by clicking on one of the timestamps below.</p>`);
const compares = show.downwind ? view(Inputs.radio(["All", "Similar"],
                      {label: "Run Selection", value: 'Similar'})) : "Similar";

const compareFuns = {
    All: d => true,
    Similar: d => d.start_beach == runMeta.start_beach || d.end_beach == runMeta.end_beach,
};
```

```js
if (show.downwind) display(html`<div class="card">${lazy(() => responsiveRunsTable(Inputs, htl, beachColor, allRuns.filter(d => d.downwind !== false && d.id != thisId && compareFuns[compares](d)).sort((a, b) => b.ts - a.ts), {
    columns: [
      "date",
      "linkedDate",
      "start_beach",
      "end_beach",
      "distance_km",
      "distance_on_foil",
      "duration_sec",
      "duration_on_foil",
      "max_speed_1k",
      "course_sec",
      "wind_data",
      "paddle_up_count",
      "foil"
    ],
    linkHref: d => `/compare.html?id1=${thisId}&id2=${d.id}`
  }), {height: 500})}</div>`);
```
