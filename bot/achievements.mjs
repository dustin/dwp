#!/usr/bin/env node
// A rider's achievements as JSON, computed by the web's own code
// (web/lib/components/achievements.js) so the bot and the site agree.
//
//   node achievements.mjs runs.csv            every run with records, newest first
//   node achievements.mjs runs.csv --run ID   just that run's records
//
// runs.csv is the rider's list as db/export-lists.sql writes it (the file
// the site reads from the CDN). Each run is
//   {run_id, ts, records: [{category, label, group, value, display,
//    matched, event, note, prev: {value, display, run_id, ts},
//    beaten_by: {run_id, ts}}]}
// with ts in ISO 8601; prev and beaten_by are null when there's none.
//
// The web code runs under Node through web/lib/node-web.mjs.

import fs from 'node:fs';
import { loadWeb } from '../web/lib/node-web.mjs';

function usage() {
  console.error('usage: achievements.mjs runs.csv [--run ID]');
  process.exit(2);
}

const args = process.argv.slice(2);
const runIdx = args.indexOf('--run');
const onlyRun = runIdx >= 0 ? args.splice(runIdx, 2)[1] : null;
if (args.length !== 1 || (runIdx >= 0 && !onlyRun)) usage();

const { d3, component } = await loadWeb();
const { fetchMeta, fetchActivities } = await component('data.js');
const { computeAchievements, achievementsJson } = await component('achievements.js');

const text = fs.readFileSync(args[0], 'utf8');
const runs = await fetchMeta(() => ({ csv: ({ typed } = {}) => Promise.resolve(d3.csvParse(text, typed ? d3.autoType : undefined)) }), { all: true });
const activities = await fetchActivities();

// Records are per activity (dwp #122). Downwinds are compared with
// downwinds, as the achievements page shows by default; a run that wasn't
// one with every outing of its activity, as the page shows with
// Downwinds only off. Without --run, downwinds only.
const target = onlyRun == null ? null : runs.find(d => String(d.id) === onlyRun);
const inScope = target && target.downwind === false
  ? runs.filter(d => d.activity === target.activity)
  : runs.filter(d => d.downwind !== false && (!target || d.activity === target.activity));
const out = achievementsJson(computeAchievements(inScope, { activities }))
  .filter(a => onlyRun == null || a.run_id === onlyRun);
process.stdout.write(JSON.stringify(out, null, 1) + '\n');
