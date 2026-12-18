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
import { windAt, windSampler, MAX_WIND_GAP_MS, HELD_EXACT_MS } from '../lib/components/wind-at.js';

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
  // Just inside, it holds, but that far from the reading it's a guess.
  const held = windAt(wind, t(5 + MAX_WIND_GAP_MS / 60_000 - 1));
  assert.equal(held.wavg, 20);
  assert.equal(held.approx, true, 'held from 29 minutes away is marked ≈');
  assert.equal(windAt(wind, t(5 + HELD_EXACT_MS / 60_000)).approx, false, 'one interval away still counts as read');
});

test('a moment that is not a time gives nothing', () => {
  assert.equal(windAt(wind, undefined), null);
  assert.equal(windAt(wind, new Date(NaN)), null);
});

test('the result is the readings, not the row', () => {
  assert.deepEqual(Object.keys(windAt(wind, t(0))).sort(), ['approx', 'wavg', 'wdir', 'wgust', 'wlull']);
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

// fetchWind's inRange pins its first row to the run start and keeps the
// real reading time in `at` (data.js). The run here starts at minute 0.
const pinned = (row, at) => ({...row, at: t(at), ts: t(0)});

test('a pinned reading counts from when it was really read', () => {
  // Read two minutes before the run, pinned to its start.
  const w = [pinned(reading(-2, 10, 0), -2), reading(3, 20, 0)];
  const at0 = windAt(w, t(0));
  assert.equal(at0.wavg, 14, 'two fifths of the way from minute -2 to 3');
  assert.equal(at0.approx, true, 'not a reading at the start, though it is stamped there');
});

test('a stale reading pinned to the start is not wind at the start', () => {
  // The station was down for three hours before the run.
  const w = [pinned(reading(-180, 10, 0), -180), reading(20, 20, 0)];
  assert.equal(windAt(w, t(0)), null, 'a three-hour hole stays a hole');
  assert.equal(windAt(w, t(20)).wavg, 20);
  // Only the pinned reading, and it's from long before: nothing.
  assert.equal(windAt([pinned(reading(-180, 10, 0), -180)], t(0)), null);
});

test('the first in-run reading pinned back to the start', () => {
  // No reading before the run; the first one, at minute 2, is pinned back.
  const w = [pinned(reading(2, 10, 0), 2), reading(7, 20, 0)];
  assert.equal(windAt(w, t(0)).wavg, 10, 'held from two minutes away');
  assert.equal(windAt(w, t(0)).approx, false);
  assert.equal(windAt(w, t(2)).approx, false, 'a real reading at minute 2');
  assert.equal(windAt(w, t(4.5)).wavg, 15);
});

console.log(`\n${cases} cases passed`);
