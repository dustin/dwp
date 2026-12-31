// A phone-first track viewer (track.md): the run fills the screen as a
// Mapbox GL map, with a slim title bar on top and a speed/heart-rate strip
// along the bottom. Dragging along the strip (or tapping the track) moves a
// marker along the run and shows time, speed, HR and distance at that point
// -- the touch replacement for the desktop map's hover tooltips.
//
// Mapbox GL handles pinch zoom, rotation and panning natively, and draws
// the track as one line layer instead of thousands of SVG dots.
//
// The run page's annotations come along as native map pieces, so they
// follow rotation: callouts (top speed, odometer milestones, ...) as
// markers, the fastest km as a dashed line, the buoy's swell arrows as a
// marker, the wind rose as an inset. The layers button turns each on or
// off (dwp #142); a trimmed run also shows what its trim cut, faint and
// dashed past the ends, with a scissors button saying how much. Tapping a
// callout or the buoy says what it is.

import * as d3 from 'npm:d3';
import { html, svg } from 'npm:htl';
import * as fmt from './formatters.js';
import { windSampler } from './wind-at.js';
import { speedColor, APPROXIMATE_COLOR } from './map.js';
import { addWindRose, windRoseScale, WIND_SPEED_COLORS } from './wind-rose.js';
import { FOIL_THRESHOLD_KPH } from './color.js';
import { currentLayers } from './current-map.js';
import {
  mapboxgl,
  mapStyle,
  setAccessToken,
  pointFeature,
  trackFeatures,
  endFeatures,
  addTrackLayers,
  whenStyleReady,
  pointBounds,
  LayersControl,
  TrimControl,
} from './gl-map.js';

// The track colored the way the desktop map colors it (speedColor), so the
// two read the same.
function trackLines(points, approximate) {
  const color = approximate ? () => APPROXIMATE_COLOR : speedColor(points.map(d => d.speed));
  return { type: 'FeatureCollection', features: trackFeatures(points, color, approximate ? { dashed: true } : {}) };
}

// The speed/HR strip: speed as an area (dark green on foil, dark red off),
// heart rate as a red line on its own scale, and a cursor for the selected
// point. Returns the element plus a function to move the cursor.
function strip(points, { onSelect }) {
  const height = 64;
  const el = html`<div class="track-strip"></div>`;
  let cursorAt = 0;
  let draw = () => {};

  const ro = new ResizeObserver(() => draw());
  ro.observe(el);

  draw = () => {
    const width = el.clientWidth;
    if (!width) return;
    const x = d3.scaleTime(d3.extent(points, d => d.ts), [0, width]);
    const ySpeed = d3.scaleLinear([0, d3.max(points, d => d.speed) || 1], [height - 2, 4]);
    const hrs = points.filter(d => d.hr);
    const yHr = d3.scaleLinear(d3.extent(hrs, d => d.hr), [height - 6, 6]);
    const area = (on) =>
      d3
        .area()
        .defined(d => d.speed != null && (d.speed > FOIL_THRESHOLD_KPH) === on)
        .x(d => x(d.ts))
        .y0(height)
        .y1(d => ySpeed(d.speed))(points);
    const hrLine = d3
      .line()
      .defined(d => d.hr)
      .x(d => x(d.ts))
      .y(d => yHr(d.hr))(points);
    const p = points[cursorAt];
    el.replaceChildren(html`<svg width=${width} height=${height}>
      <path d=${area(true)} fill="#2e7d32" fill-opacity="0.8"></path>
      <path d=${area(false)} fill="#a33" fill-opacity="0.7"></path>
      ${hrs.length ? svg`<path d=${hrLine} fill="none" stroke="#ff6b6b" stroke-width="1.5"></path>` : ''}
      <line x1=${x(p.ts)} x2=${x(p.ts)} y1="0" y2=${height} stroke="white" stroke-width="2"></line>
    </svg>`);
    el._x = x;
  };

  // Pointer events cover mouse, pen and touch; touch-action: none (CSS)
  // keeps a horizontal drag from scrolling or zooming the page.
  const pick = event => {
    const x = el._x;
    if (!x) return;
    const rect = el.getBoundingClientRect();
    const t = x.invert(event.clientX - rect.left);
    const i = Math.min(points.length - 1, d3.bisector(d => d.ts).center(points, t));
    onSelect(i);
  };
  el.addEventListener('pointerdown', event => {
    el.setPointerCapture(event.pointerId);
    pick(event);
  });
  el.addEventListener('pointermove', event => {
    if (el.hasPointerCapture(event.pointerId)) pick(event);
  });

  return {
    el,
    moveTo(i) {
      cursorAt = i;
      draw();
    },
    destroy: () => ro.disconnect(),
  };
}

// Calls `onTap` for a tap or click on a marker. Mapbox cancels the
// touchstart on its container, so phones never send markers a click;
// pointer events still arrive. A drag that starts on a marker pans the map
// and isn't a tap.
export function onMarkerTap(el, onTap) {
  let down = null;
  el.addEventListener('pointerdown', event => {
    down = { x: event.clientX, y: event.clientY };
  });
  el.addEventListener('pointerup', event => {
    if (down && (event.clientX - down.x) ** 2 + (event.clientY - down.y) ** 2 < 10 * 10) onTap();
    down = null;
  });
  el.addEventListener('pointercancel', () => (down = null));
}

// A callout as a map marker: its emoji on a white badge, with a tail
// pointing down at the spot. `callout.run` (0 or 1), when set, picks a
// run-colored badge variant for the compare viewer; plain callouts (no
// `run`) render as before.
export function calloutMarker(callout, onTap) {
  const cls = callout.run === 1 ? 'track-callout track-callout-run2' : callout.run === 0 ? 'track-callout track-callout-run1' : 'track-callout';
  const el = html`<button class=${cls} type="button" aria-label=${callout.text}>${callout.icon}</button>`;
  // A callout carrying its own color (the together page's riders).
  if (callout.color) el.style.setProperty('--c', callout.color);
  onMarkerTap(el, onTap);
  return new mapboxgl.Marker({ element: el, anchor: 'bottom' }).setLngLat([+callout.lon, +callout.lat]);
}

// The buoy's swell: a dot with an arrow per component, pointing the way
// the swell travels and as long as it is tall (relative to the primary).
// rotationAlignment 'map' turns the arrows with the map.
export function buoyMarker({ lon, lat, summary }, onTap) {
  const color = '#0ea5e9';
  const swells = [summary.primary, ...summary.components].filter(Boolean);
  const length = d3.scaleLinear([0, summary.primary.height], [0, 60]).clamp(true);
  const r = 72;
  const el = html`<button class="track-buoy" type="button" aria-label="Pauwela buoy swell">${svg`<svg width=${r * 2} height=${r * 2} viewBox="${-r} ${-r} ${r * 2} ${r * 2}">
    <defs><marker id="track-buoy-arrowhead" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto"><path d="M0,0 L10,5 L0,10 z" fill=${color}></path></marker></defs>
    ${swells.map(d => {
      const l = Math.max(15, length(d.height));
      const a = ((d.direction + 180) * Math.PI) / 180;
      return svg`<line x2=${l * Math.sin(a)} y2=${-l * Math.cos(a)} stroke=${color} stroke-width="2.5" stroke-linecap="round" opacity="0.85" marker-end="url(#track-buoy-arrowhead)"></line>`;
    })}
    <circle r="6" fill=${color} fill-opacity="0.85" stroke="white" stroke-width="1.5"></circle>
    <circle r="20" fill="transparent"></circle>
  </svg>`}</button>`;
  onMarkerTap(el, onTap);
  return new mapboxgl.Marker({ element: el, rotationAlignment: 'map' }).setLngLat([lon, lat]);
}

// The wind rose in its own SVG, sized to what it drew.
export function windRoseInset(wind, width, title = 'Wind (avg)') {
  const scale = windRoseScale(width);
  const el = svg`<svg class="track-wind-rose"></svg>`;
  const sel = d3.select(el);
  addWindRose(d3, sel, wind, { x: 0, y: 0, title, scheme: WIND_SPEED_COLORS, scale });
  return el;
}

export function fitToContents(el) {
  const box = el.getBBox();
  if (!box.width) return;
  const pad = 4;
  el.setAttribute('viewBox', [box.x - pad, box.y - pad, box.width + pad * 2, box.height + pad * 2].join(' '));
  el.setAttribute('width', box.width + pad * 2);
  el.setAttribute('height', box.height + pad * 2);
}

export const lineFeature = (a, b) => ({
  type: 'Feature',
  properties: {},
  geometry: { type: 'LineString', coordinates: [a, b] },
});

export const emptyCollection = { type: 'FeatureCollection', features: [] };

// The start and finish lines a run is timed on (data.js courseLinesFor,
// dwp #143) as dashed map lines, labeled. Shared by the run and compare
// track viewers; the run viewer's Layers menu toggles 'course-lines' and
// 'course-labels'.
export function addCourseLayers(map, courseLines, on = true) {
  const vis = on ? 'visible' : 'none';
  const features = courseLines.map(l => ({
    type: 'Feature',
    properties: { kind: l.kind, label: l.kind === 'start' ? 'Start' : 'Finish' },
    geometry: { type: 'LineString', coordinates: l.coords },
  }));
  map.addSource('course', { type: 'geojson', data: { type: 'FeatureCollection', features } });
  map.addLayer({
    id: 'course-lines',
    type: 'line',
    source: 'course',
    layout: { visibility: vis },
    paint: {
      'line-color': ['match', ['get', 'kind'], 'start', '#3ce07a', '#ffffff'],
      'line-width': 2.5,
      'line-dasharray': [3, 2],
    },
  });
  map.addLayer({
    id: 'course-labels',
    type: 'symbol',
    source: 'course',
    layout: {
      visibility: vis,
      'symbol-placement': 'line-center',
      'text-field': ['get', 'label'],
      'text-size': 12,
    },
    paint: {
      'text-color': ['match', ['get', 'kind'], 'start', '#3ce07a', '#ffffff'],
      'text-halo-color': '#000',
      'text-halo-width': 1.5,
    },
  });
}

// `meta` is a runs.csv row (fetchMeta), `points` its track (fetchRun).
// `invalidation` is Framework's promise for cleaning up when the cell
// re-runs. The annotations are optional: `callouts` (findCallouts),
// `fastestSegment` (fastestKm), `wind` (fetchWind) and `buoy`
// ({lon, lat, summary, text}, with summary from summarizeSwellPartition).
// `trim` is run.json's (db/app-json.mjs): what the run's trim cut.
// `courseLines` (data.js courseLinesFor) are the start and finish lines
// the run is timed on (dwp #143). `current` ({minutes(), grid()}, each a
// promise of the run's current rows, dwp #257) adds the Current and Model
// current layers, off until picked.
export function trackViewer(
  meta,
  points,
  { invalidation, backHref, callouts = [], fastestSegment = null, wind = [], buoy = null, trim = null, courseLines = [], current = null } = {}
) {
  const approximate = points[0]?.approximate ?? false;
  const end = new Date(meta.ts.getTime() + meta.duration_sec * 1000);
  const mapEl = html`<div class="track-map"></div>`;
  const readout = html`<div class="track-readout"></div>`;
  const details = html`<div class="track-details"></div>`;
  // The wind rose sits under the title bar, a layer like the rest; on a
  // phone it starts off so it doesn't cover the track.
  const windBox = wind.length ? html`<div class="track-wind"></div>` : null;
  // The wind at the picked moment, for the readout (dwp #115).
  const windNow = wind.length ? windSampler(wind) : null;
  const trimmed = trim && trim.head.points.length + trim.tail.points.length > 0;
  const chart = approximate || points.length < 2 ? null : strip(points, { onSelect: i => select(i) });
  let styleReady;
  const ready = new Promise(resolve => (styleReady = resolve));
  const currents =
    current && !approximate
      ? currentLayers({ load: current, points, map: () => map, ready: () => ready, onLoaded: () => select(selected, { keepInfo: true }) })
      : null;

  const root = html`<div class="track-app">
    ${mapEl}
    ${windBox ? html`<div class="track-wind-area">${windBox}</div>` : ''}
    ${currents?.legend ?? ''}
    <header class="track-bar">
      <a class="track-back" href=${backHref} aria-label="Back to the run">‹</a>
      <div class="track-title">
        <div class="track-route">${meta.start_beach} → ${meta.end_beach}</div>
        <div class="track-sub">${fmt.shortStamp(meta.ts)}–${fmt.clock(end)} · ${fmt.distanceKm(meta.distance_km)} · ${fmt.seconds(meta.duration_sec)}${
          meta.avg_wavg ? ` · ${fmt.wind(meta.avg_wavg, meta.avg_wgust, meta.avg_wdir)}` : ''
        }</div>
      </div>
    </header>
    <footer class="track-panel">
      ${readout}
      ${details}
      ${chart ? chart.el : html`<div class="track-note">No GPS track for this run: the gray line is an approximate route between the beaches.</div>`}
    </footer>
  </div>`;

  // An info box on a tapped callout or the buoy, saying what it is.
  // Picking another point on the track or the strip closes it.
  const info = new mapboxgl.Popup({ closeButton: false, closeOnClick: false, maxWidth: '280px', className: 'track-info' });
  // The box goes below a spot in the top half of the map and above one in
  // the bottom half, so it stays clear of the bars; `above` and `below` are
  // how far from the spot that is (the callout badge stands above its spot).
  function showInfo(text, lngLat, { above, below }) {
    const top = map.project(lngLat).y < mapEl.clientHeight / 2;
    info.remove();
    info.options.anchor = top ? 'top' : 'bottom';
    info.setOffset(top ? [0, below] : [0, -above]).setLngLat(lngLat).setText(text).addTo(map);
  }

  let map = null;
  let selected = 0;
  function select(i, { keepInfo = false } = {}) {
    selected = i;
    const d = points[i];
    if (!d) return;
    if (!keepInfo) info.remove();
    map?.getSource('cursor')?.setData(pointFeature(d));
    map
      ?.getSource('nearest-land')
      ?.setData(
        !approximate && d.nearest_land_lat && d.nearest_land_lon
          ? {
              type: 'FeatureCollection',
              features: [
                lineFeature([d.lon, d.lat], [+d.nearest_land_lon, +d.nearest_land_lat]),
                pointFeature({ lon: +d.nearest_land_lon, lat: +d.nearest_land_lat }),
              ],
            }
          : emptyCollection
      );
    chart?.moveTo(i);
    details.textContent = [
      approximate ? null : `${fmt.timeDiff(points[0].ts, d.ts)} elapsed`,
      approximate || !d.distance_to_land ? null : `${fmt.distanceM(d.distance_to_land)} from land`,
      d.odometer ? `odometer ${fmt.distanceM(d.odometer)}` : null,
      d.foil_odometer ? `${fmt.distanceM(d.foil_odometer)} on foil` : null,
    ]
      .filter(Boolean)
      .join(' · ');
    // The wind at this moment, interpolated between the station's readings
    // (dwp #115): ≈ when it was interpolated rather than read, and no slot at
    // all when the station was down or the run's region has no station.
    const w = approximate ? null : windNow?.(d.ts);
    const windText = w && fmt.windShort(w.wavg, w.wgust, w.wdir);
    currents?.pick(d.ts);
    const cur = approximate ? null : currents?.at(d.ts);
    readout.replaceChildren(
      ...(approximate
        ? [html`<span>${fmt.clock(meta.ts)}–${fmt.clock(end)}</span>`, html`<span>${meta.paddle_up_count ?? 0} paddle ups</span>`]
        : [
            html`<span><b>${fmt.clock(d.ts)}</b></span>`,
            html`<span><b>${d.speed == null ? '–' : fmt.speedNoUnit(d.speed)}</b> ${fmt.speedLabel}</span>`,
            html`<span><b>${d.hr ?? '–'}</b> bpm</span>`,
            html`<span><b>${fmt.distanceOf(d.distance).toFixed(2)}</b> ${fmt.distanceLabel}</span>`,
            windText && html`<span class="track-readout-wind">${w.approx ? '≈' : ''}${windText}</span>`,
            cur && html`<span class="track-readout-wind" style="color: ${cur.color}" title=${cur.title}><b style="font-size: inherit">${cur.text}</b></span>`,
          ].filter(Boolean))
    );
  }

  // Mapbox sizes its canvas from the container when it's created, so wait
  // until Framework has put the viewer on the page, and follow the
  // container's size after that (rotation, browser chrome showing/hiding).
  function init() {
    if (windBox) {
      const rose = windRoseInset(wind, window.innerWidth);
      windBox.append(rose);
      fitToContents(rose);
      windBox.hidden = !LayersControl.stored('wind', window.innerWidth >= 640);
    }
    setAccessToken();
    map = new mapboxgl.Map({
      container: mapEl,
      style: mapStyle(),
      bounds: pointBounds(points),
      // Clear of the bars, and of the wind rose when it starts out open.
      fitBoundsOptions: {
        padding: { top: 80, bottom: 150, left: windBox && !windBox.hidden ? windBox.offsetWidth + 24 : 30, right: 50 },
      },
      attributionControl: false,
      pitchWithRotate: false,
    });
    map.addControl(new mapboxgl.AttributionControl({ compact: true }), 'bottom-left');
    map.addControl(new mapboxgl.NavigationControl({ showZoom: false, visualizePitch: false }), 'top-right');
    // Each layer's apply runs once at once, and again from the menu; the
    // map's own layers may not be there yet (whenStyleReady sets them).
    const shown = {};
    const visible = (id, on) => map.getLayer(id) && map.setLayoutProperty(id, 'visibility', on ? 'visible' : 'none');
    let buoyEl = null;
    const layers = [
      callouts.length && { key: 'callouts', title: 'Callouts', on: true,
        apply: on => root.classList.toggle('dwp-hide-annotations', !on) },
      fastestSegment && { key: 'fastest', title: 'Best km', on: true,
        apply: on => visible('fastest', (shown.fastest = on)) },
      windBox && { key: 'wind', title: 'Wind', on: window.innerWidth >= 640, apply: on => (windBox.hidden = !on) },
      buoy?.summary?.primary && { key: 'buoy', title: 'Buoy swell', on: true,
        apply: on => buoyEl && (buoyEl.style.display = (shown.buoy = on) ? '' : 'none') },
      trimmed && { key: 'trimmed', title: 'Trimmed parts', on: true, apply: on => visible('trimmed', (shown.trimmed = on)) },
      courseLines.length && { key: 'course', title: 'Course lines', on: true,
        apply: on => ['course-lines', 'course-labels'].forEach(id => visible(id, (shown.course = on))) },
      ...(currents?.layers ?? []),
    ].filter(Boolean);
    if (layers.length) map.addControl(new LayersControl(layers), 'top-right');
    if (trim) map.addControl(new TrimControl(trim, meta, fmt.seconds), 'top-right');
    invalidation?.then(() => {
      map.remove();
      chart?.destroy();
    });

    whenStyleReady(map, () => {
      addTrackLayers(map, trackLines(points, approximate), endFeatures(points));
      // What the trim cut off, faint, from the start and finish dots out.
      if (trimmed) {
        const ll = p => [p[2], p[1]];
        const first = points[0];
        const last = points.at(-1);
        const lines = [
          trim.head.points.length && [...trim.head.points.map(ll), [first.lon, first.lat]],
          trim.tail.points.length && [[last.lon, last.lat], ...trim.tail.points.map(ll)],
        ].filter(Boolean);
        map.addSource('trimmed', {
          type: 'geojson',
          data: { type: 'FeatureCollection', features: lines.map(c => ({ type: 'Feature', properties: {}, geometry: { type: 'LineString', coordinates: c } })) },
        });
        map.addLayer(
          {
            id: 'trimmed',
            type: 'line',
            source: 'trimmed',
            layout: { visibility: shown.trimmed === false ? 'none' : 'visible' },
            paint: { 'line-color': '#fff', 'line-opacity': 0.55, 'line-width': 2, 'line-dasharray': [1.5, 2] },
          },
          'track-casing'
        );
      }
      if (courseLines.length) addCourseLayers(map, courseLines, shown.course !== false);
      if (fastestSegment) {
        const { startReading: a, endReading: b } = fastestSegment;
        map.addSource('fastest', { type: 'geojson', data: lineFeature([a.lon, a.lat], [b.lon, b.lat]) });
        map.addLayer({
          id: 'fastest',
          type: 'line',
          source: 'fastest',
          layout: { visibility: shown.fastest === false ? 'none' : 'visible' },
          paint: { 'line-color': '#f0f', 'line-width': 3, 'line-opacity': 0.85, 'line-dasharray': [1.5, 1.5] },
        });
      }
      map.addSource('nearest-land', { type: 'geojson', data: emptyCollection });
      map.addLayer({
        id: 'nearest-land',
        type: 'line',
        source: 'nearest-land',
        paint: { 'line-color': '#ff6b6b', 'line-width': 2, 'line-opacity': 0.85, 'line-dasharray': [2, 2] },
      });
      map.addLayer({
        id: 'nearest-land-point',
        type: 'circle',
        source: 'nearest-land',
        filter: ['==', ['geometry-type'], 'Point'],
        paint: { 'circle-radius': 4, 'circle-color': '#ff6b6b', 'circle-stroke-color': '#fff', 'circle-stroke-width': 1 },
      });
      map.addSource('cursor', { type: 'geojson', data: pointFeature(points[selected]) });
      map.addLayer({
        id: 'cursor',
        type: 'circle',
        source: 'cursor',
        paint: { 'circle-radius': 8, 'circle-color': '#fff', 'circle-stroke-color': '#111', 'circle-stroke-width': 3 },
      });
      select(selected);
      // Callouts often stack up (the fastest km starts near the top speed),
      // so a tap explains every callout whose badge overlaps the tapped one.
      callouts.forEach(c => {
        const i = points.findIndex(d => d.lat === c.lat && d.lon === c.lon);
        calloutMarker(c, () => {
          if (i >= 0) select(i, { keepInfo: true });
          const p = map.project([+c.lon, +c.lat]);
          const near = callouts.filter(o => {
            const q = map.project([+o.lon, +o.lat]);
            return (q.x - p.x) ** 2 + (q.y - p.y) ** 2 < 32 * 32;
          });
          showInfo([...new Set(near.map(o => `${o.icon} ${o.text}`))].join('\n'), [+c.lon, +c.lat], { above: 40, below: 6 });
        }).addTo(map);
      });
      if (buoy?.summary?.primary) {
        const m = buoyMarker(buoy, () => showInfo(buoy.text, [buoy.lon, buoy.lat], { above: 12, below: 12 })).addTo(map);
        buoyEl = m.getElement();
        if (shown.buoy === false) buoyEl.style.display = 'none';
      }
      root.dataset.ready = 'true';
      styleReady();
    });

    // Tap (or click) near the track to pick the closest point, within a
    // finger's width.
    if (!approximate) {
      map.on('click', event => {
        // The map also sees taps on the markers; those are theirs.
        if (event.originalEvent.target.closest?.('.track-callout, .track-buoy')) return;
        info.remove();
        const { x, y } = event.point;
        let best = -1;
        let bestDist = 30 * 30;
        points.forEach((d, i) => {
          const p = map.project([d.lon, d.lat]);
          const dist = (p.x - x) ** 2 + (p.y - y) ** 2;
          if (dist < bestDist) {
            bestDist = dist;
            best = i;
          }
        });
        if (best >= 0) select(best);
      });
    }

    const ro = new ResizeObserver(() => map.resize());
    ro.observe(mapEl);
    // Keep the map's bottom controls above the panel, whatever its height.
    const panel = root.querySelector('.track-panel');
    const panelRo = new ResizeObserver(() => root.style.setProperty('--track-panel-height', `${panel.offsetHeight}px`));
    panelRo.observe(panel);
    invalidation?.then(() => panelRo.disconnect());
    invalidation?.then(() => ro.disconnect());
  }
  (function whenAttached() {
    if (root.isConnected) init();
    else requestAnimationFrame(whenAttached);
  })();

  select(0);
  return root;
}
