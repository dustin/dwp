// The one run map on the web: a run, or several runs at once (compare,
// rode together, the runs list), on a Mapbox GL map with a readout and a
// speed strip to scrub along. It comes in two sizes that behave the same:
//  - full screen (track.html, comparetrack.html, togethertrack.html), with
//    a title bar and a back link;
//  - inline, in a card on a page (run, compare, together, course, runs),
//    as tall as map.js's run map always was, with a button to open the
//    full-screen one.
//
// Everything drawn over the tracks is a native map piece, so it follows
// rotation, and the Layers button turns each on or off, remembered in this
// browser for every map (dwp #142): callouts (top speed, odometer
// milestones, pins, ...) as markers, the fastest km as a dashed line, the
// start and finish lines, the buoy's swell arrows, the wind rose, and for
// one run what its trim cut and the ocean current (dwp #257).
//
// Dragging along the strip, tapping a track, or on a computer pointing at
// it, picks a moment: every run's cursor moves to its point at that many
// seconds since its own start (or, with `sameClock`, at that clock time),
// and the readout says where each one was.

import * as d3 from 'npm:d3';
import { html, svg } from 'npm:htl';
import * as fmt from './formatters.js';
import { units } from './units.js';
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
  mapTransform,
  pointIndex,
  LayersControl,
  TrimControl,
} from './gl-map.js';

// Two runs (compare) are green and orange, as the compare page's colors
// (compareColorizers); more take the together page's hues in order.
export const RUN_COLORS = ['hsl(140, 80%, 45%)', 'hsl(30, 85%, 55%)'];
const HUES = [140, 30, 210, 280, 340, 55];
export const runColor = (i, n) => (n <= 2 ? RUN_COLORS[i] : `hsl(${HUES[i % HUES.length]}, 80%, 55%)`);

// Half as tall as it is wide, as the run map always was, but tall enough
// to use on a phone and no taller than most of the screen on a wide
// monitor.
function mapHeight(width) {
  const maxHeight = Math.max(320, window.innerHeight * 0.75);
  return Math.round(Math.min(Math.max(width * 0.5, Math.min(width, 360)), maxHeight));
}

const coarsePointer = () => window.matchMedia?.('(pointer: coarse)').matches ?? false;

// Elapsed milliseconds since `t0` (seconds; each run's own start unless
// given), precomputed so picking a point by elapsed time is a binary search.
function withElapsed(points, t0 = points[0]?.tsi) {
  if (!points.length) return points;
  return points.map(d => ({ ...d, elapsed: (d.tsi - t0) * 1000 }));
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
// pointing down at the spot, ringed in its run's color when it has one.
function calloutMarker(callout, color, onTap) {
  const el = html`<button class="track-callout" type="button" aria-label=${callout.text}>${callout.icon}</button>`;
  if (color) el.style.setProperty('--c', color);
  onMarkerTap(el, onTap);
  return new mapboxgl.Marker({ element: el, anchor: 'bottom' }).setLngLat([+callout.lon, +callout.lat]);
}

// The buoy's swell: a dot with an arrow per component, pointing the way
// the swell travels and as long as it is tall (relative to the primary).
// rotationAlignment 'map' turns the arrows with the map.
function buoyMarker({ lon, lat, summary }, onTap) {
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

// A wind rose in its own SVG, sized to what it drew.
function windRoseInset(wind, width, title) {
  const el = svg`<svg class="track-wind-rose"></svg>`;
  addWindRose(d3, d3.select(el), wind, { x: 0, y: 0, title, scheme: WIND_SPEED_COLORS, scale: windRoseScale(width) });
  return el;
}

function fitToContents(el) {
  const box = el.getBBox();
  if (!box.width) return;
  const pad = 4;
  el.setAttribute('viewBox', [box.x - pad, box.y - pad, box.width + pad * 2, box.height + pad * 2].join(' '));
  el.setAttribute('width', box.width + pad * 2);
  el.setAttribute('height', box.height + pad * 2);
}

const lineFeature = (a, b) => ({
  type: 'Feature',
  properties: {},
  geometry: { type: 'LineString', coordinates: [a, b] },
});

const emptyCollection = { type: 'FeatureCollection', features: [] };

// The start and finish lines runs are timed on (data.js courseLinesFor,
// dwp #143) as dashed map lines, labeled.
function addCourseLayers(map, courseLines, on) {
  const vis = on ? 'visible' : 'none';
  const features = courseLines.map(l => ({
    type: 'Feature',
    properties: { kind: l.kind, label: l.kind === 'start' ? 'Start' : 'Finish' },
    geometry: { type: 'LineString', coordinates: l.coords },
  }));
  map.addSource('course', { type: 'geojson', data: { type: 'FeatureCollection', features } });
  const color = ['match', ['get', 'kind'], 'start', '#3ce07a', '#ffffff'];
  map.addLayer({
    id: 'course-lines',
    type: 'line',
    source: 'course',
    layout: { visibility: vis },
    paint: { 'line-color': color, 'line-width': 2.5, 'line-dasharray': [3, 2] },
  });
  map.addLayer({
    id: 'course-labels',
    type: 'symbol',
    source: 'course',
    layout: { visibility: vis, 'symbol-placement': 'line-center', 'text-field': ['get', 'label'], 'text-size': 12 },
    paint: { 'text-color': color, 'text-halo-color': '#000', 'text-halo-width': 1.5 },
  });
}

// The strip under the map, on an elapsed-time axis. One run: speed as an
// area (dark green on foil, dark red off) and heart rate as a red line on
// its own scale. Several: one area per run in its color. A white line is
// the picked moment.
function strip(tracks, { single, colors, onSelect }) {
  const height = 64;
  const el = html`<div class="track-strip"></div>`;
  let cursorAt = 0;
  const maxElapsed = Math.max(0, ...tracks.map(points => d3.max(points, d => d.elapsed) ?? 0));
  const maxSpeed = Math.max(1, ...tracks.map(points => d3.max(points, d => d.speed) ?? 0));

  const draw = () => {
    const width = el.clientWidth;
    if (!width) return;
    const x = d3.scaleLinear([0, maxElapsed || 1], [0, width]);
    const y = d3.scaleLinear([0, maxSpeed], [height - 2, 4]);
    const area = (points, defined) =>
      d3
        .area()
        .defined(defined)
        .x(d => x(d.elapsed))
        .y0(height)
        .y1(d => y(d.speed))(points);
    let marks;
    if (single) {
      const points = tracks[0];
      const hrs = points.filter(d => d.hr);
      const yHr = d3.scaleLinear(d3.extent(hrs, d => d.hr), [height - 6, 6]);
      const hrLine = d3
        .line()
        .defined(d => d.hr)
        .x(d => x(d.elapsed))
        .y(d => yHr(d.hr))(points);
      marks = [
        svg`<path d=${area(points, d => d.speed != null && d.speed > FOIL_THRESHOLD_KPH)} fill="#2e7d32" fill-opacity="0.8"></path>`,
        svg`<path d=${area(points, d => d.speed != null && d.speed <= FOIL_THRESHOLD_KPH)} fill="#a33" fill-opacity="0.7"></path>`,
        hrs.length ? svg`<path d=${hrLine} fill="none" stroke="#ff6b6b" stroke-width="1.5"></path>` : '',
      ];
    } else {
      marks = tracks.map((points, i) => svg`<path d=${area(points, d => d.speed != null)} fill=${colors[i]} fill-opacity="0.55"></path>`);
    }
    el.replaceChildren(html`<svg width=${width} height=${height}>
      ${marks}
      <line x1=${x(cursorAt)} x2=${x(cursorAt)} y1="0" y2=${height} stroke="white" stroke-width="2"></line>
    </svg>`);
    el._x = x;
  };
  const ro = new ResizeObserver(draw);
  ro.observe(el);

  // Pointer events cover mouse, pen and touch; touch-action: none (CSS)
  // keeps a horizontal drag from scrolling or zooming the page.
  const pick = event => {
    const x = el._x;
    if (!x) return;
    const rect = el.getBoundingClientRect();
    onSelect(Math.max(0, Math.min(maxElapsed, x.invert(event.clientX - rect.left))));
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
    maxElapsed,
    moveTo(elapsed) {
      cursorAt = elapsed;
      draw();
    },
    destroy: () => ro.disconnect(),
  };
}

// Fine steps beside the strip, which is too coarse on a phone: a tap is one
// second, holding keeps stepping and speeds up.
function stepButton(dir, stepBy) {
  const b = html`<button class="track-step" type="button" aria-label=${dir < 0 ? 'Back one second' : 'Forward one second'}>${dir < 0 ? '‹' : '›'}</button>`;
  let timer = null;
  const stop = () => {
    clearTimeout(timer);
    timer = null;
  };
  b.addEventListener('pointerdown', event => {
    event.preventDefault();
    b.setPointerCapture(event.pointerId);
    stepBy(dir * 1000);
    let n = 0;
    const again = () => {
      n++;
      stepBy(dir * (n < 10 ? 1000 : n < 30 ? 2000 : 5000));
      timer = setTimeout(again, 100);
    };
    timer = setTimeout(again, 400);
  });
  for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) b.addEventListener(type, stop);
  b.addEventListener('contextmenu', event => event.preventDefault());
  b.addEventListener('click', event => {
    if (event.detail === 0) stepBy(dir * 1000);
  });
  return b;
}

// A map button that opens the full-screen map.
class ExpandControl {
  constructor(href) {
    this.href = href;
  }
  onAdd() {
    this.el = document.createElement('div');
    this.el.className = 'mapboxgl-ctrl mapboxgl-ctrl-group';
    const a = this.el.appendChild(document.createElement('a'));
    a.href = this.href;
    a.className = 'track-expand';
    a.title = 'Full screen';
    a.setAttribute('aria-label', 'Full screen');
    a.textContent = '⤢';
    return this.el;
  }
  onRemove() {
    this.el.remove();
  }
}

// `metas` are runs.csv rows (fetchMeta) and `pointsArr` their tracks
// (fetchRun, only points with a position), one or more. Options:
//  - `inline`: a card-sized map with `expandHref` for the full-screen one;
//    otherwise full screen, with `backHref`/`backLabel` and `titles`
//    (elements for the title bar; by default each run's route and time).
//  - `colorizers`: per run, speed → color (default speedColor; gray for an
//    approximate route). `colors`: per run, for its cursor, strip and
//    callouts (default runColor). `names`: per run, for the readout.
//  - `callouts` (findCallouts, each tagged with its run's index `run` when
//    there are several runs), `fastestSegments` (fastestKm per run),
//    `winds` (fetchWind per run, or one shared by all), `buoy` ({lon, lat,
//    summary, text}), `courseLines` (data.js courseLinesFor).
//  - One run only: `trim` (run.json's, db/app-json.mjs) and `current`
//    ({minutes(), grid()}, each a promise of the run's current rows).
//  - `sameClock`: pick moments by clock time rather than time since each
//    run's start (rode together), with `trailSec` seconds of trail drawn
//    behind each cursor and the distance between riders in the readout.
//  - `invalidation`: Framework's promise for cleaning up.
export function runViewer(
  metas,
  pointsArr,
  {
    inline = false,
    invalidation,
    backHref,
    backLabel = 'Back to the run',
    expandHref = null,
    titles = null,
    colorizers = null,
    colors = null,
    names = null,
    callouts = [],
    fastestSegments = [],
    winds = [],
    buoy = null,
    courseLines = [],
    trim = null,
    current = null,
    sameClock = false,
    trailSec = 0,
  } = {}
) {
  addStyle();
  const n = pointsArr.length;
  const single = n === 1;
  colors ??= pointsArr.map((_, i) => runColor(i, n));
  const t0 = sameClock ? Math.min(...pointsArr.filter(p => p.length).map(p => p[0].tsi)) : undefined;
  const tracks = pointsArr.map(points => withElapsed(points, t0));
  const approximate = tracks.map(points => points[0]?.approximate ?? false);
  colorizers = tracks.map((points, i) =>
    approximate[i] ? () => APPROXIMATE_COLOR : colorizers?.[i] ?? speedColor(points.map(d => d.speed))
  );
  const ends = metas.map(m => new Date(m.ts.getTime() + m.duration_sec * 1000));
  const scrubbable = tracks.some((points, i) => !approximate[i] && points.length >= 2);
  const trimmed = single && trim && trim.head.points.length + trim.tail.points.length > 0;
  const fastest = fastestSegments.filter(Boolean);

  const stage = html`<div class="track-stage"></div>`;
  const mapEl = html`<div class="track-map"></div>`;
  const readout = html`<div class=${single ? 'track-readout' : 'track-readout track-readout-compare'}></div>`;
  const details = html`<div class="track-details"></div>`;
  // The wind roses sit at the top left, a layer like the rest; on a phone
  // they start off so they don't cover the track.
  const roses = winds.map((w, i) => (w?.length ? [w, winds.length > 1 ? `Wind ${i + 1} (avg)` : 'Wind (avg)'] : null)).filter(Boolean);
  const windBox = roses.length ? html`<div class="track-wind"></div>` : null;
  // The wind at the picked moment, for the readout (dwp #115). One wind
  // covering several tracks is the together page's shared day: every rider
  // gets it, and on one clock it's said once, on the time line.
  const shared = winds.length === 1 && !single ? winds[0] : null;
  const sharedClockWind = !!shared?.length && sameClock;
  const windNow = metas.map((_, i) => windSampler(winds[i]?.length ? winds[i] : shared ?? []));
  const chart = scrubbable ? strip(tracks, { single, colors, onSelect: e => select(e) }) : null;
  let currentAt = 0;
  const stepBy = ms => chart && select(Math.max(0, Math.min(chart.maxElapsed, currentAt + ms)));

  let map = null;
  let styleReady;
  const ready = new Promise(resolve => (styleReady = resolve));
  const currents =
    single && current && !approximate[0]
      ? currentLayers({ load: current, points: tracks[0], map: () => map, ready: () => ready, onLoaded: () => select(currentAt, { keepInfo: true }) })
      : null;

  stage.append(mapEl);
  if (windBox) stage.append(html`<div class="track-wind-area">${windBox}</div>`);
  if (currents?.legend) stage.append(currents.legend);

  const header = inline
    ? null
    : html`<header class="track-bar">
        <a class="track-back" href=${backHref} aria-label=${backLabel}>‹</a>
        <div class="track-title">${
          titles ??
          (single
            ? html`<div class="track-route">${metas[0].start_beach} → ${metas[0].end_beach}</div>
                <div class="track-sub">${fmt.shortStamp(metas[0].ts)}–${fmt.clock(ends[0])} · ${fmt.distanceKm(metas[0].distance_km)} · ${fmt.seconds(metas[0].duration_sec)}${
                  metas[0].avg_wavg ? ` · ${fmt.wind(metas[0].avg_wavg, metas[0].avg_wgust, metas[0].avg_wdir)}` : ''
                }</div>`
            : metas.map(
                (m, i) =>
                  html`<div class="track-route" style=${`color: ${colors[i]}`}>${m.start_beach} → ${m.end_beach}
                    <span class="track-sub">${fmt.shortStamp(m.ts)}–${fmt.clock(ends[i])} · ${fmt.distanceKm(m.distance_km)}</span></div>`
              ))
        }</div>
      </header>`;
  const note = approximate.every(Boolean)
    ? html`<div class="track-note">No GPS track for ${single ? 'this run' : n === 2 ? 'either run' : 'these runs'}: the gray line is an approximate route between the beaches.</div>`
    : html`<div class="track-note">No track to scrub along.</div>`;
  const panel = html`<footer class="track-panel">
    ${readout}
    ${details}
    ${chart ? html`<div class="track-scrub">${stepButton(-1, stepBy)}${chart.el}${stepButton(1, stepBy)}</div>` : note}
  </footer>`;
  const root = html`<div class=${inline ? 'track-app track-inline' : 'track-app track-full'} data-run-map="">
    ${stage}${header ?? ''}${panel}
  </div>`;

  // Full screen, arrow keys step too (Shift for 10 s); inline they'd take
  // the page's.
  if (!inline && chart) {
    const onKey = event => {
      if (event.target.closest?.('input, textarea')) return;
      const dir = event.key === 'ArrowLeft' ? -1 : event.key === 'ArrowRight' ? 1 : 0;
      if (!dir) return;
      event.preventDefault();
      stepBy(dir * (event.shiftKey ? 10000 : 1000));
    };
    window.addEventListener('keydown', onKey);
    invalidation?.then(() => window.removeEventListener('keydown', onKey));
  }

  // An info box on a tapped callout or the buoy, saying what it is. The box
  // goes below a spot in the top half of the map and above one in the
  // bottom half, so it stays clear of the bars; `above` and `below` are how
  // far from the spot that is (the callout badge stands above its spot).
  const info = new mapboxgl.Popup({ closeButton: false, closeOnClick: false, maxWidth: '280px', className: 'track-info' });
  function showInfo(text, lngLat, { above, below }) {
    const top = map.project(lngLat).y < mapEl.clientHeight / 2;
    info.remove();
    info.options.anchor = top ? 'top' : 'bottom';
    info.setOffset(top ? [0, below] : [0, -above]).setLngLat(lngLat).setText(text).addTo(map);
  }

  // The index per run for the picked moment.
  let selected = tracks.map(() => 0);
  const onTrack = (i, elapsed) => {
    const points = tracks[i];
    return !approximate[i] && points.length && elapsed >= points[0].elapsed - 5000 ? points[selected[i]] : null;
  };

  function select(elapsed, { keepInfo = false } = {}) {
    if (!keepInfo) info.remove();
    currentAt = elapsed;
    selected = tracks.map(points =>
      points.length ? Math.max(0, Math.min(points.length - 1, d3.bisector(d => d.elapsed).center(points, elapsed))) : 0
    );
    map
      ?.getSource('cursor')
      ?.setData({
        type: 'FeatureCollection',
        features: tracks
          .map((points, i) => (points[selected[i]] && !approximate[i] ? pointFeature(points[selected[i]], { color: single ? '#fff' : colors[i] }) : null))
          .filter(Boolean),
      });
    if (trailSec) {
      // One segment per step so each can fade with its age.
      const trail = tracks.flatMap((points, i) => {
        const end = selected[i];
        const now = points[end]?.elapsed;
        if (now == null || approximate[i]) return [];
        const out = [];
        for (let j = end; j > 0 && now - points[j - 1].elapsed <= trailSec * 1000; j--) {
          const a = points[j - 1];
          const b = points[j];
          out.push({ ...lineFeature([a.lon, a.lat], [b.lon, b.lat]), properties: { color: colors[i], o: 1 - (0.85 * (now - b.elapsed)) / (trailSec * 1000) } });
        }
        return out;
      });
      map?.getSource('trail')?.setData({ type: 'FeatureCollection', features: trail });
    }
    chart?.moveTo(elapsed);
    if (single) readOne(tracks[0][selected[0]]);
    else readMany(elapsed);
  }

  // One run: the moment's clock time, speed, heart rate, distance, wind and
  // current, and a smaller line with elapsed time, distance from land and
  // the odometers; a dashed line to the nearest land (a layer, off at first).
  function readOne(d) {
    const meta = metas[0];
    const approx = approximate[0];
    if (!d) return;
    map
      ?.getSource('nearest-land')
      ?.setData(
        !approx && d.nearest_land_lat && d.nearest_land_lon
          ? {
              type: 'FeatureCollection',
              features: [
                lineFeature([d.lon, d.lat], [+d.nearest_land_lon, +d.nearest_land_lat]),
                pointFeature({ lon: +d.nearest_land_lon, lat: +d.nearest_land_lat }),
              ],
            }
          : emptyCollection
      );
    details.textContent = [
      approx ? null : `${fmt.timeDiff(tracks[0][0].ts, d.ts)} elapsed`,
      approx || !d.distance_to_land ? null : `${fmt.distanceM(d.distance_to_land)} from land`,
      d.odometer ? `odometer ${fmt.distanceM(d.odometer)}` : null,
      d.foil_odometer ? `${fmt.distanceM(d.foil_odometer)} on foil` : null,
      d.synthetic ? 'synthesized, not recorded' : null,
    ]
      .filter(Boolean)
      .join(' · ');
    // The wind at this moment, interpolated between the station's readings
    // (dwp #115): ≈ when it was interpolated rather than read, and no slot
    // at all when the station was down or the run's region has no station.
    const w = approx ? null : windNow[0]?.(d.ts);
    const windText = w && fmt.windShort(w.wavg, w.wgust, w.wdir);
    currents?.pick(d.ts);
    const cur = approx ? null : currents?.at(d.ts);
    readout.replaceChildren(
      ...(approx
        ? [html`<span>${fmt.clock(meta.ts)}–${fmt.clock(ends[0])}</span>`, html`<span>${meta.paddle_up_count ?? 0} paddle ups</span>`]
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

  // Several runs: a line per run in its color, and the moment below.
  function readMany(elapsed) {
    const lines = tracks.map((points, i) => {
      const m = metas[i];
      const d = points[selected[i]];
      if (!d) return null;
      const who = names ? html`<b>${names[i]}</b> ` : '';
      if (approximate[i]) return html`<span style=${`color: ${colors[i]}`}>${who}${fmt.clock(m.ts)}–${fmt.clock(ends[i])}</span>`;
      // Past the end of a rider's track the cursor stays on its last point.
      const done = sameClock && elapsed > points[points.length - 1].elapsed + 5000 ? ' · finished' : '';
      const w = sharedClockWind ? null : windNow[i]?.(d.ts);
      const windText = w && fmt.windShort(w.wavg, w.wgust, w.wdir);
      return html`<span style=${`color: ${colors[i]}`}>${who}<b>${d.speed == null ? '–' : fmt.speedNoUnit(d.speed)}</b> ${fmt.speedLabel}
        · <b>${d.hr ?? '–'}</b> bpm · <b>${fmt.distanceOf(d.distance).toFixed(2)}</b> ${fmt.distanceLabel}${done}${
        windText ? html`<span class="track-readout-wind"> · ${w.approx ? '≈' : ''}${windText}</span>` : ''
      }${gapsOf(i, elapsed)}</span>`;
    });
    readout.replaceChildren(...lines.filter(Boolean));
    drawGap(elapsed);
    const clock = new Date(t0 * 1000 + elapsed);
    const sw = sharedClockWind ? windNow[0]?.(clock) : null;
    const swText = sw && fmt.windShort(sw.wavg, sw.wgust, sw.wdir);
    details.replaceChildren(
      sameClock ? `${fmt.time(clock)} · ${fmt.seconds(elapsed / 1000)} since the first start` : `${fmt.seconds(elapsed / 1000)} elapsed`,
      swText ? html`<span class="track-readout-wind"> · ${sw.approx ? '≈' : ''}${swText}</span>` : ''
    );
  }

  // Out together, how far (straight line) each rider is from the others at
  // this moment; riders who haven't started yet are left out. Hovering a
  // gap (or tapping it, which pins it) draws it on the map as a dashed line
  // between the two riders, following them as time moves.
  let hoverGap = null;
  let pinnedGap = null;
  const gapKey = (i, j) => (i < j ? `${i}-${j}` : `${j}-${i}`);
  function drawGap(elapsed) {
    const key = hoverGap ?? pinnedGap;
    const [i, j] = key ? key.split('-').map(Number) : [];
    const a = key && onTrack(i, elapsed);
    const b = key && onTrack(j, elapsed);
    map?.getSource('gap')?.setData(a && b ? lineFeature([a.lon, a.lat], [b.lon, b.lat]) : emptyCollection);
    readout.querySelectorAll('.track-gap').forEach(el => el.classList.toggle('active', el.dataset.key === key));
  }
  function gapsOf(i, elapsed) {
    if (!sameClock || !names || n < 2) return '';
    const a = onTrack(i, elapsed);
    if (!a) return '';
    const gaps = tracks.flatMap((_, j) => {
      const b = j === i ? null : onTrack(j, elapsed);
      if (!b) return [];
      const key = gapKey(i, j);
      const el = html`<span class="track-gap" data-key=${key} style=${`color: ${colors[j]}`} title=${`Distance to ${names[j]}`}>+${units.distanceRough(
        d3.geoDistance([a.lon, a.lat], [b.lon, b.lat]) * 6371009
      )}</span>`;
      el.addEventListener('pointerenter', event => {
        if (event.pointerType !== 'mouse') return;
        hoverGap = key;
        drawGap(currentAt);
      });
      el.addEventListener('pointerleave', event => {
        if (event.pointerType !== 'mouse') return;
        hoverGap = null;
        drawGap(currentAt);
      });
      el.addEventListener('click', () => {
        pinnedGap = pinnedGap === key ? null : key;
        drawGap(currentAt);
      });
      return [el];
    });
    return gaps.length ? html`<span class="track-gaps"> · ${gaps.flatMap((g, k) => (k ? [' ', g] : [g]))}</span>` : '';
  }

  // The recorded point nearest a screen position, within `radius` pixels.
  const index = pointIndex(tracks.map((points, i) => (approximate[i] ? [] : points)));
  function nearest(x, y, radius) {
    if (!map.getBearing() && !map.getPitch()) return index.pick(mapTransform(map), x, y, radius)?.point ?? null;
    let best = null;
    let bestDist = radius * radius;
    tracks.forEach((points, i) => {
      if (approximate[i]) return;
      for (const d of points) {
        const p = map.project([d.lon, d.lat]);
        const dist = (p.x - x) ** 2 + (p.y - y) ** 2;
        if (dist < bestDist) {
          bestDist = dist;
          best = d;
        }
      }
    });
    return best;
  }

  // Mapbox sizes its canvas from the container when it's created, so wait
  // until the viewer is on the page, and follow the container's size after
  // that (rotation, browser chrome showing/hiding, the page's width).
  function init() {
    const resizers = [];
    const observe = (el, f) => {
      const ro = new ResizeObserver(f);
      ro.observe(el);
      resizers.push(ro);
    };
    if (inline) {
      const fit = () => (stage.style.height = `${mapHeight(root.clientWidth)}px`);
      fit();
      observe(root, fit);
    }
    if (windBox) {
      for (const [wind, title] of roses) {
        const rose = windRoseInset(wind, window.innerWidth, title);
        windBox.append(rose);
        fitToContents(rose);
      }
      windBox.hidden = !LayersControl.stored('wind', window.innerWidth >= 640);
    }
    setAccessToken();
    const allPoints = tracks.flat();
    const barHeight = header?.offsetHeight ?? 0;
    const panelHeight = inline ? 0 : panel.offsetHeight;
    map = new mapboxgl.Map({
      container: mapEl,
      style: mapStyle(),
      ...(allPoints.length
        ? {
            bounds: pointBounds(allPoints),
            // Clear of the bars, and of the wind rose when it starts out open.
            fitBoundsOptions: {
              padding: {
                top: barHeight + (inline ? 24 : 20),
                bottom: panelHeight + 24,
                left: windBox && !windBox.hidden ? windBox.offsetWidth + 24 : 30,
                right: 50,
              },
              maxZoom: 16,
            },
          }
        : { center: [-156.33, 20.8], zoom: 9 }),
      attributionControl: false,
      pitchWithRotate: false,
      // Inline on a phone, one finger scrolls the page and two move the
      // map, so the map doesn't trap you halfway down the page.
      cooperativeGestures: inline && coarsePointer(),
    });
    root.glMap = map; // for the run page's Pins editor and waves
    map.dwpRoot = root; // where the Pins editor's dwp-hide-annotations goes
    map.addControl(new mapboxgl.AttributionControl({ compact: true }), 'bottom-left');
    if (inline && expandHref) map.addControl(new ExpandControl(expandHref), 'top-left');
    map.addControl(new mapboxgl.NavigationControl({ showZoom: inline && !coarsePointer(), visualizePitch: false }), 'top-right');

    // Each layer's apply runs once at once, and again from the menu; the
    // map's own layers may not be there yet (whenStyleReady sets them).
    const shown = {};
    const visible = (id, on) => map.getLayer(id) && map.setLayoutProperty(id, 'visibility', on ? 'visible' : 'none');
    let buoyEl = null;
    const layers = [
      callouts.length && { key: 'callouts', title: 'Callouts', on: true, apply: on => root.classList.toggle('dwp-hide-annotations', !on) },
      fastest.length && { key: 'fastest', title: 'Best km', on: true, apply: on => fastest.forEach((_, i) => visible(`fastest${i}`, (shown.fastest = on))) },
      windBox && { key: 'wind', title: 'Wind', on: window.innerWidth >= 640, apply: on => (windBox.hidden = !on) },
      buoy?.summary?.primary && {
        key: 'buoy',
        title: 'Buoy swell',
        on: true,
        apply: on => buoyEl && (buoyEl.style.display = (shown.buoy = on) ? '' : 'none'),
      },
      // Off until picked, as on the phones: the line follows every move.
      single && !approximate[0] && {
        key: 'nearest-land',
        title: 'Nearest land',
        on: false,
        apply: on => ['nearest-land', 'nearest-land-point'].forEach(id => visible(id, (shown.nearestLand = on))),
      },
      trimmed && { key: 'trimmed', title: 'Trimmed parts', on: true, apply: on => visible('trimmed', (shown.trimmed = on)) },
      courseLines.length && {
        key: 'course',
        title: 'Course lines',
        on: true,
        apply: on => ['course-lines', 'course-labels'].forEach(id => visible(id, (shown.course = on))),
      },
      ...(currents?.layers ?? []),
    ].filter(Boolean);
    if (layers.length) map.addControl(new LayersControl(layers), 'top-right');
    if (single && trim) map.addControl(new TrimControl(trim, metas[0], fmt.seconds), 'top-right');

    whenStyleReady(map, () => {
      const features = tracks.flatMap((points, i) => trackFeatures(points, colorizers[i], approximate[i] ? { dashed: true } : {}));
      // Several runs' colorizers change color every few points, so no
      // simplification, or the short lines between changes go missing.
      addTrackLayers(map, { type: 'FeatureCollection', features }, tracks.flatMap(endFeatures), { tolerance: single ? 0.2 : 0 });
      // What the trim cut off, faint, from the start and finish dots out.
      if (trimmed) {
        const ll = p => [p[2], p[1]];
        const first = tracks[0][0];
        const last = tracks[0].at(-1);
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
      fastest.forEach(({ startReading: a, endReading: b }, i) => {
        map.addSource(`fastest${i}`, { type: 'geojson', data: lineFeature([a.lon, a.lat], [b.lon, b.lat]) });
        map.addLayer({
          id: `fastest${i}`,
          type: 'line',
          source: `fastest${i}`,
          layout: { visibility: shown.fastest === false ? 'none' : 'visible' },
          paint: { 'line-color': '#f0f', 'line-width': 3, 'line-opacity': 0.85, 'line-dasharray': [1.5, 1.5] },
        });
      });
      if (single) {
        map.addSource('nearest-land', { type: 'geojson', data: emptyCollection });
        map.addLayer({
          id: 'nearest-land',
          type: 'line',
          source: 'nearest-land',
          layout: { visibility: shown.nearestLand ? 'visible' : 'none' },
          paint: { 'line-color': '#ff6b6b', 'line-width': 2, 'line-opacity': 0.85, 'line-dasharray': [2, 2] },
        });
        map.addLayer({
          id: 'nearest-land-point',
          type: 'circle',
          source: 'nearest-land',
          layout: { visibility: shown.nearestLand ? 'visible' : 'none' },
          filter: ['==', ['geometry-type'], 'Point'],
          paint: { 'circle-radius': 4, 'circle-color': '#ff6b6b', 'circle-stroke-color': '#fff', 'circle-stroke-width': 1 },
        });
      }
      map.addSource('trail', { type: 'geojson', data: emptyCollection });
      map.addLayer({
        id: 'trail',
        type: 'line',
        source: 'trail',
        layout: { 'line-cap': 'round' },
        paint: { 'line-color': ['get', 'color'], 'line-width': 5, 'line-opacity': ['get', 'o'] },
      });
      map.addSource('gap', { type: 'geojson', data: emptyCollection });
      map.addLayer({ id: 'gap', type: 'line', source: 'gap', paint: { 'line-color': '#fff', 'line-width': 2.5, 'line-dasharray': [2, 2] } });
      map.addSource('cursor', { type: 'geojson', data: emptyCollection });
      map.addLayer({
        id: 'cursor',
        type: 'circle',
        source: 'cursor',
        paint: {
          'circle-radius': 8,
          'circle-color': ['get', 'color'],
          'circle-stroke-color': single ? '#111' : '#fff',
          'circle-stroke-width': 3,
        },
      });
      select(currentAt, { keepInfo: true });
      // Callouts often stack up (the fastest km starts near the top
      // speed), so a tap explains every callout whose badge overlaps the
      // tapped one.
      const say = c => `${c.icon} ${c.text}${c.detail ? `\n${c.detail}` : ''}`;
      callouts.forEach(c => {
        const run = single ? 0 : c.run;
        const points = tracks[run] ?? [];
        const i = points.findIndex(d => d.lat === c.lat && d.lon === c.lon);
        calloutMarker(c, c.color ?? (single ? null : colors[run]), () => {
          if (i >= 0) select(points[i].elapsed, { keepInfo: true });
          const p = map.project([+c.lon, +c.lat]);
          const near = callouts.filter(o => {
            const q = map.project([+o.lon, +o.lat]);
            return (q.x - p.x) ** 2 + (q.y - p.y) ** 2 < 32 * 32;
          });
          showInfo([...new Set(near.map(say))].join('\n'), [+c.lon, +c.lat], { above: 40, below: 6 });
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

    // Tap (or click) near a track to pick the closest point, within a
    // finger's width; with a mouse, pointing at the track picks it too.
    const onMarker = event => event.originalEvent.target.closest?.('.track-callout, .track-buoy');
    map.on('click', event => {
      if (onMarker(event)) return;
      info.remove();
      const radius = event.originalEvent.pointerType === 'mouse' ? 12 : 30;
      const d = nearest(event.point.x, event.point.y, radius);
      if (d) select(d.elapsed);
    });
    let frame = null;
    map.on('mousemove', event => {
      if (frame || map.isMoving() || event.originalEvent.buttons) return;
      frame = requestAnimationFrame(() => {
        frame = null;
        const d = nearest(event.point.x, event.point.y, 10);
        if (d && d.elapsed !== currentAt) select(d.elapsed, { keepInfo: true });
      });
    });

    observe(mapEl, () => map.resize());
    // Keep the map's pieces clear of the bars, whatever their heights.
    observe(panel, () => root.style.setProperty('--track-panel-height', `${inline ? 0 : panel.offsetHeight}px`));
    if (header) observe(header, () => root.style.setProperty('--track-bar-height', `${header.offsetHeight}px`));

    let cleaned = false;
    const cleanup = () => {
      if (cleaned) return;
      cleaned = true;
      resizers.forEach(ro => ro.disconnect());
      chart?.destroy();
      map.remove();
    };
    invalidation?.then(cleanup);
    // Inline maps come and go with the page's cells (Framework's resize()
    // among them); let go of the WebGL context when one leaves the page.
    const gone = new MutationObserver(() => {
      if (root.isConnected) return;
      gone.disconnect();
      cleanup();
    });
    gone.observe(document.body, { childList: true, subtree: true });
  }
  (function whenAttached() {
    if (root.isConnected) init();
    else requestAnimationFrame(whenAttached);
  })();

  select(0);
  return root;
}

// The viewer's look, the same in both sizes; once per page.
let style = null;
function addStyle() {
  style ??= document.head.appendChild(
    Object.assign(document.createElement('style'), {
      textContent: `
  .track-app { color: #fff; background: #111; font: 14px/1.3 var(--sans-serif, sans-serif); }
  .track-full { position: fixed; inset: 0; }
  .track-inline { position: relative; border-radius: 6px; overflow: hidden; }
  .track-full .track-stage { position: absolute; inset: 0; }
  .track-inline .track-stage { position: relative; height: 360px; }
  .track-map { position: absolute; inset: 0; }
  .track-bar, .track-full .track-panel {
    position: absolute;
    left: 0;
    right: 0;
    background: rgba(17, 17, 17, 0.78);
    backdrop-filter: blur(6px);
    -webkit-backdrop-filter: blur(6px);
  }
  .track-bar {
    top: 0;
    display: flex;
    align-items: center;
    gap: 0.5em;
    padding: max(env(safe-area-inset-top), 8px) 56px 8px 8px;
  }
  .track-app a.track-back, .track-app a.track-back:visited {
    color: #fff;
    text-decoration: none;
    font-size: 30px;
    line-height: 1;
    padding: 0 10px 4px;
  }
  .track-title { min-width: 0; display: flex; flex-direction: column; gap: 2px; }
  .track-route { font-weight: 600; font-size: 15px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .track-sub { color: #bbb; font-size: 12px; font-weight: 400; }
  .track-route .track-sub { margin-left: 0.4em; }
  .track-full .track-panel { bottom: 0; padding: 8px 12px max(env(safe-area-inset-bottom), 10px); }
  .track-inline .track-panel { padding: 8px 10px 10px; }
  .track-readout {
    display: flex;
    justify-content: space-between;
    /* The wind (dwp #115) is a fifth number; wrap it rather than overflow. */
    flex-wrap: wrap;
    gap: 0.4em 0.75em;
    font-variant-numeric: tabular-nums;
    margin-bottom: 6px;
  }
  .track-readout b { font-size: 17px; }
  .track-readout-wind { opacity: 0.9; white-space: nowrap; }
  .track-readout-compare { flex-direction: column; flex-wrap: nowrap; gap: 2px; }
  .track-readout-compare b { font-size: 15px; }
  .track-gaps { font-size: 13px; }
  .track-gap { white-space: nowrap; opacity: .8; cursor: pointer; text-decoration: underline dotted; text-underline-offset: 3px; }
  .track-gap.active { opacity: 1; font-weight: 600; text-decoration-style: solid; }
  .track-strip { touch-action: none; cursor: ew-resize; height: 64px; }
  .track-strip svg { display: block; }
  .track-scrub { display: flex; align-items: stretch; gap: 6px; }
  .track-scrub .track-strip { flex: 1; min-width: 0; }
  .track-step {
    width: 40px;
    padding: 0;
    border: 1px solid rgba(255, 255, 255, 0.3);
    border-radius: 8px;
    background: rgba(255, 255, 255, 0.08);
    color: #fff;
    font-size: 28px;
    line-height: 1;
    cursor: pointer;
    touch-action: none;
    user-select: none;
    -webkit-user-select: none;
  }
  .track-step:active { background: rgba(255, 255, 255, 0.3); }
  .track-note { color: #bbb; font-size: 13px; padding: 4px 0; }
  .track-details { color: #bbb; font-size: 12px; margin: -2px 0 6px; font-variant-numeric: tabular-nums; }
  .track-info .mapboxgl-popup-content {
    color: #111;
    font-size: 13px;
    line-height: 1.4;
    padding: 6px 10px;
    border-radius: 6px;
    white-space: pre-line;
  }
  .track-callout {
    width: 30px;
    height: 30px;
    margin-bottom: 7px;
    padding: 0;
    border: 1.5px solid var(--c, #333);
    border-radius: 50%;
    background: #fff;
    font-size: 16px;
    line-height: 1;
    cursor: pointer;
    box-shadow: 0 1px 3px rgba(0, 0, 0, 0.5);
  }
  .track-callout[style*="--c"] { border-width: 3px; }
  /* The tail pointing at the spot. */
  .track-callout::after {
    content: "";
    position: absolute;
    left: 50%;
    bottom: -8px;
    transform: translateX(-50%);
    border: 4px solid transparent;
    border-top: 5px solid var(--c, #333);
  }
  .dwp-hide-annotations .track-callout { display: none !important; }
  .track-buoy { padding: 0; border: 0; background: none; cursor: pointer; pointer-events: none; }
  .track-buoy svg { display: block; overflow: visible; }
  .track-buoy svg > * { pointer-events: visiblePainted; }
  .track-wind-area {
    position: absolute;
    left: 8px;
    top: calc(var(--track-bar-height, 0px) + 8px);
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 6px;
  }
  .track-wind { background: rgba(17, 17, 17, 0.6); border-radius: 8px; padding: 4px; display: flex; flex-direction: column; gap: 4px; }
  .track-wind[hidden] { display: none; }
  .track-wind svg { display: block; }
  .track-app a.track-expand { display: flex; align-items: center; justify-content: center; width: 29px; height: 29px;
    color: #333; font-size: 18px; text-decoration: none; }
  /* Keep Mapbox's controls clear of the bars. */
  .track-app .mapboxgl-ctrl-top-right, .track-app .mapboxgl-ctrl-top-left { top: var(--track-bar-height, 0px); }
  .track-app .mapboxgl-ctrl-bottom-left { bottom: calc(var(--track-panel-height, 0px) - 6px); }
  .track-inline .mapboxgl-ctrl-bottom-left { bottom: 0; }
`,
    })
  );
}
