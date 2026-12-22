#!/usr/bin/env node
// courses.js (dwp #147): the web's course list, axis and trend line follow
// the apps' Course.axis / Course.rollingMedian rules.
//
//   node tests/courses-test.mjs

import assert from 'node:assert';
import {courses, courseAxis, rollingMedian, standing, median, clock, diff, courseHref} from '../lib/components/courses.js';

const run = (i, sec, start = 'Maliko', end = 'Kahului Harbor') =>
  ({id: `r${i}`, ts: new Date(Date.UTC(2026, 0, 1 + i)), course_sec: sec, start_beach: start, end_beach: end});

assert.equal(median([]), 0);
assert.equal(median([3, 1, 2]), 2);
assert.equal(median([4, 1, 2, 3]), 2.5);

// Untimed runs are left out; most ridden first; fastest first within.
const runs = [run(0, 3000), run(1, 2400), run(2, null), run(3, 2700), run(4, 600, 'Ukumehame', 'Olowalu')];
const cs = courses(runs);
assert.deepEqual(cs.map(c => c.name), ['Maliko → Kahului Harbor', 'Ukumehame → Olowalu']);
assert.deepEqual(cs[0].runs.map(r => r.id), ['r1', 'r3', 'r0']);
assert.deepEqual(cs[0].byDate.map(r => r.id), ['r0', 'r1', 'r3']);
assert.equal(cs[0].best, 2400);
assert.equal(cs[0].median, 2700);
assert.equal(+cs[0].last, +run(3).ts);
assert.equal(courseHref(cs[0]), 'course.html?start=Maliko&end=Kahului+Harbor');

// Axis: the apps' Maliko numbers (best 34:52, median 44:34) give 30–60 min.
assert.deepEqual(courseAxis(2092, 2674), {lo: 1800, hi: 3600, step: 600});
// Short courses step 5 min or 1 min, and the axis is at least one step.
assert.deepEqual(courseAxis(400, 400), {lo: 300, hi: 600, step: 300});
assert.deepEqual(courseAxis(100, 130), {lo: 60, hi: 240, step: 60});

// Trend: nothing under 8 runs; from the 8th, the median of the last 15.
const many = Array.from({length: 20}, (_, i) => run(i, 1000 + i * 10));
assert.deepEqual(rollingMedian(many.slice(0, 7)), []);
const rm = rollingMedian(many);
assert.equal(rm.length, 13);
assert.equal(rm[0].run.id, 'r7');
assert.equal(rm[0].sec, 1035);            // median of r0..r7
assert.equal(rm[12].sec, 1120);           // median of r5..r19

const s = standing(cs[0], runs[3]);
assert.deepEqual(s, {rank: 2, n: 3, vsBest: 300, vsMedian: 0});

assert.equal(clock(2092.4), '34:52');
assert.equal(clock(3723), '1:02:03');
assert.equal(diff(115), '+1:55');
assert.equal(diff(-467), '−7:47');

console.log('courses ok');
