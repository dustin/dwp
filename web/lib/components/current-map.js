// Ocean current on the full-screen run map (dwp #257): two layers in its
// layers menu, both off until turned on, and loaded only then.
//  - "Current": arrows along the track every few minutes, pointing where
//    the water was moving, as long as it was fast, green with the run, red
//    against it, gray when slack (current.csv's u_kn/v_kn and along_kn).
//  - "Model current": the model's own points around the run (each ~4 km
//    apart, current_grid.csv), at the 3-hourly step nearest the picked
//    moment.
// The readout then says the picked minute's current.

import * as d3 from "npm:d3";
import { colorOf, labelOf, kn } from "./current.js";

const ARROW = "current-arrow";
const EVERY_MIN = 5;
const STEP_MS = 3 * 3600 * 1000;
// 1 kn is a 48 px arrow (the image's height at icon-size 1).
const SIZE = ["max", 0.3, ["min", 1.6, ["get", "kn"]]];

// Degrees clockwise from north the water is moving toward.
export const towardDeg = (u, v) =>
  ((Math.atan2(u, v) * 180) / Math.PI + 360) % 360;

// An arrow pointing up, as an SDF so each layer colors it.
function arrowImage() {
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
          color: colorOf(m.along_kn),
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

const arrowLayout = (on) => ({
  visibility: on ? "visible" : "none",
  "icon-image": ARROW,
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

  const ensureImage = (m) =>
    m.hasImage(ARROW) || m.addImage(ARROW, arrowImage(), { sdf: true });

  let trackAdded = null;
  async function trackOn(on) {
    showTrack = on;
    if (on) {
      trackAdded ??= (async () => {
        minutes = await load.minutes();
        byMinute = new Map(minutes.map((m) => [Math.floor(+m.ts / 60000), m]));
        await ready();
        const m = map();
        ensureImage(m);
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
            layout: arrowLayout(false),
            paint: {
              "icon-color": ["get", "color"],
              "icon-halo-color": "#fff",
              "icon-halo-width": 1.5,
            },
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
    onLoaded();
  }

  function gridFilter() {
    if (!steps.length) return ["==", ["get", "t"], -1];
    const t = +pickedTs;
    const best = steps.reduce((a, b) =>
      Math.abs(b - t) < Math.abs(a - t) ? b : a,
    );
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
        ensureImage(m);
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
            layout: arrowLayout(false),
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
  }

  return {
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
      if (map()?.getLayer("current-grid"))
        map().setFilter("current-grid", gridFilter());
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
            ? "Current slack"
            : `Current ${label === "with" ? "with" : "against"} ${kn(m.along_kn)}`,
        color: colorOf(m.along_kn),
        title: `${deg == null ? "" : `Water moving toward ${deg}°, `}${kn(m.cross_kn)} across the run${m.hind ? "" : " (forecast)"}`,
      };
    },
  };
}
