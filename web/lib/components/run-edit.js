// The run page's Edit panels (dwp #112), for the run's rider signed in on
// this browser (sign-in.js): Trim, on a map and a speed strip of the whole
// recording, and Top speed, to drop a glitch or put dropped readings back.
// Each panel only draws and calls back; run.md sends the change.

import * as d3 from 'npm:d3';
import { html } from 'npm:htl';
import * as fmt from './formatters.js';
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
    return s < 1 ? 'cuts nothing' : `cuts ${fmt.seconds(s)}, ${(m / 1000).toFixed(2)} km`;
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
