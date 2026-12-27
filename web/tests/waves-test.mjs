#!/usr/bin/env node
// waves.js (dwp #215): rides found on a paddle as bursts well over the
// pace around them.
//
//   node tests/waves-test.mjs

import assert from 'node:assert';
import {findWaves} from '../lib/components/waves.js';

// Ten minutes paddling at 6 km/h, one sample a second, with bursts.
function track(bursts) {
  let distance = 0;
  return Array.from({length: 600}, (_, t) => {
    const b = bursts.find(b => t >= b.at && t < b.at + b.sec);
    const speed = b ? b.speed : 6 + (t % 7 === 0 ? 1.5 : 0);  // a little noise, never a wave
    distance += speed / 3.6;
    return {tsi: 1000 + t, speed, distance};
  });
}

const w = findWaves(track([{at: 100, sec: 8, speed: 15}, {at: 300, sec: 2, speed: 20}, {at: 400, sec: 12, speed: 18}]));
assert.equal(w.length, 2, 'two rides; a 2 s burst is not one');
assert.equal(w[0].t, 1100);
assert.equal(w[0].sec, 7);
assert.equal(w[0].top, 15);
assert.equal(w[0].pace, 6);
assert.equal(w[0].times, 2.5);
assert.equal(w[1].sec, 11);
assert.equal(w[1].top, 18);

// A short dip inside a ride doesn't split it.
const dip = findWaves(track([{at: 100, sec: 4, speed: 14}, {at: 106, sec: 5, speed: 14}]));
assert.equal(dip.length, 1);
assert.equal(dip[0].sec, 10);

// Steady paddling, synthetic stretches and approximate routes: none.
assert.deepEqual(findWaves(track([])), []);
assert.deepEqual(findWaves(track([{at: 100, sec: 8, speed: 15}]).map(d => ({...d, synthetic: true}))), []);
assert.deepEqual(findWaves([{tsi: 0, speed: 0, approximate: true}, {tsi: 1, speed: 20}, {tsi: 2, speed: 0}, {tsi: 3, speed: 0}]), []);

// A few strong strokes aren't a wave (Dustin 2026-12-26): 7.6 km/h from 2.8 for 5 s.
const slow = track([]).map(d => ({...d, speed: d.speed / 2}));
for (let t = 300; t < 305; t++) slow[t].speed = 7.6;
assert.deepEqual(findWaves(slow), []);

// On a foil a wave is a ride up on it (Dustin 2026-12-27), however long:
// a 90 s ride lifts the pace around it to foiling speed, yet it's a wave.
const foil = findWaves(track([{at: 100, sec: 90, speed: 18}, {at: 300, sec: 2, speed: 18}, {at: 400, sec: 5, speed: 10}, {at: 500, sec: 6, speed: 13}]), {foil: true});
assert.deepEqual(foil.map(w => [w.t, w.sec]), [[1100, 89], [1500, 5]], 'the long ride and the 6 s one; not 2 s, not under 11 km/h');
assert.equal(findWaves(track([{at: 100, sec: 90, speed: 18}])).length, 0, 'paddle rule misses the long one');

console.log('waves: ok');
