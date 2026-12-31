// The Units page (dwp #255): the viewer picks how numbers read. Saved in
// this browser for all of downwind.pro; signed in, also as the person's
// own setting, so their phone and watch read the same (sign-in.js).
import { html } from 'npm:htl';
import { CHOICES, DEFAULTS, NAMES, prefs, save, makeUnits, isDefault } from './units.js';

const ROWS = [
  ['wind', 'Wind'],
  ['speed', 'Speed'],
  ['distance', 'Distance'],
  ['height', 'Wave and tide heights'],
  ['temperature', 'Temperature'],
  ['clock', 'Time'],
  ['date', 'Date'],
];

// onSave(prefs) runs after a change is kept here (the page reloads after it
// resolves), so a signed-in browser can send it on.
export function unitsForm({ onSave = async () => {} } = {}) {
  const picked = { ...prefs };
  const sample = makeUnits(picked);
  const t = Date.UTC(2027, 0, 1, 0, 30); // 2026-12-31 14:30 in Hawaii
  const preview = [
    `Kihei ${sample.wind(18, 24, 345)}`,
    `${sample.distance(9800)} · ${sample.speed(13.2)} · pace ${sample.pace(13.2)} · best km 3:41`,
    `Water ${sample.temperature(24.8)} · swell ${sample.height(4.5)}`,
    `${sample.date(t)} ${sample.clock(t)}`,
  ];
  const change = async (k, v) => {
    picked[k] = v;
    await onSave({ ...picked }).catch(() => {});
    save(picked);
  };
  const reset = async () => {
    await onSave({ ...DEFAULTS }).catch(() => {});
    save(DEFAULTS);
  };
  return html`<div class="card" style="max-width: 520px">
    ${ROWS.map(([k, label]) => html`<div style="display: flex; justify-content: space-between; align-items: center; padding: 6px 0">
      <label for=${`u-${k}`}>${label}</label>
      <select id=${`u-${k}`} onchange=${e => change(k, e.target.value)}>
        ${CHOICES[k].map(v => html`<option value=${v} selected=${picked[k] === v}>${NAMES[k][v]}</option>`)}
      </select></div>`)}
    <div class="muted" style="margin-top: 10px; line-height: 1.6">${preview.map(l => html`<div>${l}</div>`)}</div>
    ${isDefault(picked) ? '' : html`<p><button onclick=${reset}>Back to the usual units</button></p>`}
  </div>`;
}
