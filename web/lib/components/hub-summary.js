// The hub front page's riders and runs in one small file (dwp #155):
// publish writes runs/hub.json with hubSummary (db/app-json.mjs), so the
// page reads one file instead of every hub rider's runs.csv. Until that
// file is out the page makes the same thing from the runs.csv files with
// this same code.
//
// hubSummary([{rider, name, runs}]), runs as fetchMeta gives them
// (downwinds only):
//   {v, riders: [{rider, name, latest: {id, ts, start_beach, end_beach,
//                 distance_km} | null, years: {"YYYY": {runs, km}}}],
//    recent: [{rider, id, ts, start_beach, end_beach, distance_km,
//              avg_wavg, max_wgust}],
//    wind: [[region, avg_wavg, avg_wdir, start_beach, end_beach]]}
// ts are epoch seconds and years Hawaii years. recent is every run within
// 91 days of the newest, newest first: it always holds the last 90 days
// before any later day, so the file needs no remaking as days pass. wind
// is every run with wind, for "Today's pick".

import * as d3 from 'npm:d3';
import * as hst from './hst.js';

export const HUB_VERSION = 1;
const RECENT_DAYS = 91;

const round = (v, n) => (v == null || Number.isNaN(+v) ? null : +(+v).toFixed(n));
const tsi = d => Math.round(+d.ts / 1000);

export function hubSummary(riders) {
  const all = riders.flatMap(r => r.runs.map(d => ({r, d})));
  const newest = d3.max(all, x => +x.d.ts);
  return {
    v: HUB_VERSION,
    riders: riders.map(({rider, name, runs}) => {
      const latest = d3.greatest(runs, d => d.ts);
      return {
        rider, name,
        latest: latest ? {id: String(latest.id), ts: tsi(latest), start_beach: latest.start_beach,
                          end_beach: latest.end_beach, distance_km: round(latest.distance_km, 2)} : null,
        years: Object.fromEntries(d3.rollups(runs, v => ({runs: v.length, km: round(d3.sum(v, d => d.distance_km), 1)}),
                                             d => String(hst.year(d.ts))).sort((a, b) => d3.ascending(a[0], b[0]))),
      };
    }),
    recent: newest == null ? [] : all.filter(x => +x.d.ts >= newest - RECENT_DAYS * 86400e3)
      .sort((a, b) => d3.descending(+a.d.ts, +b.d.ts))
      .map(({r, d}) => ({rider: r.rider, id: String(d.id), ts: tsi(d), start_beach: d.start_beach, end_beach: d.end_beach,
                         distance_km: round(d.distance_km, 2), avg_wavg: round(d.avg_wavg, 1), max_wgust: round(d.max_wgust, 1)})),
    wind: all.filter(x => x.d.avg_wavg != null && x.d.avg_wdir != null)
      .map(({d}) => [d.region, round(d.avg_wavg, 1), Math.round(d.avg_wdir), d.start_beach, d.end_beach]),
  };
}

/** hub.json with its times as Dates, as the page uses it. */
export function hubDates(h) {
  const at = s => new Date(s * 1000);
  return {
    ...h,
    riders: h.riders.map(r => ({...r, latest: r.latest && {...r.latest, ts: at(r.latest.ts)}})),
    recent: h.recent.map(d => ({...d, ts: at(d.ts)})),
  };
}
