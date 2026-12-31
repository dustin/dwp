// Ocean current on the full-screen run map (dwp #257): two layers in its
// layers menu, both off until turned on, and loaded only then.
//  - "Current": arrows along the track every few minutes, pointing where
//    the water was moving, as long as it was fast, green with the run, red
//    against it, white when it's across the run or slack (current.csv's u_kn/v_kn and along_kn).
//  - "Model current": the model's own points around the run (each ~4 km
//    apart, current_grid.csv), at the 3-hourly step nearest the picked
//    moment.
// The readout then says the picked minute's current, and a legend says
// what the arrows mean.

import * as d3 from "npm:d3";
import { colorOf, labelOf, kn } from "./current.js";

const EVERY_MIN = 5;
// The arrows' fill: brighter than the page's with/against colors so they
// stand out on the satellite and on the speed-colored track, and each has
// a black outline.
const FILL = { with: "#2ee66b", against: "#ff4b3a", slack: "#ffffff" };
const IMAGES = {
  ...Object.fromEntries(Object.keys(FILL).map((k) => [k, `current-${k}`])),
  model: "current-model",
};
// 1 kn is a 72 px arrow; slack ones stay big enough to see.
// The model arrows as first built: 1 kn is 48 px.
const MODEL_SIZE = ["max", 0.3, ["min", 1.6, ["get", "kn"]]];
const SIZE = ["interpolate", ["linear"], ["get", "kn"], 0, 0.4, 1, 1, 2, 1.5];

// Degrees clockwise from north the water is moving toward.
export const towardDeg = (u, v) =>
  ((Math.atan2(u, v) * 180) / Math.PI + 360) % 360;

// An arrow pointing up, drawn at twice its size for sharp edges.
function arrowImage(fill) {
  const r = 2,
    w = 30 * r,
    h = 72 * r;
  const c = document.createElement("canvas");
  c.width = w;
  c.height = h;
  const g = c.getContext("2d");
  const x = w / 2;
  g.beginPath();
  g.moveTo(x, 3 * r);
  g.lineTo(w - 3 * r, 26 * r);
  g.lineTo(x + 5 * r, 22 * r);
  g.lineTo(x + 5 * r, h - 3 * r);
  g.lineTo(x - 5 * r, h - 3 * r);
  g.lineTo(x - 5 * r, 22 * r);
  g.lineTo(3 * r, 26 * r);
  g.closePath();
  g.lineJoin = "round";
  g.lineWidth = 5 * r;
  g.strokeStyle = "#000";
  g.stroke();
  g.fillStyle = fill;
  g.fill();
  return { width: w, height: h, data: g.getImageData(0, 0, w, h).data };
}

// The Model current layer keeps its first look (Dustin: "fine"): a slim
// arrow, as an SDF colored white with a dark halo.
function modelImage() {
  const w = 20,
    h = 48;
  const c = document.createElement("canvas");
  c.width = w;
  c.height = h;
  const g = c.getContext("2d");
  g.fillStyle = "#000";
  g.fillRect(w / 2 - 2, 12, 4, h - 14);
  g.beginPath();
  g.moveTo(w / 2, 0);
  g.lineTo(w - 1, 16);
  g.lineTo(1, 16);
  g.closePath();
  g.fill();
  return { width: w, height: h, data: g.getImageData(0, 0, w, h).data };
}

function ensureImages(m) {
  for (const [k, fill] of Object.entries(FILL))
    if (!m.hasImage(IMAGES[k]))
      m.addImage(IMAGES[k], arrowImage(fill), { pixelRatio: 2 });
  if (!m.hasImage(IMAGES.model))
    m.addImage(IMAGES.model, modelImage(), { sdf: true });
}

const pointAt = (d) => ({ type: "Point", coordinates: [d.lon, d.lat] });

// Each current minute takes the track point closest in time.
function trackFeatures(minutes, points) {
  const at = d3.bisector((d) => d.ts).center;
  return minutes
    .filter(
      (m) =>
        m.u_kn != null &&
        m.v_kn != null &&
        m.ts.getUTCMinutes() % EVERY_MIN === 0,
    )
    .map((m) => {
      const p = points[at(points, m.ts)];
      return {
        type: "Feature",
        properties: {
          kn: Math.hypot(m.u_kn, m.v_kn),
          deg: towardDeg(m.u_kn, m.v_kn),
          img: IMAGES[labelOf(m.along_kn)],
        },
        geometry: pointAt(p),
      };
    });
}

function gridFeatures(grid) {
  return grid
    .filter((g) => g.u_kn != null && g.v_kn != null)
    .map((g) => ({
      type: "Feature",
      properties: {
        kn: Math.hypot(g.u_kn, g.v_kn),
        deg: towardDeg(g.u_kn, g.v_kn),
        t: g.ts.getTime(),
      },
      geometry: pointAt(g),
    }));
}

const arrowLayout = (on, image) => ({
  visibility: on ? "visible" : "none",
  "icon-image": image,
  "icon-size": SIZE,
  "icon-rotate": ["get", "deg"],
  "icon-rotation-alignment": "map",
  "icon-allow-overlap": true,
  "icon-ignore-placement": true,
});

// The two layers' menu entries and the readout's current, for trackViewer.
// load is {minutes(), grid()}, each a promise of rows; points the track;
// map() gives the viewer's map once it's made (null before), and ready
// waits for its style; onLoaded redraws the readout.
export function currentLayers({ load, points, map, ready, onLoaded }) {
  let minutes = null;
  let byMinute = new Map();
  let steps = [];
  let showTrack = false;
  let showGrid = false;
  let pickedTs = points[0]?.ts;
  let gridStep = null;

  // What the arrows mean, at the map's bottom left while either layer is
  // on.
  const legend = document.createElement("div");
  legend.className = "track-current-legend";
  legend.hidden = true;
  Object.assign(legend.style, {
    position: "absolute",
    left: "10px",
    bottom: "calc(var(--track-panel-height, 140px) + 84px)",
    zIndex: 2,
    background: "rgba(17, 17, 17, 0.78)",
    color: "#eee",
    borderRadius: "8px",
    padding: "6px 9px",
    font: "12px/1.45 var(--sans-serif, sans-serif)",
    maxWidth: "min(300px, calc(100% - 80px))",
    pointerEvents: "none",
  });
  const swatch = (fill, hollow = false) =>
    `<svg width="10" height="16" viewBox="0 0 30 72" style="vertical-align: -3px; margin-right: 3px">` +
    `<path d="M15 3 L27 26 L20 22 L20 69 L10 69 L10 22 L3 26 Z" stroke="#000" stroke-width="5" stroke-linejoin="round" fill="${hollow ? "none" : fill}"/>` +
    (hollow
      ? `<path d="M15 3 L27 26 L20 22 L20 69 L10 69 L10 22 L3 26 Z" stroke="#fff" stroke-width="2.5" fill="none"/>`
      : "") +
    `</svg>`;
  const clock = (t) =>
    new Date(t).toLocaleTimeString("en-US", {
      timeZone: "Pacific/Honolulu",
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23",
    });
  function drawLegend() {
    legend.hidden = !showTrack && !showGrid;
    if (legend.hidden) return;
    legend.innerHTML = [
      `<b>Ocean current</b>: arrows point the way the water moved; longer is faster (a full-size arrow is 1 kn).`,
      showTrack &&
        `${swatch(FILL.with)}with you &nbsp;${swatch(FILL.against)}against you &nbsp;${swatch(FILL.slack)}across you, or slack (under 0.2 kn your way)`,
      showGrid &&
        `${swatch("#f2f4f7")}the model's points${gridStep == null ? "" : `, at ${clock(gridStep)}`}`,
    ]
      .filter(Boolean)
      .join("<br>");
  }

  let trackAdded = null;
  async function trackOn(on) {
    showTrack = on;
    if (on) {
      trackAdded ??= (async () => {
        minutes = await load.minutes();
        byMinute = new Map(minutes.map((m) => [Math.floor(+m.ts / 60000), m]));
        await ready();
        const m = map();
        ensureImages(m);
        m.addSource("current-track", {
          type: "geojson",
          data: {
            type: "FeatureCollection",
            features: trackFeatures(minutes, points),
          },
        });
        m.addLayer(
          {
            id: "current-track",
            type: "symbol",
            source: "current-track",
            layout: arrowLayout(false, ["get", "img"]),
          },
          m.getLayer("cursor") ? "cursor" : undefined,
        );
      })();
      await trackAdded;
    }
    map()?.getLayer("current-track") &&
      map().setLayoutProperty(
        "current-track",
        "visibility",
        showTrack ? "visible" : "none",
      );
    drawLegend();
    onLoaded();
  }

  function gridFilter() {
    if (!steps.length) return ["==", ["get", "t"], -1];
    const t = +pickedTs;
    const best = steps.reduce((a, b) =>
      Math.abs(b - t) < Math.abs(a - t) ? b : a,
    );
    gridStep = best;
    return ["==", ["get", "t"], best];
  }

  let gridAdded = null;
  async function gridOn(on) {
    showGrid = on;
    if (on) {
      gridAdded ??= (async () => {
        const grid = await load.grid();
        steps = [...new Set(grid.map((g) => +g.ts))].sort((a, b) => a - b);
        await ready();
        const m = map();
        ensureImages(m);
        m.addSource("current-grid", {
          type: "geojson",
          data: { type: "FeatureCollection", features: gridFeatures(grid) },
        });
        m.addLayer(
          {
            id: "current-grid",
            type: "symbol",
            source: "current-grid",
            filter: gridFilter(),
            layout: {
              ...arrowLayout(false, IMAGES.model),
              "icon-size": MODEL_SIZE,
            },
            paint: {
              "icon-color": "#f2f4f7",
              "icon-halo-color": "#111",
              "icon-halo-width": 1.5,
              "icon-opacity": 0.9,
            },
          },
          m.getLayer("current-track")
            ? "current-track"
            : m.getLayer("cursor")
              ? "cursor"
              : undefined,
        );
      })();
      await gridAdded;
    }
    map()?.getLayer("current-grid") &&
      map().setLayoutProperty(
        "current-grid",
        "visibility",
        showGrid ? "visible" : "none",
      );
    drawLegend();
  }

  return {
    legend,
    layers: [
      {
        key: "current",
        title: "Current",
        on: false,
        apply: (on) => {
          trackOn(on);
        },
      },
      {
        key: "current-model",
        title: "Model current",
        on: false,
        apply: (on) => {
          gridOn(on);
        },
      },
    ],
    // The picked moment moved: the model points follow its 3-hourly step.
    pick(ts) {
      pickedTs = ts;
      if (map()?.getLayer("current-grid")) {
        map().setFilter("current-grid", gridFilter());
        drawLegend();
      }
    },
    // The readout's current for the picked moment, while the Current layer
    // is on: {text, color, title} or null.
    at(ts) {
      if (!showTrack || !minutes) return null;
      const m = byMinute.get(Math.floor(+ts / 60000));
      if (!m) return null;
      const label = labelOf(m.along_kn);
      const deg =
        m.u_kn != null && m.v_kn != null
          ? Math.round(towardDeg(m.u_kn, m.v_kn))
          : null;
      return {
        text:
          label === "slack"
            ? m.cross_kn >= 0.2
              ? `Current across ${kn(m.cross_kn)}`
              : "Current slack"
            : `Current ${label === "with" ? "with" : "against"} ${kn(m.along_kn)}`,
        color: label === "slack" ? "#ddd" : colorOf(m.along_kn),
        title: `${deg == null ? "" : `Water moving toward ${deg}°, `}${kn(m.cross_kn)} across the run${m.hind ? "" : " (forecast)"}`,
      };
    },
  };
}
