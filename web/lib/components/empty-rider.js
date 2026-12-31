// The rider site's page for a rider with no runs yet, and for a name
// under downwind.pro that isn't a rider (aws1 serves every
// <name>.downwind.pro). A rider page calls riderGate() first: when the
// rider has runs (or riders.csv can't be read) it does nothing; otherwise
// it puts this page at the top of the main column and hides everything
// else on it, so the page's own cells (which expect runs) never show.
import {html} from 'npm:htl';
import {rider, riderFile, fetchRiders, fetchLiveWind} from './data.js';
import {compassPoint} from './spectrum.js';
import * as fmt from './formatters.js';

const SPOTS = [
  {site: 'kihei', name: 'Kīhei', page: 'kihei.html'},
  {site: 'hookipa', name: 'Hoʻokipa', page: 'maliko.html'},
];
const HUB = 'https://downwind.pro/';

const STYLE = `
  body.dwp-gated #observablehq-main > :not(.dwp-gate) { display: none; }
  body.dwp-gated #observablehq-toc { display: none; }
  .dwp-gate .hero { max-width: 640px; }
  .dwp-gate .lead { font-size: 1.6rem; font-weight: 600; }
  .dwp-gate .muted { color: var(--theme-foreground-muted); }
`;

// 'runs', 'empty' (a rider with none yet) or 'unknown' (not a rider).
// riders.csv's run count decides when it's some; otherwise (none counted,
// an older riders.csv, or a rider it doesn't list yet) the rider's own
// runs.csv: empty is a rider with no runs, missing is no rider.
async function state() {
  const riders = await fetchRiders();
  // riders.csv unreadable: say nothing rather than call anyone unknown.
  if (!riders.length) return {kind: 'runs'};
  const me = riders.find(r => r.rider === rider);
  const name = me?.name ?? rider;
  if (me?.runs > 0) return {kind: 'runs'};
  // riders.csv counts downwinds (dwp #98), so 0 may still be a rider whose
  // runs are all other outings (a SUP, a wing session): runs.csv says.
  try {
    const rows = await riderFile('runs.csv').csv();
    return {kind: rows.length ? 'runs' : 'empty', name};
  } catch {
    return {kind: me ? 'runs' : 'unknown'};
  }
}

function spotCard(s, live) {
  const last = live?.stations[s.site]?.at(-1);
  const fresh = last && Date.now() - last.ts < 30 * 60e3;
  return html`<div class="card">
    <h2>${s.name} now</h2>
    ${fresh
      ? html`<div class="lead">${fmt.windNum(last.wavg)}${last.wgust == null ? '' : `g${fmt.windNum(last.wgust)}`} ${fmt.windLabel}${last.wdir == null ? '' : ` ${compassPoint(last.wdir)}`}</div>`
      : html`<div class="lead muted">–</div>`}
    <div class="muted"><a href="${HUB + s.page}">conditions</a></div>
  </div>`;
}

function emptyPage(name) {
  return html`<h1>${name}'s downwinds</h1>
  <p class="muted">No runs yet</p>
  <div class="card hero">
    <h2>Your first run shows up here</h2>
    <p>A few minutes after a run is recorded, this page fills in with your runs, map, foils and achievements.</p>
    <ol>
      <li>Start a run on the downwind.pro app on your watch or phone, or</li>
      <li>upload a GPX from the app's You page.</li>
    </ol>
  </div>`;
}

function unknownPage() {
  return html`<h1>No rider here</h1>
  <p class="muted">${location.hostname} isn't anyone's page.</p>
  <div class="card hero">
    <h2>Looking for someone?</h2>
    <p>Every rider is listed on <a href="${HUB}">downwind.pro</a>.</p>
    <p>To get your own page, install the downwind.pro app and ask to join from its You page. Your page appears at <i>yourname</i>.downwind.pro.</p>
  </div>`;
}

export async function riderGate() {
  const s = await state();
  if (s.kind === 'runs') return false;
  document.title = s.kind === 'empty' ? `${s.name} · downwind.pro` : 'No rider here · downwind.pro';
  const page = html`<div class="dwp-gate">
    <style>${STYLE}</style>
    ${s.kind === 'empty' ? emptyPage(s.name) : unknownPage()}
    <div class="grid grid-cols-2"></div>
    ${s.kind === 'empty' ? html`<p class="muted">See who else is out on <a href="${HUB}">downwind.pro</a>.</p>` : ''}
  </div>`;
  document.body.classList.add('dwp-gated');
  (document.getElementById('observablehq-main') ?? document.body).prepend(page);
  // Conditions fill in when they come; never wait on them.
  const grid = page.querySelector('.grid');
  fetchLiveWind().then(live => grid.append(...SPOTS.map(s => spotCard(s, live))));
  return true;
}
