import * as d3 from 'npm:d3';
import { fetchCSV } from './net.js';
import { html } from 'npm:htl';
import { FileAttachment } from 'observablehq:stdlib';
import { HEATMAP_SPOTS, regionSlug, baseMap, overlay, addLabels } from './trail-heatmap.js';

// Downwind replay: every hub rider's runs in a region, all started at the
// same moment and played sped up on one clock, so a slow run is still out
// after the fast ones finish. A median run plays in `secsPerRun` seconds.
// Each run is a bright head with a short fading tail, redrawn whole every
// frame so nothing lingers. publish's replay table (db/dwp_publish.py)
// makes replay/region=<slug>/data.csv: run, rider, start (first row of a
// run only), t (s from the run's start), dx, dy (1e-5 degrees from the
// point before; the first point is absolute).
const DATAHOST = 'd2qwe1xndvncw9.cloudfront.net';
// Riders' colors as on the live map (live-map.js), by place in the riders list.
const COLORS = ['#3b82f6', '#e8743b', '#22c55e', '#a855f7', '#eab308', '#ec4899', '#14b8a6', '#f43f5e'];
const ICE = '#9fd8ff';
// Tail: the last TAIL seconds of playback, in BANDS steps of fading alpha.
const TAIL = 1.5, BANDS = 10, MIN_PX = 3;

let islandsP = null;
const islands = () => (islandsP ??= FileAttachment('../data/islands.json').json());

// {runs: [{rider, start, t, x, y, v}], ...the spot, islands}; runs is []
// until publish has made the file.
export async function fetchReplay(spot) {
  const s = HEATMAP_SPOTS[spot];
  const [rows, isl] = await Promise.all([
    fetchCSV(`https://${DATAHOST}/replay/region%3D${regionSlug(s.region)}/data.csv`, d3.autoType).catch(() => []),
    islands(),
  ]);
  const runs = [];
  for (const g of d3.groups(rows, d => d.run).map(([, g]) => g)) {
    const n = g.length;
    if (n < 2) continue;
    const t = new Float64Array(n), x = new Float64Array(n), y = new Float64Array(n), v = new Float32Array(n);
    let a = 0, b = 0;
    g.forEach((d, i) => { a += d.dx; b += d.dy; t[i] = d.t; x[i] = a / 1e5; y[i] = b / 1e5; });
    // m/s to the next point
    for (let i = 0; i < n - 1; i++) {
      const dx = (x[i + 1] - x[i]) * 111320 * Math.cos(y[i] * Math.PI / 180), dy = (y[i + 1] - y[i]) * 110540;
      v[i] = Math.hypot(dx, dy) / ((t[i + 1] - t[i]) || 1);
    }
    runs.push({ rider: g[0].rider, start: new Date(g[0].start * 1000), t, x, y, v, i: 0 });
  }
  return { ...s, runs, islands: isl };
}

// Speed in 8 steps from 6 kn (blue) to 18 kn (red): a few colors, so the
// tails batch into a few strokes; one per run made the frames crawl.
const SPEED_STEPS = d3.range(8).map(i => `hsl(${200 - 190 * i / 7}, 95%, 60%)`);
const speedColor = v => SPEED_STEPS[Math.round(7 * Math.max(0, Math.min(1, (v * 1.944 - 6) / 12)))];
const clock = s => { const m = Math.floor(s / 60); return `${Math.floor(m / 60)}:${String(m % 60).padStart(2, '0')}`; };

function pills(options, value, onPick) {
  const row = html`<div class="replay-pills">${options.map(([v, label]) =>
    html`<button type="button" aria-pressed=${String(v === value)} onclick=${e => {
      for (const b of row.children) b.setAttribute('aria-pressed', b === e.currentTarget);
      onPick(v);
    }}>${label}</button>`)}</div>`;
  return row;
}

// The card: controls and the animated map. resize is Framework's; order is
// the riders list (oldest first) for colors; names is {rider: name} from it,
// and a rider without one is shown by their username as it is (dwp #213).
export function replayCard(data, { resize, maxHeight, order = [], names = {} } = {}) {
  const runs = data.runs;
  const durs = runs.map(r => r.t[r.t.length - 1]).sort(d3.ascending);
  const median = d3.quantileSorted(durs, 0.5), longest = durs[durs.length - 1];
  const byRider = d3.sort(d3.rollups(runs, v => v.length, r => r.rider), ([, n]) => -n);
  const colorOf = rider => { const i = order.indexOf(rider); return COLORS[(i >= 0 ? i : byRider.findIndex(([r]) => r === rider)) % COLORS.length]; };
  const st = { simT: 0, playing: true, secsPerRun: 10, mode: 'ice', hidden: new Set(), last: null, doneAt: null, target: null, raf: null };
  const color = (r, v) => st.mode === 'rider' ? colorOf(r.rider) : st.mode === 'speed' ? speedColor(v) : ICE;

  // Fixed widths and tabular digits, so the controls beside them don't
  // shift as the counts change.
  const timeEl = html`<span class="replay-time">0:00</span>`;
  const outEl = html`<span class="muted replay-out" style="min-width: ${String(runs.length).length * 2 + 20}ch"></span>`;
  const playBtn = html`<button type="button" onclick=${() => { st.playing = !st.playing; playBtn.textContent = st.playing ? 'Pause' : 'Play'; st.last = null; }}>Pause</button>`;
  const restart = () => { st.simT = 0; st.doneAt = null; for (const r of runs) r.i = 0; };

  // position of r at t: [lon, lat, m/s], or null once it has finished
  function at(r, t) {
    const T = r.t;
    if (t >= T[T.length - 1]) return null;
    if (t < T[r.i]) r.i = 0;
    while (r.i < T.length - 2 && T[r.i + 1] <= t) r.i++;
    const i = r.i, f = (t - T[i]) / ((T[i + 1] - T[i]) || 1);
    return [r.x[i] + (r.x[i + 1] - r.x[i]) * f, r.y[i] + (r.y[i + 1] - r.y[i]) * f, r.v[i]];
  }

  function draw() {
    const g = st.target;
    if (!g) return;
    const { tctx, hctx, proj, W, H, dpr } = g;
    const span = TAIL * median / st.secsPerRun;
    tctx.setTransform(dpr, 0, 0, dpr, 0, 0); hctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    tctx.clearRect(0, 0, W, H); hctx.clearRect(0, 0, W, H);
    tctx.globalCompositeOperation = hctx.globalCompositeOperation = 'source-over';
    tctx.lineCap = 'butt'; tctx.lineJoin = 'bevel'; tctx.lineWidth = 1.6;
    const paths = new Map(), halos = new Map(), cores = new Path2D();
    let out = 0, shown = 0;
    for (const r of runs) {
      if (st.hidden.has(r.rider)) continue;
      shown++;
      const p = at(r, st.simT);
      if (!p) continue;
      out++;
      const q = proj(p[0], p[1]), c = color(r, p[2]);
      // back from the head, the tail in bands by age
      let prev = q, j = r.i;
      for (let b = 0; b < BANDS && j >= 0; b++) {
        const t0 = st.simT - span * (b + 1) / BANDS, key = `${c}|${b}`;
        let path = paths.get(key);
        if (!path) paths.set(key, path = new Path2D());
        path.moveTo(prev[0], prev[1]);
        // only points at least MIN_PX from the last one drawn: a tail can
        // hold a hundred points a few px apart, and stroking them all is
        // what makes the frames slow
        while (j >= 0 && r.t[j] > t0) {
          const pt = proj(r.x[j], r.y[j]);
          if (Math.abs(pt[0] - prev[0]) + Math.abs(pt[1] - prev[1]) >= MIN_PX) { path.lineTo(pt[0], pt[1]); prev = pt; }
          j--;
        }
      }
      let halo = halos.get(c);
      if (!halo) halos.set(c, halo = new Path2D());
      halo.moveTo(q[0] + 4, q[1]); halo.arc(q[0], q[1], 4, 0, 2 * Math.PI);
      cores.moveTo(q[0] + 1.4, q[1]); cores.arc(q[0], q[1], 1.4, 0, 2 * Math.PI);
    }
    // one fill or stroke per color: hundreds of separate calls a frame stutter
    hctx.globalAlpha = 0.15;
    for (const [c, halo] of halos) { hctx.fillStyle = c; hctx.fill(halo); }
    hctx.globalAlpha = 1; hctx.fillStyle = '#fff'; hctx.fill(cores);
    for (const [key, path] of paths) {
      const [c, b] = key.split('|');
      tctx.strokeStyle = c; tctx.globalAlpha = 0.45 * (1 - b / BANDS) ** 2 + 0.04; tctx.stroke(path);
    }
    timeEl.textContent = clock(st.simT);
    outEl.textContent = `${out} of ${shown} runs still out`;
    return out;
  }

  function frame(now) {
    st.raf = null;
    if (!st.target?.box.isConnected) return; // re-rendered or left the page: render() starts it again
    const dt = st.last == null ? 0 : Math.min(100, now - st.last);
    st.last = now;
    if (st.playing) {
      st.simT += dt / 1000 * median / st.secsPerRun;
      const out = draw();
      if (out === 0 && st.simT > 1) {
        st.doneAt ??= now;
        if (now - st.doneAt > 2500) restart();
      }
    }
    st.raf = requestAnimationFrame(frame);
  }

  function render(width) {
    const m = baseMap(data.view, data.islands, width, maxHeight);
    const dpr = window.devicePixelRatio || 1;
    const canvas = () => {
      const cv = document.createElement('canvas');
      cv.width = m.W * dpr; cv.height = m.H * dpr;
      Object.assign(cv.style, { position: 'absolute', inset: 0, width: `${m.W}px`, height: `${m.H}px` });
      m.box.append(cv);
      return cv.getContext('2d');
    };
    const tctx = canvas(), hctx = canvas();
    const svg = overlay(m.W, m.H).style('pointer-events', 'none');
    addLabels(svg, m.proj, data.labels);
    m.box.append(svg.node());
    // The view is a few km across, so Mercator is linear enough there:
    // an affine fit through two corners, much cheaper than d3's per point.
    const [[w, s], [e, n]] = data.view, [x0, y0] = m.proj([w, s]), [x1, y1] = m.proj([e, n]);
    const kx = (x1 - x0) / (e - w), ky = (y1 - y0) / (n - s);
    const proj = (lon, lat) => [x0 + (lon - w) * kx, y0 + (lat - s) * ky];
    st.target = { box: m.box, tctx, hctx, proj, W: m.W, H: m.H, dpr };
    st.last = null;
    // draw once now (paused, or before the first frame), then animate
    requestAnimationFrame(() => { draw(); st.raf ??= requestAnimationFrame(frame); });
    return m.box;
  }

  const riders = html`<div class="replay-pills">${byRider.map(([r, n]) =>
    html`<button type="button" aria-pressed="true" onclick=${e => {
      st.hidden.has(r) ? st.hidden.delete(r) : st.hidden.add(r);
      e.currentTarget.setAttribute('aria-pressed', !st.hidden.has(r));
      if (!st.playing) draw();
    }}><span class="replay-dot" style="background: ${colorOf(r)}"></span>${names[r] ?? r} ${n}</button>`)}</div>`;

  return html`<div class="card replay">
    <style>
      .replay-pills { display: flex; flex-wrap: wrap; gap: 0.4rem; }
      .replay-pills button, .replay-bar > button { font: inherit; font-size: 0.85rem; padding: 0.3rem 0.7rem; border-radius: 6px;
        border: 1px solid var(--theme-foreground-faint); background: none; color: inherit; cursor: pointer; }
      .replay-pills button[aria-pressed=true] { background: var(--theme-foreground-faintest); border-color: var(--theme-foreground-muted); }
      .replay-bar { display: flex; flex-wrap: wrap; gap: 0.75rem 1.25rem; align-items: center; margin-bottom: 0.6rem; }
      .replay-time { display: inline-block; min-width: 4ch; font: 600 1.2rem var(--monospace); margin-right: 0.4rem; }
      .replay-out { display: inline-block; font-variant-numeric: tabular-nums; white-space: nowrap; }
      .replay-dot { display: inline-block; width: 9px; height: 9px; border-radius: 50%; margin-right: 0.35rem; }
    </style>
    <div class="muted" style="font-size: 0.85rem; margin-bottom: 0.6rem;">${runs.length} runs, all started at once.
      A median run (${Math.round(median / 60)} min) plays in the time picked below; time runs the same for every run,
      so the longest (${clock(longest)}) takes ${(longest / median).toFixed(1)}× as long.</div>
    <div class="replay-bar">
      <span>${timeEl}${outEl}</span>
      ${playBtn}
      <button type="button" onclick=${() => { restart(); if (!st.playing) draw(); }}>Restart</button>
      ${pills([[5, '5 s'], [10, '10 s'], [20, '20 s']], 10, v => { st.secsPerRun = v; })}
      ${pills([['ice', 'Single'], ['rider', 'By rider'], ['speed', 'By speed']], 'ice', v => { st.mode = v; if (!st.playing) draw(); })}
    </div>
    ${resize(render)}
    <div style="margin-top: 0.6rem;">${riders}</div>
  </div>`;
}
