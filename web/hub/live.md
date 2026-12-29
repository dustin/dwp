---
title: Live
toc: false
sidebar: false
header: false
footer: false
pager: false
---

<style>
  html, body { overflow: hidden; overscroll-behavior: none; }
  #observablehq-main { margin: 0; padding: 0; min-height: 0; }
  .live-app { position: fixed; inset: 0; background: #111; color: #fff; font: 14px/1.3 var(--sans-serif); }
  .live-map { position: absolute; inset: 0; }
  .live-panel { position: absolute; left: 0; right: 0; bottom: 0; max-height: 45%; overflow-y: auto;
    padding: 8px 10px max(env(safe-area-inset-bottom), 10px);
    background: rgba(17, 17, 17, 0.8); backdrop-filter: blur(6px); -webkit-backdrop-filter: blur(6px); }
  @media (min-width: 720px) {
    /* The attribution goes top left on a phone (the panel has the bottom), bottom left here. */
    .live-app .mapboxgl-ctrl-top-left { top: auto; bottom: 0; }
    .live-panel { left: 12px; right: auto; top: 12px; bottom: auto; width: 340px; max-height: calc(100% - 24px); border-radius: 10px; }
  }
  .live-app .muted { color: #bbb; }
  .live-head { display: flex; align-items: center; gap: 0.6rem; margin-bottom: 6px; }
  .live-head b { font-size: 16px; }
  .live-status { flex: 1; font-size: 12px; }
  .live-me { font: inherit; font-size: 12px; color: #fff; background: #2a2a2a; border: 1px solid #555; border-radius: 6px; padding: 4px 8px; }
  .live-card { border-left: 4px solid var(--c); padding: 6px 8px; margin: 6px 0; background: #1c1c1c; border-radius: 4px; cursor: pointer; }
  .live-name { display: flex; gap: 0.4rem; align-items: baseline; }
  .live-sub { flex: 1; min-width: 0; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .live-to { margin-top: 3px; font-size: 13px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .live-card.done { opacity: 0.75; }
  .live-name i { display: none; }
  .live-nums { display: flex; flex-wrap: wrap; gap: 0.2rem 0.9rem; margin-top: 3px; font-variant-numeric: tabular-nums; }
  .live-nums b { font-size: 17px; }
  .live-head-dot { width: 14px; height: 14px; border-radius: 50%; background: var(--c); border: 2px solid #fff; box-shadow: 0 0 0 1px #0006; }
  /* No position here: Mapbox places markers with position: absolute, which also anchors the label. */
  .live-head-dot.quiet { opacity: 0.55; }
  /* A rider's map emoji (or "!" asking for help) inside a bigger dot. */
  .live-head-dot > b { display: none; }
  .live-head-dot.emoji { width: 22px; height: 22px; }
  .live-head-dot.emoji > b { display: flex; width: 100%; height: 100%; align-items: center; justify-content: center;
    font: 900 13px/1 var(--sans-serif); color: #fff; }
  .live-head-dot.emoji span { left: 26px; top: 0; }
  .live-head-dot span { position: absolute; left: 18px; top: -4px; white-space: nowrap; font: 600 12px/1.2 var(--sans-serif);
    color: #fff; text-shadow: 0 0 3px #000, 0 0 3px #000; }
  .live-msg { margin-top: 4px; font-size: 13px; font-weight: 600; display: inline-block; padding: 2px 8px; border-radius: 8px; background: var(--mbg, #636369); color: var(--mink, #fff); }
  .live-card.help .live-name b { color: #ff6b66; }
  .live-card.help { background: #3a1312; border-left-color: #e5322d; }
  .live-off { margin-top: 4px; font-size: 13px; font-weight: 600; color: #ff9f0a; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .live-head-dot.off { box-shadow: 0 0 0 3px #ff9500, 0 0 0 4px #0006; }
  .live-head-dot.help { background: #e5322d; animation: live-help 1.6s ease-out infinite; }
  .live-head-dot.help span { background: #e5322d; color: #fff; padding: 1px 6px; border-radius: 9px; text-shadow: none; }
  @keyframes live-help { from { box-shadow: 0 0 0 0 #e5322dcc; } to { box-shadow: 0 0 0 16px #e5322d00; } }
  @media (prefers-reduced-motion: reduce) { .live-head-dot.help { animation: none; } }
  .live-escort { font-size: 20px; line-height: 1; filter: drop-shadow(0 0 2px #000); }
  .live-escort span { position: absolute; left: 24px; top: 2px; white-space: nowrap; font: 600 12px/1.2 var(--sans-serif);
    color: #e2e8f0; text-shadow: 0 0 3px #000, 0 0 3px #000; }
  .live-pin { font-size: 18px; line-height: 1; cursor: pointer; filter: drop-shadow(0 0 2px #000) drop-shadow(0 0 1px var(--c)); }
  .live-section { margin: 10px 0 2px; font-size: 12px; text-transform: uppercase; letter-spacing: 0.05em; }
  .live-card.escort { cursor: pointer; }
  .live-replay { margin-top: 4px; font-size: 12px; font-weight: 600; color: #fbbf24; }
  .track-info .mapboxgl-popup-content { color: #111; font-size: 13px; line-height: 1.4; padding: 6px 10px; border-radius: 6px; white-space: pre-line; }
  .live-me-dot { width: 12px; height: 12px; border-radius: 50%; background: var(--c); border: 2px solid #fff; box-shadow: 0 0 0 6px color-mix(in srgb, var(--c) 30%, transparent); }
</style>

```js
// Everyone recording with the Downwind Pro watch app, live. ?riders=dustin,walter
// keeps it to a group; a rider in the group who starts later shows up too.
import {fetchRiders} from "./components/data.js";
import {liveMap} from "./components/live-map.js";
const asked = new URLSearchParams(location.search).get("riders");
const only = asked ? asked.split(",").map(s => s.trim().toLowerCase()).filter(s => /^[a-z][a-z0-9-]*$/.test(s)) : null;
const names = new Map((await fetchRiders().catch(() => [])).map(r => [r.rider, r.name]));
const view = liveMap({riders: only, names});
invalidation.then(() => view.stop());
display(view);
```
