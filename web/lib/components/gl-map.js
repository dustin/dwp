// The Mapbox GL pieces shared by the full-screen track viewer
// (track-viewer.js) and the run/compare/runs map (renderRun in map.js):
// the base style, the track drawn as speed-colored lines, start/end dots,
// and finding the track point nearest a tap or the mouse.

import * as d3 from 'npm:d3';
import mapboxgl from 'npm:mapbox-gl';
import { MAPBOX_TOKEN } from '../token.js';

export { mapboxgl };

// Mapbox imagery when the build has a token (CI writes src/token.js);
// plain OpenStreetMap raster tiles otherwise, so local builds still work.
export function mapStyle(mapboxStyle = 'satellite-streets-v12') {
  if (MAPBOX_TOKEN) return `mapbox://styles/mapbox/${mapboxStyle}`;
  return {
    version: 8,
    sources: {
      osm: {
        type: 'raster',
        tiles: ['https://tile.openstreetmap.org/{z}/{x}/{y}.png'],
        tileSize: 256,
        attribution: '© OpenStreetMap contributors',
      },
    },
    layers: [{ id: 'osm', type: 'raster', source: 'osm' }],
  };
}

export function setAccessToken() {
  mapboxgl.accessToken = MAPBOX_TOKEN || 'no-token';
}

export const pointFeature = (d, properties = {}) => ({
  type: 'Feature',
  properties,
  geometry: { type: 'Point', coordinates: [d.lon, d.lat] },
});

// A track as lines colored by `color(speed)`. Consecutive points of the
// same color share one line: thousands of two-point lines would be slow,
// and Mapbox drops lines shorter than its simplification tolerance when
// zoomed out, which leaves most of the track missing.
// Synthesized points (synth_points in db/schema.sql: part of a run that
// wasn't recorded, e.g. the end after the recording stopped) are drawn
// gray and dashed, like an approximate route.
const SYNTHETIC_COLOR = '#999';

export function trackFeatures(points, color, properties = {}) {
  const features = [];
  let current = null;
  d3.pairs(points).forEach(([a, b]) => {
    const c = b.synthetic ? SYNTHETIC_COLOR : color(b.speed);
    const dashed = b.synthetic || properties.dashed || false;
    if (current?.properties.color !== c || current.properties.dashed !== dashed) {
      current = {
        type: 'Feature',
        properties: { ...properties, color: c, dashed },
        geometry: { type: 'LineString', coordinates: [[a.lon, a.lat]] },
      };
      features.push(current);
    }
    current.geometry.coordinates.push([b.lon, b.lat]);
  });
  return features;
}

export const START_COLOR = '#22c55e';
export const END_COLOR = '#ef4444';

export function endFeatures(points) {
  if (!points.length) return [];
  return [
    pointFeature(points[0], { color: START_COLOR }),
    pointFeature(points[points.length - 1], { color: END_COLOR }),
  ];
}

// Adds the track (a FeatureCollection from trackFeatures, whose features
// may carry `dashed: true`), its casing and the start/end dots.
// `tolerance` is Mapbox's line simplification; lower it when colors change
// every few points (as with Compare's continuous colorizers), or the short
// lines between changes get simplified away and the track looks dashed.
export function addTrackLayers(map, tracks, ends, { tolerance = 0.2 } = {}) {
  map.addSource('track', { type: 'geojson', data: tracks, tolerance });
  const layout = { 'line-cap': 'round', 'line-join': 'round' };
  map.addLayer({
    id: 'track-casing',
    type: 'line',
    source: 'track',
    layout,
    paint: { 'line-color': '#000', 'line-opacity': 0.35, 'line-width': 7 },
  });
  map.addLayer({
    id: 'track',
    type: 'line',
    source: 'track',
    filter: ['!', ['boolean', ['get', 'dashed'], false]],
    layout,
    paint: { 'line-color': ['get', 'color'], 'line-width': 4 },
  });
  // Mapbox can't switch dash patterns per feature, so dashed lines
  // (approximate routes) get their own layer.
  map.addLayer({
    id: 'track-dashed',
    type: 'line',
    source: 'track',
    filter: ['boolean', ['get', 'dashed'], false],
    layout: { 'line-join': 'round' },
    paint: { 'line-color': ['get', 'color'], 'line-width': 4, 'line-dasharray': [1, 1.5] },
  });
  map.addSource('ends', { type: 'geojson', data: { type: 'FeatureCollection', features: ends } });
  map.addLayer({
    id: 'ends',
    type: 'circle',
    source: 'ends',
    paint: {
      'circle-radius': 6,
      'circle-color': ['get', 'color'],
      'circle-stroke-color': '#fff',
      'circle-stroke-width': 2,
    },
  });
}

// Runs `f` once the style is ready. 'load' would wait for every imagery
// tile (and never comes if one fails), so watch for the style instead.
export function whenStyleReady(map, f) {
  if (map.isStyleLoaded()) f();
  else map.once('style.load', f);
}

// Bounds covering every point, for Map's `bounds` option.
export function pointBounds(points) {
  const [lon0, lon1] = d3.extent(points, d => d.lon);
  const [lat0, lat1] = d3.extent(points, d => d.lat);
  return [
    [lon0, lat0],
    [lon1, lat1],
  ];
}

// Web Mercator in [0, 1] world units, so screen positions for every point
// can be recomputed with two multiply-adds per point (see nearestPoint).
const mercX = lon => lon / 360 + 0.5;
const mercY = lat => {
  const s = Math.sin((lat * Math.PI) / 180);
  return 0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI);
};

// The map's current view as a d3-zoom style transform ({k, x, y}) for
// 512px Web Mercator tiles: d3.geoMercator().scale(k / 2π).translate([x, y])
// lines up with the map. Only meaningful while the map is not rotated or
// pitched.
export function mapTransform(map) {
  const { lng, lat } = map.getCenter();
  const k = 512 * Math.pow(2, map.getZoom());
  const canvas = map.getContainer();
  return {
    k,
    x: canvas.clientWidth / 2 - k * (mercX(lng) - 0.5),
    y: canvas.clientHeight / 2 - k * (mercY(lat) - 0.5),
  };
}

// An index over one or more point lists for finding the point nearest a
// screen position. `pick(transform, x, y, radius)` returns
// {dataset, index, point} or null when nothing is within `radius` pixels.
export function pointIndex(datas) {
  const xs = [];
  const ys = [];
  const refs = [];
  datas.forEach((points, dataset) =>
    points.forEach((d, index) => {
      xs.push(mercX(d.lon) - 0.5);
      ys.push(mercY(d.lat) - 0.5);
      refs.push([dataset, index]);
    })
  );
  return {
    pick({ k, x, y }, px, py, radius) {
      let best = -1;
      let bestDist = radius * radius;
      for (let i = 0; i < xs.length; i++) {
        const dx = xs[i] * k + x - px;
        const dy = ys[i] * k + y - py;
        const dist = dx * dx + dy * dy;
        if (dist < bestDist) {
          bestDist = dist;
          best = i;
        }
      }
      if (best < 0) return null;
      const [dataset, index] = refs[best];
      return { dataset, index, point: datas[dataset][index] };
    },
  };
}

// A map button that shows or hides the annotations (the emoji callouts:
// top speed, milestones, ...) by toggling a class on `container`. The
// choice is remembered in this browser for every map.
const ANNOTATIONS_KEY = 'dwp-annotations';
let annotationsStyle = null;
export class AnnotationsControl {
  constructor(container) {
    this.container = container;
  }
  onAdd() {
    annotationsStyle ??= document.head.appendChild(
      Object.assign(document.createElement('style'), {
        textContent: '.dwp-hide-annotations .callouts, .dwp-hide-annotations .track-callout { display: none !important; }',
      })
    );
    let shown = true;
    try {
      shown = localStorage.getItem(ANNOTATIONS_KEY) !== 'hidden';
    } catch {}
    this.el = document.createElement('div');
    this.el.className = 'mapboxgl-ctrl mapboxgl-ctrl-group';
    const button = this.el.appendChild(document.createElement('button'));
    button.type = 'button';
    button.textContent = '💬';
    button.style.fontSize = '15px';
    const apply = () => {
      this.container.classList.toggle('dwp-hide-annotations', !shown);
      button.title = shown ? 'Hide annotations' : 'Show annotations';
      button.setAttribute('aria-label', button.title);
      button.setAttribute('aria-pressed', String(shown));
      button.style.opacity = shown ? 1 : 0.45;
    };
    button.addEventListener('click', () => {
      shown = !shown;
      try {
        localStorage.setItem(ANNOTATIONS_KEY, shown ? 'shown' : 'hidden');
      } catch {}
      apply();
    });
    apply();
    return this.el;
  }
  onRemove() {
    this.el.remove();
  }
}

// The run map's controls (dwp #142), as the phone apps have them: a layers
// button listing what's drawn over the track, each one on or off and
// remembered in this browser, and for a trimmed run a scissors button
// badged with the time cut, saying what was cut (view only: undoing it is
// in the apps). Both open a small panel beside the buttons.
let controlsStyle = null;
const LAYERS_ICON = `<svg width="18" height="18" viewBox="0 0 18 18" aria-hidden="true">${[13, 9.5, 6]
  .map(y => `<path d="M9 ${y - 3.2} L17 ${y} L9 ${y + 3.2} L1 ${y} Z" fill="#fff" stroke="#333" stroke-width="1.4" stroke-linejoin="round"/>`)
  .join('')}</svg>`;

function addControlsStyle() {
  controlsStyle ??= document.head.appendChild(
    Object.assign(document.createElement('style'), {
      textContent: `
        .dwp-map-panel { position: absolute; right: 44px; top: 0; z-index: 3; min-width: 190px; max-width: 280px;
          background: #1c1c1e; color: #eee; border-radius: 10px; padding: 6px 0; font: 13px var(--sans-serif, sans-serif);
          box-shadow: 0 6px 24px rgba(0, 0, 0, 0.5); text-align: left; }
        .dwp-map-panel[hidden] { display: none; }
        .dwp-map-panel label { display: flex; justify-content: space-between; align-items: center; gap: 12px;
          padding: 6px 12px; cursor: pointer; }
        .dwp-map-panel p { margin: 4px 12px; line-height: 1.4; max-width: none; }
        .dwp-map-panel .dwp-trim-title { font-weight: 700; font-size: 15px; color: #fff; }
        .dwp-map-panel .dwp-trim-note { color: #999; font-size: 12px; }
        .dwp-map-ctrl { position: relative; }
        .dwp-map-ctrl button { display: flex; align-items: center; justify-content: center; }
        .dwp-trim-badge { position: absolute; right: -7px; top: -6px; background: #f5a524; color: #000;
          font: 700 9px var(--sans-serif, sans-serif); border-radius: 7px; padding: 1px 4px; pointer-events: none; }
      `,
    })
  );
}

function panelControl(el, button, panel) {
  el.className = 'mapboxgl-ctrl mapboxgl-ctrl-group dwp-map-ctrl';
  el.append(button, panel);
  panel.hidden = true;
  button.addEventListener('click', () => {
    const open = panel.hidden;
    // One panel at a time.
    document.querySelectorAll('.dwp-map-panel').forEach(p => (p.hidden = true));
    panel.hidden = !open;
    button.setAttribute('aria-expanded', String(open));
  });
}

// layers: [{key, title, on (default), apply(on)}]. Callouts keep the
// annotations button's setting, so every map agrees.
export class LayersControl {
  constructor(layers) {
    this.layers = layers;
  }
  static stored(key, fallback) {
    try {
      const v = localStorage.getItem(key === 'callouts' ? ANNOTATIONS_KEY : `dwp-layer-${key}`);
      if (v == null) return fallback;
      return key === 'callouts' ? v !== 'hidden' : v === 'on';
    } catch {
      return fallback;
    }
  }
  static store(key, on) {
    try {
      if (key === 'callouts') localStorage.setItem(ANNOTATIONS_KEY, on ? 'shown' : 'hidden');
      else localStorage.setItem(`dwp-layer-${key}`, on ? 'on' : 'off');
    } catch {}
  }
  onAdd() {
    addControlsStyle();
    this.el = document.createElement('div');
    const button = document.createElement('button');
    button.type = 'button';
    button.title = 'Map layers';
    button.setAttribute('aria-label', 'Map layers');
    button.innerHTML = LAYERS_ICON;
    const panel = document.createElement('div');
    panel.className = 'dwp-map-panel';
    for (const l of this.layers) {
      const label = panel.appendChild(document.createElement('label'));
      label.append(l.title);
      const box = label.appendChild(document.createElement('input'));
      box.type = 'checkbox';
      box.checked = LayersControl.stored(l.key, l.on);
      box.addEventListener('change', () => {
        LayersControl.store(l.key, box.checked);
        l.apply(box.checked);
      });
      l.apply(box.checked);
    }
    panelControl(this.el, button, panel);
    return this.el;
  }
  onRemove() {
    this.el.remove();
  }
}

// trim: run.json's (db/app-json.mjs); duration formats seconds as m:ss.
export class TrimControl {
  constructor(trim, meta, duration) {
    this.trim = trim;
    this.meta = meta;
    this.duration = duration;
  }
  onAdd() {
    addControlsStyle();
    const { trim, meta, duration } = this;
    const seconds = trim.head.seconds + trim.tail.seconds;
    const km = (trim.head.distance + trim.tail.distance) / 1000;
    const trimmed = trim.head.points.length + trim.tail.points.length > 0;
    this.el = document.createElement('div');
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = '✂\uFE0E';
    button.style.fontSize = '16px';
    const label = trimmed ? `Trimmed ${duration(seconds)}` : 'Not trimmed';
    button.title = label;
    button.setAttribute('aria-label', label);
    const panel = document.createElement('div');
    panel.className = 'dwp-map-panel';
    const p = (text, cls) => Object.assign(panel.appendChild(document.createElement('p')), { textContent: text, className: cls ?? '' });
    p(trimmed ? `Trimmed ${duration(seconds)} · ${km.toFixed(2)} km` : 'Not trimmed', 'dwp-trim-title');
    const line = (end, cut, beach) =>
      cut.points.length && p(`${end}: ${duration(cut.seconds)} cut${trim.auto ? `, on land at ${beach} (automatic)` : ' (by hand)'}`);
    line('Start', trim.head, meta.start_beach);
    line('Finish', trim.tail, meta.end_beach);
    p(trimmed ? 'Stats, splits and segments leave the trimmed parts out.' : 'The whole run counts.');
    p('Trim it under Edit on the run page, or on the run in the phone app.', 'dwp-trim-note');
    panelControl(this.el, button, panel);
    if (trimmed) {
      const badge = this.el.appendChild(document.createElement('span'));
      badge.className = 'dwp-trim-badge';
      badge.textContent = duration(seconds);
    }
    return this.el;
  }
  onRemove() {
    this.el.remove();
  }
}
