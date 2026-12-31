import * as fmt from './formatters.js';

// The run's foil segments as a table (dwp #85), the same numbers the speed
// chart's tip used to hide behind a hover. Same idea as the splits table:
// desktop keeps the full table and phones get one compact row per segment
// instead. Both are rendered and CSS picks one at the breakpoint.
//
// The rows come from timeline.js's segmentStats.

const STYLE = `
.segments-narrow { display: none; }
@media (max-width: 640px) {
  .segments-responsive > .segments-wide { display: none; }
  .segments-responsive > .segments-narrow { display: block; }
}
/* Up is green and down is red (dwp #132), the reading the maps give the
   track; each theme gets a shade that reads on its own background. The
   color is the whole row's, and paddling out and in are neither, so they
   keep the page's own foreground. */
:root { --segment-up: #2e7d32; --segment-down: #c62828; }
@media (prefers-color-scheme: dark) {
  :root { --segment-up: #81c784; --segment-down: #e57373; }
}
.segment-up { color: var(--segment-up); }
.segment-down { color: var(--segment-down); }
.segment-row {
  padding: 0.45rem 0.2rem;
  border-top: solid 1px var(--theme-foreground-faintest);
  font-variant-numeric: tabular-nums;
}
.segment-row:first-child { border-top: none; }
.segment-top { display: flex; align-items: baseline; gap: 0.6rem; }
.segment-kind { font-weight: 600; min-width: 5.5rem; }
.segment-duration { font-weight: 600; }
.segment-distance { margin-left: auto; white-space: nowrap; }
.segment-detail {
  display: flex;
  justify-content: space-between;
  gap: 0.5rem;
  font-size: 0.8rem;
  opacity: 0.7;
}
.segment-detail span { white-space: nowrap; }
`;

// Which color a segment's row gets, or nothing when it is paddling out or
// in (dwp #132).
const rowKind = d => (d.paddle ? '' : d.up ? 'segment-up' : 'segment-down');

// d3 skips the nulls it is given and returns undefined when a segment has
// none of a value at all: no land distance past MAX_LAND_DIST (a run off
// Hood River, say), or no heart rate. Without this those cells print NaN.
const known = f => v => (v == null || Number.isNaN(v) ? '—' : f(v));

// A foil segment runs minutes to an hour or two, so a long one reads better
// as 1h 15m than as 75:03.
function duration(ms) {
  return ms >= 3600000 ? fmt.seconds(ms / 1000) : fmt.minutes(ms / 60000);
}

// The numbers worth a line on a phone, which has no room for the table.
function detailText(d) {
  const bits = [];
  if (d.land_avg != null) bits.push(`land ${fmt.distanceM(d.land_avg)}`);
  if (d.hr_avg != null) bits.push(`HR ${fmt.hr(d.hr_avg)}`);
  if (d.speed_avg != null) bits.push(fmt.pace(d.speed_avg));
  return bits.join(' · ');
}

function segmentRow(d, htl) {
  const detail = detailText(d);
  const kind = rowKind(d);
  return htl.html`<div class="segment-row${kind ? ` ${kind}` : ''}">
    <div class="segment-top">
      <span class="segment-kind">${d.label}</span>
      <span class="segment-duration">${duration(d.duration)}</span>
      <span class="segment-distance">${fmt.distanceM(d.distance)}</span>
    </div>
    ${detail ? htl.html`<div class="segment-detail"><span>${detail}</span></div>` : ''}
  </div>`;
}

export function segmentList(segments, htl) {
  return htl.html`<div class="segments-list">${segments.map(d => segmentRow(d, htl))}</div>`;
}

export function segmentTableOptions(htl) {
  // Each takes a cell's own value, not its row.
  const format = {
    label: v => v, // already text
    duration,
    distance: known(fmt.distanceM),
    land_min: known(fmt.distanceM),
    land_avg: known(fmt.distanceM),
    land_max: known(fmt.distanceM),
    hr_min: known(fmt.hr),
    hr_avg: known(fmt.hr),
    speed_avg: known(fmt.speed),
    speed_max: known(fmt.speed),
    pace_avg: known(v => `${fmt.minutes(v * fmt.distanceUnitM / 1000)}/${fmt.distanceLabel}`),
    best_km: known(fmt.minutes)
  };
  return {
    columns: Object.keys(format),
    header: {
      label: 'Segment',
      duration: 'Duration',
      distance: 'Distance Traveled',
      land_min: 'Land (min)',
      land_avg: 'Land (avg)',
      land_max: 'Land (max)',
      hr_min: 'HR (min)',
      hr_avg: 'HR (avg)',
      speed_avg: 'Avg Speed',
      speed_max: 'Max Speed',
      pace_avg: 'Avg Pace',
      best_km: 'Best km'
    },
    // Inputs.table has no hook for the row itself, so every cell carries
    // the row's color: the whole row reads green or red (dwp #132).
    format: Object.fromEntries(Object.entries(format).map(([column, f]) => [
      column,
      (v, i, data) => htl.html`<span class=${rowKind(data[i])}>${f(v, i, data)}</span>`
    ]))
  };
}

// The usual segments table on wide screens, the compact list on phones.
export function responsiveSegmentTable(Inputs, htl, segments) {
  const style = document.createElement('style');
  style.textContent = STYLE;
  return htl.html`<div class="segments-responsive">
    ${style}
    <div class="segments-wide">${Inputs.table(segments, segmentTableOptions(htl))}</div>
    <div class="segments-narrow">${segmentList(segments, htl)}</div>
  </div>`;
}
