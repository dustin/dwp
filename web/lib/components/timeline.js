import * as Plot from 'npm:@observablehq/plot';
import * as d3 from 'npm:d3';
import * as fmt from './formatters.js';
import {FOIL_THRESHOLD_KPH} from './color.js';
import {fastestKm} from './fastest-km.js';
import {spanSpeed} from './speeds.js';

function regress(src, x, y) {
  return Plot.linearRegressionY(src, { x, y, stroke: '#808' });
}

function line(src, obj) {
  return Plot.line(src, { opacity: 0.2, curve: 'cardinal', ...obj });
}

export function tl(data, title, opts, xField, yField, lineOpts, dotOpts) {
  return width =>
    Plot.plot({
      title,
      width,
      ...opts,
      marks: [
        regress(data, xField, yField),
        line(data, { x: xField, y: yField, ...lineOpts }),
        Plot.dot(data, {
          x: xField,
          y: yField,
          r: d => (d.dry ? 10 : 5),
          opacity: d => (d.dry ? 0.8 : 0.2),
          symbol: d => (d.dry ? 'star' : 'circle'),
          href: d => `/run.html?id=${encodeURIComponent(d.id)}`,
          // A tip shows the title on hover; without it Plot adds an SVG
          // <title> to every dot, which bloats the DOM on long timelines.
          ...(dotOpts?.title ? { tip: true } : {}),
          ...dotOpts,
        }),
      ],
    });
}

function pace(speed) {
  return 60 / speed;
}

// Each kilometer of the run: its average speed and pace, distance over the
// time from where the last kilometer ended (the run's start, for the first)
// to this one's last reading, and its slowest and fastest readings.
// One split per unitM meters: a kilometer, or the viewer's distance unit
// (units.js) on the run and compare pages. avg_pace is minutes per split.
export function computeSplits(data, unitM = 1000) {
  // Approximate routes (no GPS track) have no speeds or heart rates to split.
  if (data[0]?.approximate) return [];
  const groups = d3.sort(d3.groups(data, d => Math.floor(d.distance / unitM)), ([s]) => s);
  return groups.map(([s, d], i) => {
    const speeds = d.map(d => d.speed);
    const from = i > 0 ? groups[i - 1][1].at(-1) : d[0];
    const to = d.at(-1);
    const avg = spanSpeed(to.distance - from.distance, to.tsi - from.tsi);
    return {
      split: s + 1,
      min_speed: d3.min(speeds),
      avg_speed: avg,
      max_speed: d3.max(speeds),
      avg_pace: avg ? pace(avg) * unitM / 1000 : null,
      max_hr: d3.max(d.map(d => d.hr)),
      min_hr: d3.min(d.map(d => d.hr)),
      avg_hr: d3.mean(d.map(d => d.hr)),
      data: d,
    };
  });
}

// Slow stretches shorter than this are bridged: a brief drop doesn't mean
// coming off the foil.
const BRIDGE_MS = 15000;

// Ups shorter than this are folded into the downs around them: a few
// seconds over the threshold is a pump that didn't take, not a segment
// worth a row. The stored stats still count them toward distance on foil
// (and, on a run with no longer up, Longest up); a paddle up needs 30 s.
const MIN_UP_MS = 15000;

// The run's up and down segments, by the same rule as the stored run stats
// (db/run-stats.sql's fast islands), so the segment table agrees with
// Longest up, paddle ups and distance on foil: points over
// FOIL_THRESHOLD_KPH are up; slow stretches under BRIDGE_MS between ups
// are bridged into them; ups shorter than MIN_UP_MS are folded into the
// downs around them; and synthesized points, which have no speed,
// are left out. Each segment is {start, end, onFoil, data}, start and end
// its first and last point's ts.
export function computeSegments(data) {
  const points = data.filter(d => !d.synthetic);
  // Raw islands: consecutive points on the same side of the threshold.
  const islands = [];
  for (const d of points) {
    const fast = d.speed != null && d.speed > FOIL_THRESHOLD_KPH;
    const last = islands[islands.length - 1];
    if (last && last.onFoil === fast) last.data.push(d);
    else islands.push({onFoil: fast, data: [d]});
  }
  // Bridge brief slow islands, then merge neighbours on the same side.
  const segments = [];
  // Only a slow stretch between two ups is bridged: one at either end of
  // the run has no up on its other side.
  for (const [i, island] of islands.entries()) {
    const span = +island.data[island.data.length - 1].ts - +island.data[0].ts;
    const between = i > 0 && i < islands.length - 1;
    const onFoil = island.onFoil || (between && span < BRIDGE_MS);
    const last = segments[segments.length - 1];
    if (last && last.onFoil === onFoil) last.data.push(...island.data);
    else segments.push({onFoil, data: [...island.data]});
  }
  // Fold brief ups into the downs around them.
  const kept = [];
  for (const seg of segments) {
    const span = +seg.data[seg.data.length - 1].ts - +seg.data[0].ts;
    const onFoil = seg.onFoil && span >= MIN_UP_MS;
    const last = kept[kept.length - 1];
    if (last && last.onFoil === onFoil) last.data.push(...seg.data);
    else kept.push({onFoil, data: [...seg.data]});
  }
  return kept.map(seg => ({
    start: seg.data[0].ts,
    end: seg.data[seg.data.length - 1].ts,
    onFoil: seg.onFoil,
    data: seg.data,
  }));
}

// The numbers a segment's row shows (dwp #85): what computeSegments
// returns, each segment carrying its own stats, so the table and the
// speed chart's tip read one definition rather than two that drift.
//
// Land distance and heart rate can be unknown on a point — a point past
// MAX_LAND_DIST is not looking at the right coastline (data.js), and a
// synth point has no HR. d3 skips the nulls, so a segment with none of a
// value reads undefined throughout; the table says so rather than printing
// NaN.
//
// As in computeSplits, speed_avg is distance over time (spanSpeed) and
// pace_avg is 60 over it, in decimal minutes. best_km is the time the
// stretch's fastest kilometer took, in decimal minutes; see fastest-km.js.
//
// Each row also carries `paddle` and `label` (dwp #132): a run's first
// segment is paddling out and its last, paddling in, which a bare "Down"
// doesn't say. A run that never foiled is the one segment and paddles
// nowhere, staying "Down" rather than being both at once.
export function segmentStats(segments) {
  const stats = segments.map(seg => {
    const speeds = seg.data.map(d => d.speed);
    const lands = seg.data.map(d => d.distance_to_land);
    const hrs = seg.data.map(d => d.hr);
    const [first, last] = d3.extent(seg.data, d => d.distance);
    const tsis = d3.extent(seg.data, d => d.tsi);
    const avgSpeed = spanSpeed(last - first, tsis[1] - tsis[0]);
    const maxSpeed = d3.max(speeds);
    const km = fastestKm(seg.data);
    return {
      ...seg,
      // Up on the foil, down off it.
      up: seg.onFoil,
      duration: seg.end - seg.start,
      distance: last - first,
      land_min: d3.min(lands),
      land_avg: d3.mean(lands),
      land_max: d3.max(lands),
      speed_avg: avgSpeed,
      speed_max: maxSpeed,
      pace_avg: avgSpeed ? pace(avgSpeed) : null,
      // Null when the segment never covers a kilometer: a 67 m paddle has
      // no best km to report.
      best_km: km ? km.duration / 60 : null,
      hr_min: d3.min(hrs),
      hr_avg: d3.mean(hrs),
      hr_max: d3.max(hrs)
    };
  });
  const sequence = stats.length > 1;
  return stats.map((s, i) => {
    const paddle = !s.up && sequence
      ? (i === 0 ? 'out' : i === stats.length - 1 ? 'in' : null)
      : null;
    return {
      ...s,
      paddle,
      label: paddle ? `Paddle ${paddle}` : s.up ? 'Up' : 'Down',
    };
  });
}

export function makeWindMarks(wind, wind2, idx, label, colors) {
  const color = colors[idx](d3.mean(wind, d => d.wavg));
  const altColor = colors[idx == 0 ? 1 : 0](d3.mean(wind2, d => d.wavg));
  return [
    Plot.areaY(wind, { x: 't', y: 'wgust', curve: 'basis', fill: color, fillOpacity: 0.1 }),
    Plot.areaY(wind, { x: 't', y: 'wlull', curve: 'basis', fill: color, fillOpacity: 0.1 }),
    Plot.lineY(wind, {
      x: 't',
      y: 'wgust',
      curve: 'basis',
      stroke: color,
      strokeWidth: 1.5,
      opacity: 0.3,
    }),
    Plot.lineY(wind, {
      x: 't',
      y: 'wlull',
      curve: 'basis',
      stroke: color,
      strokeWidth: 1.5,
      opacity: 0.3,
    }),
    Plot.lineY(wind, { x: 't', y: 'wavg', curve: 'basis', stroke: color, strokeWidth: 2.5 }),
    Plot.lineY(wind2, {
      x: 't',
      y: 'wavg',
      curve: 'basis',
      stroke: altColor,
      strokeWidth: 2.5,
      strokeDasharray: '4,4',
      opacity: 0.4,
    }),
    Plot.vector(wind, {
      x: 't',
      y: 'wavg',
      length: 30,
      rotate: d => d.wdir + 180,
      anchor: 'middle',
      stroke: color,
      strokeWidth: 2,
      opacity: 0.9,
    }),
    // tooltip
    Plot.tip(
      wind,
      Plot.pointer({
        x: 't',
        y: 'wavg',
        fontSize: 14,
        title: d =>
          `${label} • ${fmt.time(d.ts)}\n${fmt.windValue(d.wavg)} (avg), ${fmt.windValue(d.wgust)} (gust) @ ${Math.round(d.wdir)}°`,
      })
    ),
  ];
}

export function makeSwellMarks(swell, swell2, idx, label, colors) {
  const color = colors[idx](d3.mean(swell, d => d.wave_height));
  const altColor = colors[idx == 0 ? 1 : 0](d3.mean(swell2, d => d.wave_height));
  return [
    Plot.areaY(swell, { x: 't', y: 'wave_height', curve: 'basis', fill: color, fillOpacity: 0.1 }),
    Plot.lineY(swell, {
      x: 't',
      y: 'wave_height',
      curve: 'basis',
      stroke: color,
      strokeWidth: 1.5,
      opacity: 0.3,
    }),
    Plot.lineY(swell, {
      x: 't',
      y: 'wave_height',
      curve: 'basis',
      stroke: color,
      strokeWidth: 2.5,
    }),
    Plot.lineY(swell2, {
      x: 't',
      y: 'wave_height',
      curve: 'basis',
      stroke: altColor,
      strokeWidth: 2.5,
      strokeDasharray: '4,4',
      opacity: 0.4,
    }),
    Plot.vector(swell, {
      x: 't',
      y: 'wave_height',
      length: 30,
      rotate: d => d.wave_direction + 180,
      anchor: 'middle',
      stroke: color,
      strokeWidth: 2,
      opacity: 0.9,
    }),
    // tooltip
    Plot.tip(
      swell,
      Plot.pointer({
        x: 't',
        y: 'wave_height',
        fontSize: 14,
        title: d =>
          `${label} • ${fmt.time(d.ts)}\n${fmt.height(d.wave_height)} @ ${d.wave_period} secs - ${Math.round(d.wave_direction)}°`,
      })
    ),
  ];
}

// Per-run scatter colored by region (`color` is a Plot color scale spec),
// with a rolling median to show the trend instead of joining every run.
export function tlRegion(data, title, opts, xField, yField, color, dotOpts = {}) {
  const sorted = d3.sort(data.filter(d => d[yField] != null), d => d[xField]);
  return width =>
    Plot.plot({
      title,
      width,
      color,
      ...opts,
      marks: [
        Plot.dot(sorted, {
          x: xField,
          y: yField,
          fill: 'region',
          r: d => (d.dry ? 6 : 3),
          fillOpacity: d => (d.dry ? 0.9 : 0.45),
          symbol: d => (d.dry ? 'star' : 'circle'),
          href: d => `/run.html?id=${encodeURIComponent(d.id)}`,
          // A tip shows the title on hover; without it Plot adds an SVG
          // <title> to every dot, which bloats the DOM on long timelines.
          ...(dotOpts?.title ? { tip: true } : {}),
          ...dotOpts,
        }),
        Plot.lineY(sorted, Plot.windowY({ k: 25, reduce: 'median', anchor: 'middle' }, {
          x: xField,
          y: yField,
          stroke: 'var(--theme-foreground)',
          strokeOpacity: 0.45,
          strokeWidth: 1.5,
          curve: 'basis',
        })),
      ],
    });
}
