#!/usr/bin/env node
// wind-at.js's interpolation (dwp #115): the wind at a moment between the
// station's readings, the short way around the circle for direction, and
// nothing at all across a hole in the record.
//
//   node tests/wind-at-test.mjs
//
// No loader hook is needed: wind-at.js is deliberately free of npm:d3, so it
// imports under plain node (unlike tests/data-test.mjs's shimmed imports).

import assert from 'node:assert';
import { windAt, windSampler, MAX_WIND_GAP_MS } from '../lib/components/wind-at.js';

const t = min => new Date(Date.UTC(2026, 11, 10, 12, 0, 0) + min * 60_000);

// A station reporting every five minutes.
const reading = (min, wavg, wdir, extra = {}) => ({ts: t(min), wavg, wdir, wgust: wavg + 8, wlull: wavg - 6, ...extra});
const wind = [reading(0, 10, 350), reading(5, 20, 10)];

let cases = 0;
const test = (name, fn) => {
  fn();
  cases++;
  console.log(`ok - ${name}`);
};

test('no wind at all', () => {
  assert.equal(windAt([], t(0)), null);
  assert.equal(windAt(undefined, t(0)), null);
});

test('lands on a reading', () => {
  const w = windAt(wind, t(5));
  assert.equal(w.wavg, 20);
  assert.equal(w.wdir, 10);
  assert.equal(w.approx, false, 'an exact reading is not an approximation');
});

test('between two readings, speeds interpolate', () => {
  const w = windAt(wind, t(2.5));
  assert.equal(w.wavg, 15);
  assert.equal(w.wgust, 23);
  assert.equal(w.wlull, 9);
  assert.equal(w.approx, true);
});

test('direction goes the short way around', () => {
  // 350 -> 010 passes through 000, not through 180.
  assert.equal(windAt(wind, t(2.5)).wdir, 0);
  // A quarter of the way from 350 to 010 is 355, not 087.5.
  assert.equal(windAt(wind, t(1.25)).wdir, 355);
});

test('a quarter of the way', () => {
  const w = windAt(wind, t(1.25));
  assert.equal(w.wavg, 12.5);
  assert.equal(w.approx, true);
});

test('a hole in the record is blank, not invented', () => {
  const gapped = [reading(0, 10, 350), reading(40, 20, 10)]; // 40 min apart
  assert.equal(windAt(gapped, t(20)), null);
  // Just inside the limit, it still interpolates.
  assert.equal(windAt([reading(0, 10, 0), reading(MAX_WIND_GAP_MS / 60_000, 20, 0)], t(5)).approx, true);
});

test('past either end: the nearest reading, or nothing', () => {
  const w = windAt(wind, t(-2));
  assert.equal(w.wavg, 10);
  assert.equal(w.approx, false, 'a single reading is not an interpolation');
  assert.equal(windAt(wind, t(-MAX_WIND_GAP_MS / 60_000 - 1)), null);
  assert.equal(windAt(wind, t(5 + MAX_WIND_GAP_MS / 60_000 + 1)), null);
  // Just inside, it holds.
  assert.equal(windAt(wind, t(5 + MAX_WIND_GAP_MS / 60_000 - 1)).wavg, 20);
});

test('a reading missing a value leaves it missing', () => {
  const w = windAt([reading(0, 10, 0, {wgust: null}), reading(5, 20, 0)], t(2.5));
  assert.equal(w.wgust, null);
  assert.equal(w.wavg, 15, 'the rest still interpolates');
});

test('the sampler closes over the series', () => {
  const now = windSampler(wind);
  assert.equal(now(t(2.5)).wavg, 15);
  assert.deepEqual(now(t(2.5)), now(t(2.5)), 'the same moment gives the same answer');
  assert.equal(windSampler([])(t(0)), null);
});

test('two rows pinned to the same timestamp', () => {
  // fetchWind's inRange clones the last reading before it and pins it to the
  // run start, so the run's first two rows can share a ts. Whichever one the
  // bisect lands on, the answer has to be a reading and not a NaN.
  const dup = [reading(0, 10, 0), reading(0, 30, 90), reading(5, 20, 0)];
  const at = windAt(dup, t(0));
  assert.equal(at.wavg, 30, 'the last row pinned to that instant');
  assert.equal(at.approx, false);
  const mid = windAt(dup, t(2.5));
  assert.equal(mid.wavg, 25);
  assert.equal(mid.approx, true);
});

console.log(`\n${cases} cases passed`);