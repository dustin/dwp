import * as d3 from 'npm:d3';
import * as fmt from './formatters.js';
import {FOIL_THRESHOLD_KPH} from './color.js';

// The track colors and the wind rose the run map (run-viewer.js) draws.
// No mapbox-gl here: wind-rose.js pages import this too.

// Approximate routes (runs with no GPS track; see approximateRoute in
// data.js) are drawn in gray: there's no speed to color them by.
export const APPROXIMATE_COLOR = '#999';

export function speedColor(speeds) {
  const colorScale = d3
    .scaleQuantile()
    .domain(speeds.filter(s => s > FOIL_THRESHOLD_KPH))
    .range(['#ff0', '#cf0', '#9f0', '#6f0', '#3f0', '#0f0']);

  return function (speed) {
    return speed > FOIL_THRESHOLD_KPH ? colorScale(speed) : '#900';
  };
}

// Wind rosefrom my wind data.
export function createWindRoseInset(
  d3,
  svg,
  readings,
  {
    x = 80,
    y = 80,
    radius = 70,
    innerHole = 20,
    nDirections = 16,
    speedBreaks = [0, 5, 10, 15, 20, 25, 30],
    speedAccessor = d => d.wavg ?? d.wgust,
    normalize = true,
    colors = { type: 'ordinal', scheme: d3.schemeTableau10 },
    title = `Wind Speed (${fmt.windLabel})`,
    fontSize = 18,
  } = {}
) {
  if (!readings || readings.length < 1) {
    return [];
  }
  const wrap360 = deg => ((deg % 360) + 360) % 360;
  const sectorSize = 360 / nDirections;
  const speedLabels = [];
  const binCenters = new Map();
  // Bins stay in knots (the wind-quality breaks); labels read in the viewer's unit.
  const binLabel = (lo, hi) => (hi == null ? `${fmt.windNum(lo)}+` : `${fmt.windNum(lo)}–${fmt.windNum(hi)}`);
  for (let i = 0; i < speedBreaks.length - 1; i++) {
    const lo = speedBreaks[i],
      hi = speedBreaks[i + 1];
    const lab = binLabel(lo, hi);
    speedLabels.push(lab);
    binCenters.set(lab, (lo + hi) / 2);
  }
  const last = speedBreaks.at(-1);
  speedLabels.push(binLabel(last));
  binCenters.set(binLabel(last), last);

  const binSpeed = v => {
    if (v == null || Number.isNaN(v)) return null;
    for (let i = 0; i < speedBreaks.length - 1; i++) {
      if (v >= speedBreaks[i] && v < speedBreaks[i + 1])
        return binLabel(speedBreaks[i], speedBreaks[i + 1]);
    }
    return binLabel(speedBreaks.at(-1));
  };

  // Tally sector/bin counts
  const key = (sector, label) => `${sector}|${label}`;
  const counts = new Map();
  const sectorTotals = new Array(nDirections).fill(0);

  for (const r of readings ?? []) {
    const wdir = r?.wdir;
    if (wdir == null || Number.isNaN(wdir)) continue;
    const s = speedAccessor(r);
    const sector = Math.floor(wrap360(wdir) / sectorSize);
    const lbl = binSpeed(s);
    if (!lbl) continue;
    counts.set(key(sector, lbl), (counts.get(key(sector, lbl)) ?? 0) + 1);
    sectorTotals[sector]++;
  }

  const total = sectorTotals.reduce((a, b) => a + b, 0);
  const rMaxRose = normalize ? 1 : Math.max(...sectorTotals, 1);
  const ticks = normalize
    ? [0.25, 0.5, 0.75, 1.0]
    : Array.from(
        new Set([rMaxRose / 4, rMaxRose / 2, (3 * rMaxRose) / 4, rMaxRose].map(v => Math.ceil(v)))
      ).filter(Boolean);

  // Build stacked rows
  const rows = [];
  for (let s = 0; s < nDirections; s++) {
    const toRad = deg => (deg * Math.PI) / 180;
    const half = sectorSize / 2;
    const t0 = toRad(s * sectorSize - half);
    const t1 = toRad((s + 1) * sectorSize - half);
    let acc = 0;
    for (const lbl of speedLabels) {
      const c = counts.get(key(s, lbl)) ?? 0;
      const yv = normalize ? c / (total || 1) : c;
      if (yv <= 0) continue;
      rows.push({ theta0: t0, theta1: t1, r0: acc, r1: acc + yv, label: lbl, sector: s });
      acc += yv;
    }
  }

  const rPx = d3
    .scaleLinear()
    .domain([0, rMaxRose])
    .range([0, Math.max(0, radius - innerHole)]);

  const g = svg
    .append('g')
    .attr('class', 'wind-rose-inset')
    .attr('role', 'group')
    .attr('aria-label', title)
    .attr('transform', `translate(${x},${y})`);

  g.append('g')
    .attr('class', 'rings')
    .selectAll('circle')
    .data(ticks)
    .join('circle')
    .attr('cx', 0)
    .attr('cy', 0)
    .attr('r', d => innerHole + rPx(d)) // offset
    .attr('fill', 'none')
    .attr('stroke', '#ccc')
    .attr('stroke-opacity', 0.15)
    .attr('stroke-width', 1);

  // Cardinal labels
  const outerR = innerHole + rPx(rMaxRose);
  const diagR = (outerR * 0.3) / Math.SQRT2; // shorter diagonals
  g.append('g')
    .attr('class', 'cardinal-cross')
    .selectAll('line')
    .data([
      { x1: -outerR, y1: 0, x2: outerR, y2: 0 }, // East–West
      { x1: 0, y1: -outerR, x2: 0, y2: outerR }, // North–South
      // Diagonals (NE–SW, NW–SE)
      { x1: -diagR, y1: -diagR, x2: diagR, y2: diagR },
      { x1: -diagR, y1: diagR, x2: diagR, y2: -diagR },
    ])
    .join('line')
    .attr('x1', d => d.x1)
    .attr('y1', d => d.y1)
    .attr('x2', d => d.x2)
    .attr('y2', d => d.y2)
    .attr('stroke', '#ccc')
    .attr('stroke-opacity', 0.2)
    .attr('stroke-width', 1)
    .attr('pointer-events', 'none');

  // Color scale for bins
  let color;
  let legendKind = 'ordinal';

  if (colors?.type === 'sequential') {
    legendKind = 'sequential';
    const dmin = colors.domain?.[0] ?? speedBreaks[0];
    const dmax = colors.domain?.[1] ?? last;
    const interp = colors.interpolator ?? d3.interpolateTurbo;
    const scale = d3.scaleSequential(interp).domain([dmin, dmax]);
    color = label => {
      const v = binCenters.get(label);
      return scale(v ?? dmin);
    };
  } else {
    // ordinal (default)
    const palette =
      colors?.scheme && Array.isArray(colors.scheme) ? colors.scheme : d3.schemeTableau10;
    const domain = speedLabels;
    const scale = d3.scaleOrdinal(
      domain,
      palette.length >= domain.length ? palette : d3.schemeTableau10
    );
    color = scale;
  }

  const arc = d3
    .arc()
    .innerRadius(d => innerHole + rPx(d.r0))
    .outerRadius(d => innerHole + rPx(d.r1))
    .startAngle(d => d.theta0)
    .endAngle(d => d.theta1);

  g.append('g')
    .attr('class', 'sectors')
    .selectAll('path')
    .data(rows)
    .join('path')
    .attr('d', arc)
    .attr('fill', d => color(d.label))
    .attr('stroke', 'white')
    .attr('stroke-width', 0.5);

  const toDeg = rad => (rad * 180) / Math.PI;
  const normDeg = d => ((d % 360) + 360) % 360;

  // 16-wind compass by default; pass nDirections to match your rose
  function compassLabel(deg, n = 16) {
    const names16 = [
      'N',
      'NNE',
      'NE',
      'ENE',
      'E',
      'ESE',
      'SE',
      'SSE',
      'S',
      'SSW',
      'SW',
      'WSW',
      'W',
      'WNW',
      'NW',
      'NNW',
    ];
    const names8 = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    const names4 = ['N', 'E', 'S', 'W'];
    const table = n === 16 ? names16 : n === 8 ? names8 : names4;
    const step = 360 / table.length;
    const idx = Math.round(normDeg(deg) / step) % table.length;
    return table[idx];
  }

  function makeLegend(
    selection,
    labels,
    { position = 'right', padFromRose = 14, maxWidth = 140 } = {}
  ) {
    selection.select('.legend').remove();

    const outerR = innerHole + rPx(rMaxRose);
    let lx = outerR + padFromRose,
      ly = -outerR;

    const legend = selection
      .append('g')
      .attr('class', 'legend')
      .attr('transform', `translate(${lx},${ly})`);

    legend
      .append('text')
      .attr('x', 0)
      .attr('y', 2)
      .attr('font-size', fontSize)
      .attr('font-weight', 'bold')
      .attr('fill', 'currentColor')
      .text(title);

    if (legendKind === 'sequential') {
      const width = 140,
        height = 10;
      const id = `legend-gradient-${Math.random().toString(36).slice(2)}`;

      const gradient = legend
        .append('defs')
        .append('linearGradient')
        .attr('id', id)
        .attr('x1', '0%')
        .attr('x2', '100%')
        .attr('y1', '0%')
        .attr('y2', '0%');
      const stops = d3.range(0, 1.0001, 1 / 11);
      stops.forEach(t => {
        gradient
          .append('stop')
          .attr('offset', `${t * 100}%`)
          .attr('stop-color', (colors.interpolator ?? d3.interpolateTurbo)(t));
      });

      legend
        .append('rect')
        .attr('width', width)
        .attr('height', height)
        .attr('fill', `url(#${id})`)
        .attr('stroke', '#999');

      // Axis with min/max tick labels
      const dmin = colors.domain?.[0] ?? speedBreaks[0];
      const dmax = colors.domain?.[1] ?? last;
      const scale = d3.scaleLinear().domain([dmin, dmax]).range([0, width]);
      const axis = d3.axisBottom(scale).ticks(4).tickSize(3).tickFormat(fmt.windNum);

      legend
        .append('g')
        .attr('transform', `translate(0,${height})`)
        .call(axis)
        .selectAll('text')
        .attr('font-size', fontSize);

      legend
        .append('text')
        .attr('x', 0)
        .attr('y', -4)
        .attr('font-size', fontSize)
        .attr('stroke', '#ccc')
        .attr('fill', 'white')
        .text(`Wind Speed (${fmt.windLabel})`);
    } else {
      const sw = 10,
        sh = 10,
        gap = 4,
        rowGap = 4;
      labels.forEach((lab, i) => {
        const g = legend
          .append('g')
          .attr('transform', `translate(0, ${fontSize * 0.9 + i * (Math.max(sh, fontSize) + rowGap)})`);
        g.append('rect')
          .attr('width', sw)
          .attr('height', sh)
          .attr('fill', color(lab))
          .attr('stroke', '#999');
        g.append('text')
          .attr('x', sw + gap)
          .attr('y', sh - 1)
          .attr('stroke', '#ccc')
          .attr('fill', 'white')
          .attr('font-size', fontSize)
          .text(lab);
      });
    }

    return { node: legend.node() };
  }

  g.style('pointer-events', 'all'); // allow events
  g.raise(); // put the inset above tiles/other layers

  const labelsForLegend = speedLabels.filter(lab => rows.some(r => r.label === lab));
  makeLegend(g, labelsForLegend, { position: 'right', padFromRose: 14 });
  const arcSel = g
    .append('g')
    .attr('class', 'sectors')
    .selectAll('path')
    .data(rows)
    .join('path')
    .attr('d', arc)
    .attr('fill', d => color(d.label))
    .attr('stroke', 'white')
    .attr('stroke-width', 0.5)
    .style('pointer-events', 'visiblePainted');

  const tooltip = d3
    .select('body')
    .append('div')
    .attr('class', 'windrose-tooltip')
    .style('position', 'absolute')
    .style('background', 'rgba(0,0,0,0.85)')
    .style('color', '#fff')
    .style('padding', '4px 8px')
    .style('border-radius', '4px')
    .style('font-size', '11px')
    .style('pointer-events', 'none')
    .style('opacity', 0)
    .style('z-index', 1000);

  const totalShare = d3.sum(rows, r => r.r1 - r.r0) || 1;

  arcSel
    .on('pointerenter', function (event, d) {
      const share = ((d.r1 - d.r0) / totalShare) * 100;

      const midDeg = normDeg(toDeg((d.theta0 + d.theta1) / 2));
      const dirTxt = compassLabel(midDeg, nDirections);

      tooltip
        .style('opacity', 1)
        .html(
          `<b>${d.label}</b><br>` +
            `${share.toFixed(1)}% of total<br>` +
            `Direction: ${dirTxt} (${midDeg.toFixed(0)}°)`
        );

      d3.select(this).attr('stroke', '#000').attr('stroke-width', 1.5);
    })
    .on('pointermove', function (event) {
      tooltip.style('left', event.pageX + 10 + 'px').style('top', event.pageY - 18 + 'px');
    })
    .on('pointerleave', function () {
      tooltip.style('opacity', 0);
      d3.select(this).attr('stroke', 'white').attr('stroke-width', 0.5);
    });
  function update({ x: nx = x, y: ny = y, radius: nr = radius } = {}) {
    let resized = false;
    if (nr !== radius) {
      radius = nr;
      rPx.range([0, Math.max(0, radius - innerHole)]);
      resized = true;
    }
    if (resized) {
      g.selectAll('.rings circle').attr('r', d => innerHole + rPx(d));
      const outerR = innerHole + rPx(rMaxRose);
      g.select('.cardinal-cross')
        .selectAll('line') // if you compute from outerR
        .attr('x1', d => /* recompute if needed */ d.x1)
        .attr('y1', d => /* ... */ d.y1)
        .attr('x2', d => /* ... */ d.x2)
        .attr('y2', d => /* ... */ d.y2);
      arcSel.attr('d', arc); // <-- just recompute path geometry
      g.select('.legend')?.remove();
      makeLegend(g, speedLabels, { position: 'right', padFromRose: 14 });
    }
    if (nx !== x || ny !== y) {
      x = nx;
      y = ny;
      g.attr('transform', `translate(${x},${y})`);
    }
  }

  return { node: g.node(), update, colorScale: color };
}
