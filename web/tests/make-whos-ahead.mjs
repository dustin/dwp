#!/usr/bin/env node
// Makes testcases/whos-ahead.json from real runs in testcases/runs/points:
// riders who rode together, and runs compared from their starts. Every
// 10th point is kept (about one every 10 s). The expected numbers are
// whos-ahead.js's, worked out on the points as written.
//
//   node tests/make-whos-ahead.mjs

import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';
import * as wa from '../lib/components/whos-ahead.js';

const CASES = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'testcases');
const GROUPS = [
  ['Maliko to Kahului Harbor, rode together', true, [['dustin', '0ff3ce19-8dad-4ee9-9e17-7545b7124a7b'], ['walter', '3f92c179-0bc3-4f5f-ae1c-785bca374c7b']]],
  ['Maliko to Kahului Harbor, rode together, other riders', true, [['jeff', 'd0ec830f-c5be-468c-a610-2265da2d4a27'], ['walter', '8afd943f-b851-4097-b730-6f951a353de8']]],
  ['Green Church to Maluaka, rode together', true, [['dustin', '72d22abc-9e1e-4c1b-8ddb-fdd954024f6b'], ['walter', 'b46cdd01-a304-4c17-8b83-2ae7eac625b8']]],
  ['Sugar Beach to Maluaka, rode together', true, [['dustin', 'a5bff5a0-4dbc-436b-8b60-8f6c5caede79'], ['jeff', 'd7442852-ff55-4dd1-b074-aa52c953363e']]],
  ['Green Church loop (start and finish 6 m apart): distance covered', true, [['dustin', '743447d1-3c7b-4524-a867-e3d350c434b6'], ['mariegrace', '38047412-bfba-4d1b-b0f9-6725a90d4072']]],
  ['Three Maliko runs compared from their starts', false, [['dustin', '0ff3ce19-8dad-4ee9-9e17-7545b7124a7b'], ['walter', '3f92c179-0bc3-4f5f-ae1c-785bca374c7b'], ['jeff', 'd0ec830f-c5be-468c-a610-2265da2d4a27']]],
];
const STEP_S = 120;

const r = (v, d) => Math.round(v * 10 ** d) / 10 ** d;
function points(dwid) {
  const text = zlib.gunzipSync(fs.readFileSync(path.join(CASES, 'runs', 'points', `${dwid}.csv.gz`))).toString();
  const [head, ...rows] = text.trim().split('\n');
  const col = Object.fromEntries(head.split(',').map((k, i) => [k, i]));
  return rows.map(l => l.split(','))
    .filter(f => f[col.lat] !== '' && f[col.lon] !== '')
    .filter((_, i, all) => i % 10 === 0 || i === all.length - 1)
    .map(f => [r(+f[col.tsi], 3), r(+f[col.lat], 7), r(+f[col.lon], 7), r(+(f[col.distance] || 0), 1)]);
}

const groups = GROUPS.map(([name, together, runs]) => {
  const tracks = runs.map(([rider, dwid]) => ({rider, dwid, points: points(dwid)}));
  const clock = wa.onOneClock(tracks.map(t => t.points.map(([t, lat, lon, distance]) => ({t, lat, lon, distance}))), {together});
  const cases = [];
  for (let c = Math.floor(clock.start) - 60; c <= clock.end + 60; c += STEP_S) {
    const l = wa.leader(clock, c);
    cases.push({c, progress: tracks.map((_, i) => wa.progress(clock, i, c)), ahead: wa.ahead(clock, c), leader: l?.index ?? null, by: l?.by ?? null});
  }
  return {name, together, loop: clock.line == null, tracks, cases};
});

const doc = {
  about: "Who's ahead with runs on one clock (rode together: time of day; compared: from each one's start): web/lib/components/whos-ahead.js (compare and together pages), the apps' RunsOnOneClock (Versus.swift, Versus.kt). A run's place at clock c is between its points, linearly, its first before it starts and its last after it ends; progress is that place projected onto the first run's start-to-finish line (111320 × cos(start lat) by 110540 m a degree), or, when that line is under loop_m, the distance its device covered; ahead = progress of the first minus the second; the leader has the most progress (the earlier run on a tie), by its margin over the next. Real runs from testcases/runs/points, every 10th point, points are [t s, lat, lon, distance m]. Made by web/tests/make-whos-ahead.mjs; compare to tolerance_m.",
  rule: {loop_m: wa.LOOP_M, tolerance_m: 1e-6},
  groups,
};
fs.writeFileSync(path.join(CASES, 'whos-ahead.json'), JSON.stringify(doc) + '\n');
console.log(groups.map(g => `${g.name}: ${g.cases.length} times, ${g.tracks.map(t => t.points.length).join('/')} points${g.loop ? ', loop' : ''}`).join('\n'));
