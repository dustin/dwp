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
.segment-row {
  padding: 0.45rem 0.2rem;
  border-top: solid 1px var(--theme-foreground-faintest);
  font-variant-numeric: tabular-nums;
}
.segment-row:first-child { border-top: none; }
.segment-top { display: flex; align-items: baseline; gap: 0.6rem; }
.segment-kind { font-weight: 600; min-width: 3.2rem; }
.segment-duration { font-weight: 600; color: var(--theme-foreground-focus); }
.segment-distance { margin-left: auto; white-space: nowrap; }
.segment-detail {
  display: flex;
  justify-content: space-between;
  gap: 0.5rem;
  font-size: 0.8rem;
  color: var(--theme-foreground-muted);
}
.segment-detail span { white-space: nowrap; }
`;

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
  if (d.pace_avg != null) bits.push(`${fmt.minutes(d.pace_avg)}/km`);
  return bits.join(' · ');
}

function segmentRow(d, htl) {
  const detail = detailText(d);
  return htl.html`<div class="segment-row">
    <div class="segment-top">
      <span class="segment-kind">${d.up ? 'Up' : 'Down'}</span>
      <span class="segment-duration">${duration(d.duration)}</span>
      <span class="segment-distance">${fmt.distanceM(d.distance)}</span>
    </div>
    ${detail ? htl.html`<div class="segment-detail"><span>${detail}</span></div>` : ''}
  </div>`;
}

export function segmentList(segments, htl) {
  return htl.html`<div class="segments-list">${segments.map(d => segmentRow(d, htl))}</div>`;
}

export function segmentTableOptions() {
  return {
    columns: [
      'up', 'duration', 'distance',
      'land_min', 'land_avg', 'land_max',
      'hr_min', 'hr_avg',
      'speed_avg', 'speed_max',
      'pace_avg', 'pace_max'
    ],
    header: {
      up: 'Segment',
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
      pace_max: 'Best Pace'
    },
    format: {
      up: d => (d ? 'Up (on foil)' : 'Down (off foil)'),
      duration,
      distance: known(fmt.distanceM),
      land_min: known(fmt.distanceM),
      land_avg: known(fmt.distanceM),
      land_max: known(fmt.distanceM),
      hr_min: known(fmt.hr),
      hr_avg: known(fmt.hr),
      speed_avg: known(fmt.speed),
      speed_max: known(fmt.speed),
      pace_avg: known(fmt.minutes),
      pace_max: known(fmt.minutes)
    }
  };
}

// The usual segments table on wide screens, the compact list on phones.
export function responsiveSegmentTable(Inputs, htl, segments) {
  const style = document.createElement('style');
  style.textContent = STYLE;
  return htl.html`<div class="segments-responsive">
    ${style}
    <div class="segments-wide">${Inputs.table(segments, segmentTableOptions())}</div>
    <div class="segments-narrow">${segmentList(segments, htl)}</div>
  </div>`;
}