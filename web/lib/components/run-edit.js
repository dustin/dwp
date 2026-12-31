// The run page's Edit panels (dwp #112), for the run's rider signed in on
// this browser (sign-in.js): Trim, on a map and a speed strip of the whole
// recording, Top speed, to drop a glitch or put dropped readings back, and
// Split / join, to cut a run in two or put a split run back together (#148).
// Each panel only draws and calls back; run.md sends the change.

import * as d3 from 'npm:d3';
import { html } from 'npm:htl';
import * as fmt from './formatters.js';
import { PIN_ICON, PIN_ICONS, pinIcon } from './pin-icon.js';
import { timeDay } from './hst.js';
import { mapboxgl, mapStyle, setAccessToken, pointBounds, whenStyleReady, START_COLOR, END_COLOR } from './gl-map.js';

const KEPT_COLOR = '#4aa3ff';
const CUT_COLOR = '#aaa';
// The least a trim may leave, as the bot has it (run_edits.app_trim).
const MIN_KEPT_S = 60;

const EARTH_M = 6371008.8;
const metres = (a, b) => d3.geoDistance([a.lon, a.lat], [b.lon, b.lat]) * EARTH_M;

// Every recorded point of the run in time order, the kept ones (data.csv,
// with speeds) and those a trim cut off each end (run.json's trim; no
// speed, so one is worked out from the next point), and where the kept part
// starts and ends in it.
function wholeRecording(recorded, trim) {
  const cut = ps => (ps ?? []).map(([tsi, lat, lon]) => ({ tsi, lat, lon, speed: null }));
  const head = cut(trim?.head?.points);
  const tail = cut(trim?.tail?.points);
  const kept = recorded.filter(d => d.lat != null && d.lon != null && d.tsi != null);
  const all = [...head, ...kept, ...tail];
  all.forEach((d, i) => {
    if (d.speed != null) return;
    const [a, b] = i + 1 < all.length ? [d, all[i + 1]] : [all[i - 1], d];
    const dt = a && b ? b.tsi - a.tsi : 0;
    d.speed = dt > 0 ? Math.min(60, (metres(a, b) / dt) * 3.6) : 0;
  });
  return { all, lo: head.length, hi: head.length + kept.length - 1 };
}

// "14:20:32" (or "14:20") as a time within [t0, t1] (epoch seconds; the
// run's day, Hawaii time, or the next for a run past midnight), or null.
export function parseRunTime(text, t0, t1) {
  const m = /^\s*(\d{1,2}):(\d{2})(?::(\d{2}(?:\.\d*)?))?\s*$/.exec(text ?? '');
  if (!m || +m[1] > 23 || +m[2] > 59 || +(m[3] ?? 0) >= 60) return null;
  const midnight = timeDay(new Date(t0 * 1000)).getTime() / 1000;
  let t = midnight + m[1] * 3600 + m[2] * 60 + +(m[3] ?? 0);
  if (t < t0 - 0.5) t += 86400;
  return t >= t0 - 0.5 && t <= t1 + 0.5 ? t : null;
}

// The point nearest time tsi.
const nearestTime = (all, tsi) => d3.leastIndex(all, d => Math.abs(d.tsi - tsi));

function dot(color) {
  return html`<div style="width: 18px; height: 18px; border-radius: 50%; background: ${color};
    border: 3px solid #fff; box-shadow: 0 1px 4px #0008; cursor: grab"></div>`;
}

// meta: the run's runs.csv row; recorded: its data.csv points without
// synthesized ones; trim: run.json's (null: never trimmed); pending: a
// trim asked for and not yet published ({start, end} or {action}).
// on.save(startTsi, endTsi), on.auto(), on.undo(), on.cancel().
export function trimPanel({ meta, recorded, trim, pending, on }) {
  const { all, lo: lo0, hi: hi0 } = wholeRecording(recorded, trim);
  if (all.length < 2) return html`<p class="muted">This run has no track to trim.</p>`;
  let lo = lo0;
  let hi = hi0;
  if (pending?.start != null) {
    lo = nearestTime(all, pending.start);
    hi = nearestTime(all, pending.end);
  }
  const t0 = all[0].tsi;
  const t1 = all.at(-1).tsi;
  const trimmed = lo0 > 0 || hi0 < all.length - 1;

  const mapEl = html`<div style="height: 340px; border-radius: 6px; overflow: hidden"></div>`;
  const strip = d3.create('svg').attr('height', 90).style('display', 'block').style('width', '100%')
    .style('margin-top', '6px').style('touch-action', 'none');
  const startLabel = html`<span></span>`;
  const endLabel = html`<span></span>`;
  const save = html`<button class="dwp-edit-primary">Save trim</button>`;
  const el = html`<div>
    ${mapEl}${strip.node()}
    <div style="display: flex; justify-content: space-between; gap: 1rem; flex-wrap: wrap; font-size: 0.85rem; margin-top: 4px">
      ${startLabel}${endLabel}
    </div>
    <p class="muted" style="font-size: 0.8rem; margin: 4px 0 0">Drag the green or red point along the track on the map, or the handles under it.
      ${trim?.auto ? 'Now trimmed automatically where it starts or ends on land.' : trimmed ? 'Now trimmed by hand.' : 'Now the whole run counts.'}</p>
    <div class="dwp-edit-buttons">
      ${save}
      <button onclick=${() => on.auto()}>Auto trim</button>
      ${trimmed ? html`<button onclick=${() => on.undo()}>Undo trim</button>` : ''}
      <button class="dwp-edit-quiet" onclick=${() => on.cancel()}>Cancel</button>
    </div>
  </div>`;
  save.onclick = () => on.save(all[lo].tsi, all[hi].tsi);

  // --- The labels ------------------------------------------------------
  const cutText = (from, to) => {
    const s = to.tsi - from.tsi;
    const m = d3.sum(d3.pairs(all.slice(all.indexOf(from), all.indexOf(to) + 1)), ([a, b]) => metres(a, b));
    return s < 1 ? 'cuts nothing' : `cuts ${fmt.seconds(s)}, ${fmt.distanceKm(m / 1000, 2)}`;
  };
  const when = d => fmt.time(new Date(d.tsi * 1000));
  function labels() {
    startLabel.innerHTML = '';
    endLabel.innerHTML = '';
    startLabel.append(html`<span style="color: ${START_COLOR}">●</span> Start <b>${when(all[lo])}</b> <span class="muted">(${cutText(all[0], all[lo])})</span>`);
    endLabel.append(html`<span style="color: ${END_COLOR}">●</span> End <b>${when(all[hi])}</b> <span class="muted">(${cutText(all[hi], all.at(-1))})</span>`);
    save.disabled = all[hi].tsi - all[lo].tsi < MIN_KEPT_S || (lo === lo0 && hi === hi0 && pending?.start == null);
  }

  // --- The speed strip ---------------------------------------------------
  const H = 90;
  let x = d3.scaleLinear().domain([t0, t1]);
  const y = d3.scaleLinear().domain([0, Math.max(10, d3.max(all, d => d.speed) ?? 10)]).range([H - 16, 4]).nice();
  const line = d3.line().x(d => x(d.tsi)).y(d => y(d.speed ?? 0));
  const shades = strip.append('g');
  const paths = strip.append('g').attr('fill', 'none');
  const axis = strip.append('g').attr('transform', `translate(0,${H - 14})`);
  const handles = strip.append('g');
  const handle = (color, which) => {
    const g = handles.append('g').style('cursor', 'ew-resize');
    g.append('line').attr('y1', 2).attr('y2', H - 16).attr('stroke', color).attr('stroke-width', 2);
    g.append('rect').attr('x', -6).attr('y', (H - 16) / 2 - 12).attr('width', 12).attr('height', 24)
      .attr('rx', 3).attr('fill', color).attr('stroke', '#fff');
    // a wider, invisible grip
    g.append('rect').attr('x', -12).attr('y', 0).attr('width', 24).attr('height', H - 14).attr('fill', 'transparent');
    g.call(d3.drag().on('drag', event => move(which, nearestTime(all, x.invert(event.x)))));
    return g;
  };
  const startHandle = handle(START_COLOR, 'start');
  const endHandle = handle(END_COLOR, 'end');
  function drawStrip() {
    const w = strip.node().getBoundingClientRect().width || 600;
    x = x.range([6, w - 6]);
    strip.attr('viewBox', `0 0 ${w} ${H}`);
    shades.selectAll('rect').data([[t0, all[lo].tsi], [all[hi].tsi, t1]]).join('rect')
      .attr('x', d => x(d[0])).attr('width', d => Math.max(0, x(d[1]) - x(d[0])))
      .attr('y', 2).attr('height', H - 18).attr('fill', '#000').attr('opacity', 0.15);
    paths.selectAll('path').data([
      [all.slice(0, lo + 1), CUT_COLOR, '3 2'],
      [all.slice(lo, hi + 1), KEPT_COLOR, null],
      [all.slice(hi), CUT_COLOR, '3 2'],
    ]).join('path').attr('d', d => line(d[0])).attr('stroke', d => d[1]).attr('stroke-dasharray', d => d[2])
      .attr('stroke-width', 1.5);
    axis.call(d3.axisBottom(x).ticks(Math.max(2, Math.floor(w / 110)))
      .tickFormat(t => fmt.clock(new Date(t * 1000))).tickSizeOuter(0))
      .call(g => g.select('.domain').remove());
    startHandle.attr('transform', `translate(${x(all[lo].tsi)},0)`);
    endHandle.attr('transform', `translate(${x(all[hi].tsi)},0)`);
  }

  // --- The map -----------------------------------------------------------
  let map = null;
  let markers = null;
  const lineFeature = (points, color, dashed) => ({
    type: 'Feature',
    properties: { color, dashed },
    geometry: { type: 'LineString', coordinates: points.map(d => [d.lon, d.lat]) },
  });
  const features = () => ({
    type: 'FeatureCollection',
    features: [
      lineFeature(all.slice(0, lo + 1), CUT_COLOR, true),
      lineFeature(all.slice(hi), CUT_COLOR, true),
      lineFeature(all.slice(lo, hi + 1), KEPT_COLOR, false),
    ].filter(f => f.geometry.coordinates.length > 1),
  });
  function drawMap() {
    map?.getSource('trim')?.setData(features());
    markers?.start.setLngLat([all[lo].lon, all[lo].lat]);
    markers?.end.setLngLat([all[hi].lon, all[hi].lat]);
  }
  // The point nearest the marker, on its own side of the other end.
  function snap(which, { lng, lat }) {
    const k = Math.cos((lat * Math.PI) / 180);
    const [from, to] = which === 'start' ? [0, hi] : [lo, all.length - 1];
    let best = which === 'start' ? lo : hi;
    let bestD = Infinity;
    for (let i = from; i <= to; i++) {
      const dd = ((all[i].lon - lng) * k) ** 2 + (all[i].lat - lat) ** 2;
      if (dd < bestD) {
        bestD = dd;
        best = i;
      }
    }
    return best;
  }
  function startMap() {
    setAccessToken();
    map = new mapboxgl.Map({
      container: mapEl,
      style: mapStyle(),
      bounds: pointBounds(all),
      fitBoundsOptions: { padding: 30 },
      attributionControl: false,
      pitchWithRotate: false,
      dragRotate: false,
    });
    map.addControl(new mapboxgl.AttributionControl({ compact: true }), 'bottom-left');
    map.addControl(new mapboxgl.NavigationControl({ showCompass: false }), 'top-right');
    whenStyleReady(map, () => {
      map.addSource('trim', { type: 'geojson', data: features(), tolerance: 0.2 });
      const layout = { 'line-cap': 'round', 'line-join': 'round' };
      map.addLayer({ id: 'trim-casing', type: 'line', source: 'trim', layout,
        filter: ['!', ['get', 'dashed']], paint: { 'line-color': '#000', 'line-opacity': 0.35, 'line-width': 7 } });
      map.addLayer({ id: 'trim-kept', type: 'line', source: 'trim', layout,
        filter: ['!', ['get', 'dashed']], paint: { 'line-color': ['get', 'color'], 'line-width': 4 } });
      map.addLayer({ id: 'trim-cut', type: 'line', source: 'trim', layout: { 'line-join': 'round' },
        filter: ['get', 'dashed'], paint: { 'line-color': ['get', 'color'], 'line-width': 3, 'line-dasharray': [1, 1.5] } });
    });
    const marker = (color, which) => {
      const m = new mapboxgl.Marker({ element: dot(color), draggable: true });
      m.on('drag', () => move(which, snap(which, m.getLngLat()), { keepMarker: true }));
      m.on('dragend', () => drawMap());
      return m;
    };
    markers = { start: marker(START_COLOR, 'start'), end: marker(END_COLOR, 'end') };
    markers.start.setLngLat([all[lo].lon, all[lo].lat]).addTo(map);
    markers.end.setLngLat([all[hi].lon, all[hi].lat]).addTo(map);
  }

  // Move one end to point i, keeping the other end after (or before) it.
  function move(which, i, { keepMarker = false } = {}) {
    if (which === 'start') lo = Math.max(0, Math.min(i, hi - 1));
    else hi = Math.min(all.length - 1, Math.max(i, lo + 1));
    labels();
    drawStrip();
    if (keepMarker) map?.getSource('trim')?.setData(features());
    else drawMap();
  }

  labels();
  // Drawn once the panel is on the page (the map and strip need its size).
  requestAnimationFrame(() => {
    drawStrip();
    startMap();
  });
  const resize = new ResizeObserver(() => drawStrip());
  resize.observe(strip.node());
  el.dispose = () => {
    resize.disconnect();
    map?.remove();
  };
  return el;
}

// meta: the run's runs.csv row; recorded: its data.csv points without
// synthesized ones; dropped: run.json's [[tsi, speed]] left out of the top
// speed; pending: a change asked for and not yet published ({action, at?}).
// on.drop(tsi), on.restore(), on.cancel().
export function topSpeedPanel({ meta, recorded, dropped, pending, on }) {
  const top = meta.max_speed_kmh;
  const pts = recorded.filter(d => d.speed != null && d.tsi != null);
  // The reading the top speed is, as the callouts find it (callouts.js).
  const reading = top == null ? null : d3.greatest(pts.filter(d => d.speed <= top + 1e-6), d => d.speed);
  if (!reading) return html`<p class="muted">This run has no speeds to fix.</p>`;
  const was = new Set((dropped ?? []).map(([t]) => Math.round(t)));
  const when = t => fmt.time(new Date(t * 1000));

  const H = 110;
  const strip = d3.create('svg').attr('height', H).style('display', 'block').style('width', '100%');
  const el = html`<div>
    ${strip.node()}
    <div style="font-size: 0.9rem; margin-top: 4px">Top speed <b>${fmt.speed(reading.speed)}</b> at ${when(reading.tsi)}.
      <span class="muted">If that's a GPS glitch, drop it and the next fastest reading counts.</span></div>
    <div class="dwp-edit-buttons">
      <button class="dwp-edit-primary" disabled=${pending?.action === 'drop' && Math.round(pending.at) === Math.round(reading.tsi)}
        onclick=${() => on.drop(reading.tsi)}>Drop the ${fmt.speed(reading.speed)} reading</button>
      <button class="dwp-edit-quiet" onclick=${() => on.cancel()}>Cancel</button>
    </div>
    ${dropped?.length ? html`<p class="muted" style="font-size: 0.85rem; margin: 8px 0 0">Already dropped:
      ${dropped.map(([t, v]) => `${fmt.speed(v)} at ${when(t)}`).join(', ')} ·
      <a href="#" onclick=${e => { e.preventDefault(); on.restore(); }}>Put ${dropped.length === 1 ? 'it' : 'them'} back</a></p>` : ''}
  </div>`;

  function draw() {
    const w = strip.node().getBoundingClientRect().width || 600;
    strip.attr('viewBox', `0 0 ${w} ${H}`).selectAll('*').remove();
    const x = d3.scaleLinear().domain(d3.extent(pts, d => d.tsi)).range([6, w - 6]);
    const hi = Math.max(reading.speed, d3.max(dropped ?? [], d => d[1]) ?? 0);
    const y = d3.scaleLinear().domain([0, hi * 1.1]).range([H - 16, 6]);
    strip.append('path').attr('fill', 'none').attr('stroke', KEPT_COLOR).attr('stroke-width', 1.5)
      .attr('d', d3.line().x(d => x(d.tsi)).y(d => y(was.has(Math.round(d.tsi)) ? NaN : d.speed)).defined(d => !was.has(Math.round(d.tsi)))(pts));
    strip.append('g').attr('transform', `translate(0,${H - 14})`)
      .call(d3.axisBottom(x).ticks(Math.max(2, Math.floor(w / 110))).tickFormat(t => fmt.clock(new Date(t * 1000))).tickSizeOuter(0))
      .call(g => g.select('.domain').remove());
    for (const [t, v] of dropped ?? []) {
      strip.append('circle').attr('cx', x(t)).attr('cy', y(v)).attr('r', 3.5).attr('fill', 'none')
        .attr('stroke', '#888').attr('stroke-dasharray', '2 2');
    }
    strip.append('circle').attr('cx', x(reading.tsi)).attr('cy', y(reading.speed)).attr('r', 5)
      .attr('fill', 'none').attr('stroke', '#ff5c5c').attr('stroke-width', 2);
    strip.append('text').attr('x', x(reading.tsi) + (x(reading.tsi) > w - 60 ? -9 : 9)).attr('y', y(reading.speed) + 4)
      .attr('text-anchor', x(reading.tsi) > w - 60 ? 'end' : 'start')
      .attr('fill', '#ff8080').attr('font-size', 11).text(fmt.speedNoUnit(reading.speed));
  }
  requestAnimationFrame(draw);
  const resize = new ResizeObserver(draw);
  resize.observe(strip.node());
  el.dispose = () => resize.disconnect();
  return el;
}

// --- Split / join (dwp #148) ---------------------------------------------

const SECOND_COLOR = '#e8743b';
// How far inside the kept part a split must be, as the bot has it
// (run_edits.app_split).
const SPLIT_MARGIN_S = 60;
// Below this a rider is stopped (changing gear, say): the default split is
// in the middle of the longest such stretch.
const STOPPED_KPH = 4;

function scissors() {
  return html`<div style="width: 26px; height: 26px; border-radius: 50%; background: #fff; color: #222;
    display: flex; align-items: center; justify-content: center; font-size: 15px; line-height: 1;
    box-shadow: 0 1px 4px #0008; cursor: grab">✂</div>`;
}

// Where to split by default: the middle of the longest stop within [a, b]
// (indexes into pts), else the middle of the run.
function likelySplit(pts, a, b) {
  let best = null;
  let from = null;
  for (let i = a; i <= b + 1; i++) {
    const slow = i <= b && pts[i].speed != null && pts[i].speed < STOPPED_KPH;
    if (slow && from == null) from = i;
    if (!slow && from != null) {
      const len = pts[i - 1].tsi - pts[from].tsi;
      if (!best || len > best.len) best = { len, at: Math.round((from + i - 1) / 2) };
      from = null;
    }
  }
  return best && best.len >= 10 ? best.at : Math.round((a + b) / 2);
}

// meta: the run's runs.csv row; recorded: its data.csv points without
// synthesized ones (the part its trim keeps); prev, next: the rider's run
// that ends right where this one starts, and the one that starts right
// where it ends (runs.csv rows, or null), which a join puts back together;
// pending: a split or join asked for and not yet published ({action, at?}).
// on.split(tsi), on.join(firstId), on.cancel().
export function splitPanel({ meta, recorded, prev, next, pending, on }) {
  const pts = recorded.filter(d => d.lat != null && d.lon != null && d.tsi != null);
  const when = t => fmt.time(new Date(t * 1000));
  const joinText = r => `${fmt.time(r.ts)} from ${r.start_beach} to ${r.end_beach}`;
  const joins = html`<div>
    ${prev ? html`<p style="font-size: 0.9rem; margin: 10px 0 0">This run starts right where your run at ${joinText(prev)} ends.
      <button class="dwp-edit-inline" disabled=${pending?.action === 'join'} onclick=${() => on.join(prev.id)}>Join it to that one</button></p>` : ''}
    ${next ? html`<p style="font-size: 0.9rem; margin: 10px 0 0">Your run at ${joinText(next)} starts right where this one ends.
      <button class="dwp-edit-inline" disabled=${pending?.action === 'join'} onclick=${() => on.join(meta.id)}>Join that one on</button></p>` : ''}
    ${pending?.action === 'join' ? html`<p class="muted" style="font-size: 0.85rem; margin: 6px 0 0">Joining; the runs show it once published.</p>` : ''}
  </div>`;

  const first = pts.findIndex(d => d.tsi >= pts[0].tsi + SPLIT_MARGIN_S);
  const last = pts.findLastIndex(d => d.tsi <= pts.at(-1).tsi - SPLIT_MARGIN_S);
  if (pts.length < 2 || first < 0 || last < first) {
    return html`<div><p class="muted">This run is too short to split.</p>${joins}
      <div class="dwp-edit-buttons"><button class="dwp-edit-quiet" onclick=${() => on.cancel()}>Cancel</button></div></div>`;
  }
  let at = pending?.action === 'split' ? nearestTime(pts, pending.at) : likelySplit(pts, first, last);
  at = Math.max(first, Math.min(last, at));
  const t0 = pts[0].tsi;
  const t1 = pts.at(-1).tsi;

  const mapEl = html`<div style="height: 340px; border-radius: 6px; overflow: hidden"></div>`;
  const strip = d3.create('svg').attr('height', 90).style('display', 'block').style('width', '100%')
    .style('margin-top', '6px').style('touch-action', 'none');
  const firstLabel = html`<span></span>`;
  const secondLabel = html`<span></span>`;
  const save = html`<button class="dwp-edit-primary">Split here</button>`;
  const el = html`<div>
    ${mapEl}${strip.node()}
    <div style="display: flex; justify-content: space-between; gap: 1rem; flex-wrap: wrap; font-size: 0.85rem; margin-top: 4px">
      ${firstLabel}${secondLabel}
    </div>
    <p class="muted" style="font-size: 0.8rem; margin: 4px 0 0">Drag the ✂ along the track on the map, or the handle under it.
      Each part becomes a run of its own, with this run's equipment; set either one's afterwards.</p>
    <div class="dwp-edit-buttons">
      ${save}
      <button class="dwp-edit-quiet" onclick=${() => on.cancel()}>Cancel</button>
    </div>
    ${joins}
  </div>`;
  save.onclick = () => on.split(pts[at].tsi);

  const part = (a, b) => {
    const m = d3.sum(d3.pairs(pts.slice(a, b + 1)), ([p, q]) => metres(p, q));
    return html`<b>${fmt.clock(new Date(pts[a].tsi * 1000))}–${fmt.clock(new Date(pts[b].tsi * 1000))}</b>
      <span class="muted">(${fmt.seconds(pts[b].tsi - pts[a].tsi)}, ${fmt.distanceKm(m / 1000, 2)})</span>`;
  };
  function labels() {
    firstLabel.replaceChildren(html`<span style="color: ${KEPT_COLOR}">●</span> First part ${part(0, at - 1)}`);
    secondLabel.replaceChildren(html`<span style="color: ${SECOND_COLOR}">●</span> Second part ${part(at, pts.length - 1)}`);
    save.disabled = pending?.action === 'split' && Math.round(pending.at) === Math.round(pts[at].tsi);
    save.textContent = `Split at ${when(pts[at].tsi)}`;
  }

  // --- The speed strip ---------------------------------------------------
  const H = 90;
  const x = d3.scaleLinear().domain([t0, t1]);
  const y = d3.scaleLinear().domain([0, Math.max(10, d3.max(pts, d => d.speed) ?? 10)]).range([H - 16, 4]).nice();
  const line = d3.line().x(d => x(d.tsi)).y(d => y(d.speed ?? 0));
  const paths = strip.append('g').attr('fill', 'none');
  const axis = strip.append('g').attr('transform', `translate(0,${H - 14})`);
  const handle = strip.append('g').style('cursor', 'ew-resize');
  handle.append('line').attr('y1', 2).attr('y2', H - 16).attr('stroke', '#888').attr('stroke-width', 2);
  handle.append('rect').attr('x', -6).attr('y', (H - 16) / 2 - 12).attr('width', 12).attr('height', 24)
    .attr('rx', 3).attr('fill', '#fff').attr('stroke', '#222');
  handle.append('rect').attr('x', -12).attr('y', 0).attr('width', 24).attr('height', H - 14).attr('fill', 'transparent');
  handle.call(d3.drag().on('drag', event => move(nearestTime(pts, x.invert(event.x)))));
  function drawStrip() {
    const w = strip.node().getBoundingClientRect().width || 600;
    x.range([6, w - 6]);
    strip.attr('viewBox', `0 0 ${w} ${H}`);
    paths.selectAll('path').data([[pts.slice(0, at + 1), KEPT_COLOR], [pts.slice(at), SECOND_COLOR]])
      .join('path').attr('d', d => line(d[0])).attr('stroke', d => d[1]).attr('stroke-width', 1.5);
    axis.call(d3.axisBottom(x).ticks(Math.max(2, Math.floor(w / 110)))
      .tickFormat(t => fmt.clock(new Date(t * 1000))).tickSizeOuter(0))
      .call(g => g.select('.domain').remove());
    handle.attr('transform', `translate(${x(pts[at].tsi)},0)`);
  }

  // --- The map -----------------------------------------------------------
  let map = null;
  let marker = null;
  const features = () => ({
    type: 'FeatureCollection',
    features: [[pts.slice(0, at + 1), KEPT_COLOR], [pts.slice(at), SECOND_COLOR]]
      .filter(([p]) => p.length > 1)
      .map(([p, color]) => ({ type: 'Feature', properties: { color },
        geometry: { type: 'LineString', coordinates: p.map(d => [d.lon, d.lat]) } })),
  });
  // The point nearest the marker where a split may go.
  function snap({ lng, lat }) {
    const k = Math.cos((lat * Math.PI) / 180);
    let best = at;
    let bestD = Infinity;
    for (let i = first; i <= last; i++) {
      const dd = ((pts[i].lon - lng) * k) ** 2 + (pts[i].lat - lat) ** 2;
      if (dd < bestD) {
        bestD = dd;
        best = i;
      }
    }
    return best;
  }
  function startMap() {
    setAccessToken();
    map = new mapboxgl.Map({
      container: mapEl,
      style: mapStyle(),
      bounds: pointBounds(pts),
      fitBoundsOptions: { padding: 30 },
      attributionControl: false,
      pitchWithRotate: false,
      dragRotate: false,
    });
    map.addControl(new mapboxgl.AttributionControl({ compact: true }), 'bottom-left');
    map.addControl(new mapboxgl.NavigationControl({ showCompass: false }), 'top-right');
    whenStyleReady(map, () => {
      map.addSource('split', { type: 'geojson', data: features(), tolerance: 0.2 });
      const layout = { 'line-cap': 'round', 'line-join': 'round' };
      map.addLayer({ id: 'split-casing', type: 'line', source: 'split', layout,
        paint: { 'line-color': '#000', 'line-opacity': 0.35, 'line-width': 7 } });
      map.addLayer({ id: 'split-parts', type: 'line', source: 'split', layout,
        paint: { 'line-color': ['get', 'color'], 'line-width': 4 } });
    });
    marker = new mapboxgl.Marker({ element: scissors(), draggable: true });
    marker.on('drag', () => move(snap(marker.getLngLat()), { keepMarker: true }));
    marker.on('dragend', () => drawMap());
    marker.setLngLat([pts[at].lon, pts[at].lat]).addTo(map);
  }
  function drawMap() {
    map?.getSource('split')?.setData(features());
    marker?.setLngLat([pts[at].lon, pts[at].lat]);
  }

  function move(i, { keepMarker = false } = {}) {
    at = Math.max(first, Math.min(last, i));
    labels();
    drawStrip();
    if (keepMarker) map?.getSource('split')?.setData(features());
    else drawMap();
  }

  labels();
  requestAnimationFrame(() => {
    drawStrip();
    startMap();
  });
  const resize = new ResizeObserver(() => drawStrip());
  resize.observe(strip.node());
  el.dispose = () => {
    resize.disconnect();
    map?.remove();
  };
  return el;
}

// --- Pins (dwp #192) -------------------------------------------------------

const PIN_COLOR = '#e5484d';
const PIN_NOTE_MAX = 200; // as the bot has it (edits.PIN_NOTE_MAX): the title
const PIN_DESCRIPTION_MAX = 1000; // edits.PIN_DESCRIPTION_MAX
const PIN_ID = /^(\d{1,16}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i; // edits.PIN_ID

function pinMarker(selected, icon) {
  return html`<div style="font-size: 26px; line-height: 1; cursor: grab; transform: translateY(-40%);
    filter: ${selected ? 'drop-shadow(0 0 4px #ff0) drop-shadow(0 0 2px #ff0)' : 'drop-shadow(0 1px 2px #0008)'}">${icon || PIN_ICON}</div>`;
}

// meta: the run's runs.csv row (pins: JSON [{id, t, lat, lon, name, note,
// moved, added, icon, description, on_track}]); recorded: its data.csv points
// without synthesized ones; trim: run.json's, so a pin can go in a trimmed-off
// part too; pending: the pins as last saved and not yet published ([{id, t,
// lat, lon, note, icon, added, deleted, on_track}]). A recorded pin, and an
// added one on the track, move along the track; an added one off it goes
// anywhere, its time set apart.
// on.save(edits, pins): [{field, from, to}] for the pins changed, and every
// pin as the panel has it now; on.cancel().
// host: the run page's own map (map.js renderRun's, with the track on it),
// to put the pins on instead of a map of the panel's own; its other
// annotations are hidden while the panel is open.
export function pinsPanel({ meta, recorded, trim, pending, host, on }) {
  const { all } = wholeRecording(recorded, trim);
  if (all.length < 2) return html`<p class="muted">This run has no track for pins.</p>`;
  let published = [];
  try { published = meta?.pins ? JSON.parse(meta.pins) : []; } catch { published = []; }
  // A runs.csv published before pins had ids (dwp #192) gives none: a
  // recorded pin's id is its time in epoch milliseconds.
  const idOf = p => (p.id != null ? String(p.id) : String(Math.round(p.t * 1000)));
  const was = new Map(published.map(p => [idOf(p), { ...p, id: idOf(p), deleted: false }]));
  const saved = (pending ?? []).filter(p => PIN_ID.test(p.id ?? ''));
  for (const p of saved) if (!was.has(p.id)) was.set(p.id, null); // added, not published yet
  // The pins as this panel has them: published, then what was saved since.
  const pins = new Map([...was].filter(([, p]) => p).map(([id, p]) => [id, { ...p }]));
  for (const p of saved) pins.set(p.id, { ...pins.get(p.id), ...p });
  let selected = null;
  let adding = false;

  // How far into the recording each point is, for the km column.
  const km = [0];
  for (let i = 1; i < all.length; i++) km.push(km[i - 1] + metres(all[i - 1], all[i]) / 1000);
  const at = t => nearestTime(all, t);
  const sorted = () => [...pins.values()].sort((a, b) => a.t - b.t);
  // An added pin on the track (on_track, as published or saved) stays on
  // it, moving along it as a recorded pin does; one off it goes anywhere.
  for (const p of [...pins.values(), ...[...was.values()].filter(Boolean)]) p.onTrack = !p.added || !!(p.on_track ?? p.onTrack);
  const along = p => !p.added || p.onTrack;

  const mapEl = host ? html`<span></span>` : html`<div style="height: 340px; border-radius: 6px; overflow: hidden"></div>`;
  const H = 70;
  const strip = d3.create('svg').attr('height', H).style('display', 'block').style('width', '100%')
    .style('margin-top', '6px').style('touch-action', 'none');
  const addButton = html`<button>Add pin</button>`;
  const save = html`<button class="dwp-edit-primary">Save pins</button>`;
  const hint = html`<p class="muted" style="font-size: 0.8rem; margin: 4px 0 0"></p>`;
  const table = html`<table class="dwp-pins" style="width: 100%; font-size: 0.9rem; margin-top: 6px"></table>`;
  const el = html`<div>
    ${mapEl}${strip.node()}${hint}${table}
    <div class="dwp-edit-buttons">${save}${addButton}
      <button class="dwp-edit-quiet" onclick=${() => on.cancel()}>Cancel</button></div>
  </div>`;

  // --- What changed, as edits -------------------------------------------
  const sameNote = (a, b) => (a || null) === (b || null);
  function edits() {
    const out = [];
    for (const [id, p] of pins) {
      const w = was.get(id);
      if (!w) {
        // On the track: its time (the server finds the place); off it: all three.
        if (!p.deleted) out.push({ field: `pin:${id}`, from: null,
          to: { t: p.t, ...(p.onTrack ? { on_track: true } : { lat: p.lat, lon: p.lon }), note: p.note || null, ...(p.icon ? { icon: p.icon } : {}),
            ...(p.description?.trim() ? { description: p.description.trim() } : {}) } });
        continue;
      }
      const to = {};
      const from = {};
      if (!sameNote(p.note, w.note)) [to.note, from.note] = [p.note || null, w.note || null];
      if (!sameNote(p.icon, w.icon)) [to.icon, from.icon] = [p.icon || null, w.icon || null];
      if (!sameNote(p.description?.trim(), w.description)) [to.description, from.description] = [p.description?.trim() || null, w.description || null];
      if (Math.abs(p.t - w.t) >= 0.5) [to.t, from.t] = [p.t, w.t];
      if (p.added && p.onTrack !== w.onTrack) [to.on_track, from.on_track] = [p.onTrack, w.onTrack];
      if (p.added && !p.onTrack && (p.lat !== w.lat || p.lon !== w.lon)) {
        Object.assign(to, { t: p.t, lat: p.lat, lon: p.lon });
        Object.assign(from, { t: w.t, lat: w.lat, lon: w.lon });
      }
      if (p.deleted !== w.deleted) [to.deleted, from.deleted] = [p.deleted, w.deleted];
      if (Object.keys(to).length) out.push({ field: `pin:${id}`, from, to });
    }
    return out;
  }
  save.onclick = () => on.save(edits(), sorted().map(({ id, t, lat, lon, note, description, icon, added, deleted, onTrack }) =>
    ({ id, t, lat, lon, note: note || null, description: description?.trim() || null, icon: icon || null, added: !!added, deleted: !!deleted,
      on_track: !added || !!onTrack })));

  // The icon button and its picker: the quick picks, or any emoji typed.
  function iconButton(p) {
    const b = html`<button class="dwp-edit-inline" title="Icon" style="font-size: 1.2em; padding: 0 4px"
      disabled=${p.deleted}>${p.icon || PIN_ICON}</button>`;
    b.onclick = e => {
      e.stopPropagation();
      select(p.id);
      const any = html`<input type="text" placeholder="Any emoji" style="width: 6em" maxlength="16">`;
      const pick = v => { const i = pinIcon(v); if (i === undefined) { any.style.outline = '2px solid #c33'; return; }
        p.icon = i; menu.remove(); redraw(); };
      any.onkeydown = ev => { if (ev.key === 'Enter') pick(any.value); };
      const menu = html`<div class="dwp-pin-icons" style="position: absolute; z-index: 5; background: var(--theme-background, #fff);
        border: 1px solid #8886; border-radius: 6px; padding: 4px; box-shadow: 0 2px 8px #0004; display: flex; flex-wrap: wrap; gap: 2px; max-width: 15em">
        ${PIN_ICONS.map(i => html`<button class="dwp-edit-inline" style="font-size: 1.3em; padding: 0 3px"
          onclick=${ev => { ev.stopPropagation(); pick(i); }}>${i}</button>`)}
        ${any}<button class="dwp-edit-inline" onclick=${ev => { ev.stopPropagation(); pick(any.value); }}>OK</button></div>`;
      menu.onclick = ev => ev.stopPropagation();
      document.querySelectorAll('.dwp-pin-icons').forEach(m => m.remove());
      b.parentElement.style.position = 'relative';
      b.after(menu);
      const away = ev => { if (!menu.contains(ev.target)) { menu.remove(); document.removeEventListener('click', away); } };
      setTimeout(() => document.addEventListener('click', away));
    };
    return b;
  }

  // An added pin's time, typed: it starts at the point nearest where it was
  // put, which may not be when it happened.
  function timeInput(p) {
    const t0 = all[0].tsi;
    const t1 = all.at(-1).tsi;
    const box = html`<input type="text" inputmode="numeric" size="8" title="When it happened (HH:MM:SS), within the run"
      style="width: 6.5em; font: inherit" disabled=${p.deleted}>`;
    box.value = fmt.time(new Date(p.t * 1000));
    box.onfocus = () => select(p.id);
    box.oninput = () => { box.style.outline = parseRunTime(box.value, t0, t1) == null ? '2px solid #e33' : ''; };
    box.onchange = () => {
      const t = parseRunTime(box.value, t0, t1);
      if (t == null) { box.value = fmt.time(new Date(p.t * 1000)); box.style.outline = ''; return; }
      if (along(p)) moveAlong(p, all[at(t)]);
      else Object.assign(p, { t, timed: true });
      redraw();
    };
    box.onclick = e => e.stopPropagation();
    return box;
  }

  // A pin on the track, n points along it (shift: ten); and an off-track
  // added pin put onto the track's point at its time.
  function step(p, n) {
    const i = Math.max(0, Math.min(all.length - 1, at(p.t) + n));
    moveAlong(p, all[i]);
    redraw();
  }
  function nudge(p, n) {
    return html`<button class="dwp-edit-inline" style="padding: 0 4px" title=${`${n < 0 ? 'Back' : 'Forward'} a point (shift: ten; or ${n < 0 ? '←' : '→'} with the pin picked)`}
      onclick=${e => { e.stopPropagation(); select(p.id, { map: false }); step(p, n * (e.shiftKey ? 10 : 1)); }}>${n < 0 ? '‹' : '›'}</button>`;
  }
  function onTrackAt(p) {
    p.onTrack = true;
    moveAlong(p, all[at(p.t)]);
    select(p.id);
    redraw();
  }
  // ← and → nudge the picked pin when it's on the track and no box has focus.
  const onKey = e => {
    if (!el.isConnected) { document.removeEventListener('keydown', onKey); return; }
    if ((e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') || /^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement?.tagName)) return;
    const p = pins.get(selected);
    if (!p || p.deleted || !along(p)) return;
    e.preventDefault();
    step(p, (e.key === 'ArrowLeft' ? -1 : 1) * (e.shiftKey ? 10 : 1));
  };
  setTimeout(() => document.addEventListener('keydown', onKey));

  // --- The table ----------------------------------------------------------
  function drawTable() {
    const rows = sorted();
    table.replaceChildren(html`<tr class="muted" style="text-align: left">
      <th>Pin</th><th></th><th>Time</th><th>${fmt.distanceLabel}</th><th>Speed</th><th style="width: 45%">Title and description</th><th></th></tr>`,
    ...rows.map((p, n) => {
      const i = at(p.t);
      const note = html`<input type="text" maxlength=${PIN_NOTE_MAX} placeholder="Title (Whale)"
        style="width: 100%; box-sizing: border-box" disabled=${p.deleted}>`;
      note.value = p.note ?? '';
      note.oninput = () => { p.note = note.value; buttons(); };
      note.onfocus = () => select(p.id);
      const desc = html`<textarea rows="1" maxlength=${PIN_DESCRIPTION_MAX} placeholder="Description (what happened)"
        style="width: 100%; box-sizing: border-box; margin-top: 2px; resize: vertical; font: inherit" disabled=${p.deleted}></textarea>`;
      desc.value = p.description ?? '';
      desc.oninput = () => { p.description = desc.value; buttons(); };
      desc.onfocus = () => select(p.id);
      const moved = p.added ? 'added' : Math.abs(p.t - (was.get(p.id)?.t ?? p.t)) >= 0.5 || p.moved ? 'moved' : '';
      const gone = p.deleted ? 'text-decoration: line-through; opacity: 0.5' : '';
      return html`<tr style=${`cursor: pointer; ${p.id === selected ? 'background: #8882' : ''}`} onclick=${() => select(p.id)}>
        <td style=${gone}>${n + 1}</td>
        <td>${iconButton(p)}</td>
        <td style=${`white-space: nowrap; ${gone}`}>${along(p) && !p.deleted ? nudge(p, -1) : ''}${p.added ? timeInput(p) : fmt.time(new Date(p.t * 1000))}${along(p) && !p.deleted ? nudge(p, 1) : ''}${moved ? html` <span class="muted">${moved}</span>` : ''}</td>
        <td style=${gone}>${fmt.distanceOf(km[i] * 1000).toFixed(1)}</td>
        <td style=${gone}>${all[i].speed != null ? fmt.speed(all[i].speed) : ''}</td>
        <td>${note}${desc}</td>
        <td style="white-space: nowrap">${p.added && !along(p) && !p.deleted ? html`<button class="dwp-edit-inline"
            title="Onto the track's point at its time" onclick=${e => { e.stopPropagation(); onTrackAt(p); }}>On track</button> ` : ''}<button class="dwp-edit-inline" onclick=${e => { e.stopPropagation(); p.deleted = !p.deleted; redraw(); }}>
          ${p.deleted ? 'Undo' : 'Delete'}</button></td></tr>`;
    }));
    if (!rows.length) table.replaceChildren(html`<tr><td class="muted">No pins on this run. Add one with Add pin.</td></tr>`);
  }
  function buttons() {
    save.disabled = !edits().length;
    addButton.textContent = adding ? 'Click the track…' : 'Add pin';
    hint.textContent = adding ? `Click the track (or the speed strip) to put the pin on it, or anywhere else on the map${host ? ' above' : ''} for a pin off it.`
      : `Drag a 📍${host ? ' on the map above' : ''} to move it: a recorded one along the track (or its mark on the speed strip); an added one snaps onto the track near it and comes off when dragged away. ‹ › (or ← →) nudge one on the track a point at a time. An off-track pin's time starts at the nearest point: type it, or drag its dashed mark on the speed strip.`;
  }
  const cursorEl = () => (host ? host.getCanvas() : mapEl);
  addButton.onclick = () => { adding = !adding; cursorEl().style.cursor = adding ? 'crosshair' : ''; buttons(); };

  // --- The speed strip ------------------------------------------------------
  let x = d3.scaleLinear().domain([all[0].tsi, all.at(-1).tsi]);
  const y = d3.scaleLinear().domain([0, Math.max(10, d3.max(all, d => d.speed) ?? 10)]).range([H - 16, 4]).nice();
  const path = strip.append('path').attr('fill', 'none').attr('stroke', KEPT_COLOR).attr('stroke-width', 1.5);
  const axis = strip.append('g').attr('transform', `translate(0,${H - 14})`);
  const marks = strip.append('g');
  // Adding: a click on the strip puts the pin on the track at that time.
  strip.on('click', event => {
    if (!adding) return;
    const d = all[at(x.invert(d3.pointer(event)[0]))];
    addPin({ t: d.tsi, lat: d.lat, lon: d.lon, onTrack: true });
  });
  function drawStrip() {
    const w = strip.node().getBoundingClientRect().width || 600;
    x = x.range([6, w - 6]);
    strip.attr('viewBox', `0 0 ${w} ${H}`);
    path.attr('d', d3.line().x(d => x(d.tsi)).y(d => y(d.speed ?? 0))(all));
    axis.call(d3.axisBottom(x).ticks(Math.max(2, Math.floor(w / 110)))
      .tickFormat(t => fmt.clock(new Date(t * 1000))).tickSizeOuter(0))
      .call(g => g.select('.domain').remove());
    marks.selectAll('g').data(sorted().filter(p => !p.deleted), p => p.id).join(enter => {
      const g = enter.append('g').style('cursor', 'ew-resize');
      g.append('line').attr('y1', 2).attr('y2', H - 16).attr('stroke-width', 2);
      g.append('rect').attr('x', -10).attr('width', 20).attr('height', H - 14).attr('fill', 'transparent');
      g.call(d3.drag().on('drag', (event, p) => {
        // An added pin keeps its place: only its time moves.
        if (along(p)) moveAlong(p, all[at(x.invert(event.x))]);
        else { Object.assign(p, { t: all[at(x.invert(event.x))].tsi, timed: true }); redraw(); }
      }));
      g.on('click', (_, p) => select(p.id));
      return g;
    }).attr('transform', p => `translate(${x(p.t)},0)`)
      .select('line').attr('stroke', p => p.id === selected ? '#fa0' : PIN_COLOR)
      .attr('stroke-dasharray', p => along(p) ? null : '3 2');
  }

  // --- The map ------------------------------------------------------------
  let map = null;
  const markers = new Map();
  const nearestPoint = ({ lng, lat }) => {
    const k = Math.cos((lat * Math.PI) / 180);
    return d3.leastIndex(all, d => ((d.lon - lng) * k) ** 2 + (d.lat - lat) ** 2);
  };
  function drawMarkers() {
    if (!map) return;
    for (const [id, m] of markers) if (!pins.get(id) || pins.get(id).deleted) { m.remove(); markers.delete(id); }
    for (const p of pins.values()) {
      if (p.deleted) continue;
      let m = markers.get(p.id);
      if (!m) {
        m = new mapboxgl.Marker({ element: pinMarker(false, p.icon), draggable: true, anchor: 'bottom' });
        m.on('dragstart', () => select(p.id, { map: false }));
        m.on('drag', () => {
          const ll = m.getLngLat();
          const i = nearestPoint(ll);
          // An added pin snaps onto the track near it and comes off it when
          // dragged away; a recorded pin stays on it.
          if (p.added) p.onTrack = nearTrack(i, map.project(ll));
          // A new added pin's time follows the nearest point until it's set;
          // a saved one's stays (it may have been set).
          if (!along(p)) Object.assign(p, { lat: ll.lat, lon: ll.lng, ...(p.timed || was.get(p.id) ? {} : { t: all[i].tsi }) });
          else Object.assign(p, { t: all[i].tsi, lat: all[i].lat, lon: all[i].lon });
          m.setLngLat([p.lon, p.lat]);
          drawStrip();
          buttons();
        });
        m.on('dragend', () => redraw());
        m.getElement().addEventListener('click', e => { e.stopPropagation(); select(p.id); });
        m.setLngLat([p.lon, p.lat]).addTo(map);
        markers.set(p.id, m);
      }
      m.setLngLat([p.lon, p.lat]);
      m.getElement().replaceChildren(...pinMarker(p.id === selected, p.icon).childNodes);
      m.getElement().style.filter = p.id === selected ? 'drop-shadow(0 0 4px #ff0) drop-shadow(0 0 2px #ff0)' : 'drop-shadow(0 1px 2px #0008)';
    }
  }
  // A click within SNAP_PX of the track puts the pin on it; farther, where clicked.
  const SNAP_PX = 24;
  function nearTrack(i, point) {
    const near = map.project([all[i].lon, all[i].lat]);
    return Math.hypot(near.x - point.x, near.y - point.y) <= SNAP_PX;
  }
  const onMapClick = e => {
    if (!adding) return;
    const i = nearestPoint(e.lngLat);
    const onTrack = nearTrack(i, e.point);
    addPin(onTrack ? { t: all[i].tsi, lat: all[i].lat, lon: all[i].lon, onTrack }
      : { t: all[i].tsi, lat: e.lngLat.lat, lon: e.lngLat.lng });
  };
  function addPin(place) {
    const p = { id: crypto.randomUUID(), ...place, note: '', added: true, deleted: false };
    pins.set(p.id, p);
    adding = false;
    cursorEl().style.cursor = '';
    select(p.id);
    table.querySelector(`tr:nth-child(${sorted().indexOf(p) + 2}) input[maxlength]`)?.focus();
  }
  // On the page's map: its other annotations (the published 📍 among them)
  // hidden while the panel is open, as its 💬 button hides them.
  const hostRoot = host?.dwpRoot;
  const hadHidden = hostRoot?.classList.contains('dwp-hide-annotations');
  function useHost() {
    map = host;
    hostRoot?.classList.add('dwp-hide-annotations');
    map.on('click', onMapClick);
    drawMarkers();
    const shown = sorted().filter(p => !p.deleted);
    if (shown.length) map.fitBounds(pointBounds(shown.length > 1 ? shown : all), { padding: 40, maxZoom: 16 });
  }

  function startMap() {
    if (host) return useHost();
    setAccessToken();
    map = new mapboxgl.Map({
      container: mapEl,
      style: mapStyle(),
      bounds: pointBounds(all),
      fitBoundsOptions: { padding: 30 },
      attributionControl: false,
      pitchWithRotate: false,
      dragRotate: false,
    });
    map.addControl(new mapboxgl.AttributionControl({ compact: true }), 'bottom-left');
    map.addControl(new mapboxgl.NavigationControl({ showCompass: false }), 'top-right');
    whenStyleReady(map, () => {
      map.addSource('pins-track', { type: 'geojson', tolerance: 0.2, data: {
        type: 'Feature', properties: {}, geometry: { type: 'LineString', coordinates: all.map(d => [d.lon, d.lat]) } } });
      const layout = { 'line-cap': 'round', 'line-join': 'round' };
      map.addLayer({ id: 'pins-casing', type: 'line', source: 'pins-track', layout, paint: { 'line-color': '#000', 'line-opacity': 0.35, 'line-width': 7 } });
      map.addLayer({ id: 'pins-line', type: 'line', source: 'pins-track', layout, paint: { 'line-color': KEPT_COLOR, 'line-width': 4 } });
    });
    map.on('click', onMapClick);
    drawMarkers();
  }

  function moveAlong(p, d) {
    Object.assign(p, { t: d.tsi, lat: d.lat, lon: d.lon });
    markers.get(p.id)?.setLngLat([p.lon, p.lat]);
    drawStrip();
    buttons();
  }
  function select(id, { map: pan = true } = {}) {
    if (selected === id) return;
    selected = id;
    const p = pins.get(id);
    if (pan && p && map && !map.getBounds().contains([p.lon, p.lat])) map.panTo([p.lon, p.lat]);
    redraw();
  }
  function redraw() {
    const focused = document.activeElement;
    const keep = table.contains(focused) ? [...table.querySelectorAll('input')].indexOf(focused) : -1;
    drawTable();
    if (keep >= 0) table.querySelectorAll('input')[keep]?.focus();
    drawStrip();
    drawMarkers();
    buttons();
  }

  drawTable();
  buttons();
  requestAnimationFrame(() => {
    drawStrip();
    startMap();
  });
  const resize = new ResizeObserver(() => drawStrip());
  resize.observe(strip.node());
  el.dispose = () => {
    resize.disconnect();
    if (!host) return map?.remove();
    // The page's map stays: take the panel's pins and click off it.
    for (const m of markers.values()) m.remove();
    host.off('click', onMapClick);
    host.getCanvas().style.cursor = '';
    if (!hadHidden) hostRoot?.classList.remove('dwp-hide-annotations');
  };
  return el;
}
