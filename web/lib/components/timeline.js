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
export function computeSplits(data) {
  // Approximate routes (no GPS track) have no speeds or heart rates to split.
  if (data[0]?.approximate) return [];
  const groups = d3.sort(d3.groups(data, d => Math.floor(d.distance / 1000)), ([s]) => s);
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
      avg_pace: avg ? pace(avg) : null,
      max_hr: d3.max(d.map(d => d.hr)),
      min_hr: d3.min(d.map(d => d.hr)),
      avg_hr: d3.mean(d.map(d => d.hr)),
      data: d,
    };
  });
}

const MIN_DURATION_MS = 5000;

export function computeSegments(data) {
  return data.reduce(
    (acc, d, i) => {
      const { segments, pendingState } = acc;

      const currentSpeed = d.speed;
      const hasValidSpeed = currentSpeed != null;
      const speedIndicatesOnFoil = hasValidSpeed && currentSpeed >= FOIL_THRESHOLD_KPH;

      // Get current confirmed state
      let confirmedOnFoil = null;
      if (segments.length > 0) {
        confirmedOnFoil = segments[segments.length - 1].onFoil;
      }

      // Handle first point
      if (i === 0) {
        segments.push({
          start: d.ts,
          end: d.ts,
          onFoil: speedIndicatesOnFoil,
          data: [d],
        });
        return {
          segments,
          pendingState:
            speedIndicatesOnFoil !== null
              ? {
                  state: speedIndicatesOnFoil,
                  startTime: d.ts,
                }
              : null,
        };
      }

      // Check if speed indicates a different state than confirmed
      const stateChangeIndicated = speedIndicatesOnFoil !== confirmedOnFoil;

      if (!stateChangeIndicated) {
        // Speed agrees with current state - clear any pending change
        const currentSegment = segments[segments.length - 1];
        currentSegment.end = d.ts;
        currentSegment.data.push(d);

        return {
          segments,
          pendingState: null,
        };
      }

      // Speed indicates a state change
      if (!pendingState || pendingState.state !== speedIndicatesOnFoil) {
        // Start tracking this potential state change
        const currentSegment = segments[segments.length - 1];
        currentSegment.end = d.ts;
        currentSegment.data.push(d);

        return {
          segments,
          pendingState: {
            state: speedIndicatesOnFoil,
            startTime: d.ts,
          },
        };
      }

      // We have a pending state change - check if it's been long enough
      const durationMs = d.ts - pendingState.startTime;

      if (durationMs >= MIN_DURATION_MS) {
        // Confirmed state change - create new segment
        segments.push({
          start: d.ts,
          end: d.ts,
          onFoil: speedIndicatesOnFoil,
          data: [d],
        });

        return {
          segments,
          pendingState: null,
        };
      } else {
        // Still pending - continue current segment
        const currentSegment = segments[segments.length - 1];
        currentSegment.end = d.ts;
        currentSegment.data.push(d);

        return {
          segments,
          pendingState,
        };
      }
    },
    { segments: [], pendingState: null }
  ).segments;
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
          `${label} • ${fmt.time(d.ts)}\n${d.wavg.toFixed(1)} kn (avg), ${d.wgust.toFixed(1)} kn (gust) @ ${Math.round(d.wdir)}°`,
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
          `${label} • ${fmt.time(d.ts)}\n${d.wave_height.toFixed(1)} feet @ ${d.wave_period} secs - ${Math.round(d.wave_direction)}°`,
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
