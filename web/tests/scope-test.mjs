#!/usr/bin/env node
// scope.js (dwp #101): the rider page offers only choices that change
// something, and knows which of its parts apply to what's chosen.
//
//   node tests/scope-test.mjs

import assert from 'node:assert';
import {scopeChoices, pickActivity, pickDownwindOnly, scopeRuns, scopeRelevance, ALL} from '../lib/components/scope.js';

const activities = [
  {slug: 'sup_foil', kinds: ['board', 'foil']},
  {slug: 'sup', kinds: ['board']},
  {slug: 'wing', kinds: ['board', 'foil', 'wing']},
];
const run = (activity, downwind = true) => ({activity, downwind});

// Walter: one activity, downwinds only. Nothing to choose.
const walter = [run('sup_foil'), run('sup_foil')];
let c = scopeChoices(walter, true);
assert.equal(c.downwindSwitch, false);
assert.deepEqual(c.activities, [{slug: 'sup_foil', count: 2}]);
assert.equal(pickActivity(null, c), 'sup_foil');
assert.equal(pickActivity(ALL, c), 'sup_foil');
assert.equal(scopeRuns(walter, 'sup_foil', true).length, 2);

// Dustin: SUP foil downwinds and one SUP that wasn't a downwind.
const dustin = [run('sup_foil'), run('sup_foil'), run('sup', false)];
c = scopeChoices(dustin, true);
assert.equal(c.downwindSwitch, true);
assert.deepEqual(c.activities.map(a => a.slug), ['sup_foil']);
// Asking for SUP with downwinds only falls back to the default.
assert.equal(pickActivity('sup', c), 'sup_foil');
c = scopeChoices(dustin, false);
assert.deepEqual(c.activities, [{slug: 'sup_foil', count: 2}, {slug: 'sup', count: 1}]);
assert.equal(pickActivity('sup', c), 'sup');
assert.equal(pickActivity(ALL, c), ALL);
assert.equal(scopeRuns(dustin, ALL, false).length, 3);
assert.equal(scopeRuns(dustin, ALL, true).length, 2);

// A rider whose downwinds are all wing gets wing, not an empty SUP foil.
assert.equal(pickActivity(null, scopeChoices([run('wing'), run('sup', false)], true)), 'wing');

// What applies.
assert.deepEqual(scopeRelevance(scopeRuns(dustin, 'sup_foil', true), activities, 'sup_foil'),
  {foil: true, downwind: true, foilDownwind: true, all: false});
assert.deepEqual(scopeRelevance(scopeRuns(dustin, 'sup', false), activities, 'sup'),
  {foil: false, downwind: false, foilDownwind: false, all: false});
assert.deepEqual(scopeRelevance(scopeRuns(dustin, ALL, false), activities, ALL),
  {foil: false, downwind: false, foilDownwind: false, all: true});
// Foil activities that weren't downwinds: foiling, but no paddle ups.
assert.deepEqual(scopeRelevance([run('wing', false)], activities, 'wing'),
  {foil: true, downwind: false, foilDownwind: false, all: false});
// An activity the list doesn't know rides a foil, as every run once did.
assert.equal(scopeRelevance([run('mystery')], activities, 'mystery').foil, true);

// A rider with no downwinds sees every outing, and no switch: it would
// only empty the page.
const noDw = [run('sup', false), run('wing', false)];
assert.equal(scopeChoices(noDw, true).downwindSwitch, false);
assert.equal(pickDownwindOnly(noDw), false);
assert.equal(pickDownwindOnly(noDw, true), false);
assert.equal(pickDownwindOnly(walter), true);
assert.equal(pickDownwindOnly(dustin), true);
assert.equal(pickDownwindOnly(dustin, false), false);
assert.deepEqual(scopeChoices(noDw, false).activities.map(a => a.slug), ['sup', 'wing']);

console.log('scope: ok');
