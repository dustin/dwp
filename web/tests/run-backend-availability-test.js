// run-backend-availability-test.js
// For every run id in the rider's runs.csv on the CDN, verify the backend actually has a
// published track file. This catches runs that are listed in the CSV but
// whose track data was never uploaded (or was later removed).
//
// Runs entered by hand (db/import-manual.sql) have no track by design;
// runs.csv marks them has_track=false and they're skipped. If the real
// track is imported later, the export flips the flag and the run is
// checked again.

import { csvParse } from 'd3-dsv';

const DATAHOST = process.env.DATAHOST || 'd2qwe1xndvncw9.cloudfront.net';
const CONCURRENCY = Number(process.env.CONCURRENCY || 20);
const RUNS_CSV = `https://${DATAHOST}/runs/rider%3Ddustin/runs.csv`;

function runDataURL(id) {
  return `https://${DATAHOST}/runs/rider%3Ddustin/dwid%3D${id}/data.csv`;
}

// Run a pool of `limit` concurrent workers over `items`, calling `fn` on each.
async function mapWithConcurrency(items, limit, fn) {
  const results = new Array(items.length);
  let next = 0;

  async function worker() {
    while (true) {
      const i = next++;
      if (i >= items.length) return;
      results[i] = await fn(items[i], i);
    }
  }

  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return results;
}

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

// One HEAD request. A network error or a 5xx is the CDN having a bad
// moment, not a missing track, so those are retried; a 404 is final.
async function headOnce(url) {
  try {
    const response = await fetch(url, { method: 'HEAD' });
    return { ok: response.ok, status: response.status, transient: response.status >= 500 };
  } catch (error) {
    return { ok: false, status: null, error: error.message, transient: true };
  }
}

async function checkRun(id) {
  const url = runDataURL(id);
  let result;
  for (let attempt = 0; attempt < 3; attempt++) {
    if (attempt > 0) await sleep(1000 * attempt);
    result = await headOnce(url);
    if (!result.transient) break;
  }
  return { id, url, ok: result.ok, status: result.status, error: result.error };
}

async function main() {
  const res = await fetch(RUNS_CSV);
  if (!res.ok) throw new Error(`${RUNS_CSV}: ${res.status}`);
  const csvText = await res.text();
  const rows = csvParse(csvText);
  const noTrack = new Set(rows.filter(r => r.has_track === 'false').map(r => r.id));
  const ids = [...new Set(rows.map(r => r.id).filter(id => id && !noTrack.has(id)))];

  if (noTrack.size > 0) {
    console.log(`Skipping ${noTrack.size} run(s) entered by hand without a track: ${[...noTrack].join(', ')}`);
  }
  console.log(`Checking ${ids.length} run ids against ${DATAHOST} (concurrency ${CONCURRENCY})...`);

  const results = await mapWithConcurrency(ids, CONCURRENCY, checkRun);

  const failures = results.filter(r => !r.ok);

  if (failures.length > 0) {
    console.error(`\n❌ ${failures.length} of ${ids.length} runs have no published track on the backend:`);
    failures.forEach(f => {
      console.error(`  - ${f.id}: ${f.status ?? 'error'} ${f.error ?? ''} (${f.url})`);
    });
    process.exit(1);
  }

  console.log(`\n✅ All ${ids.length} runs have a published track on the backend.`);
  process.exit(0);
}

main().catch(error => {
  console.error('Test runner error:', error);
  process.exit(1);
});
