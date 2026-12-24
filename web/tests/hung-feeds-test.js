// hung-feeds-test.js (dwp #177)
// The hub's pages with every live source hung: live/*.json on the data
// host, the live API and NOAA's tides get a connection and never an
// answer. Each page must still finish drawing within a few seconds of
// net.js's timeouts, with nothing left loading, and the live map must say
// it can't reach the feed.
//
//   SITE=hub BASE_URL=http://localhost:3000 node tests/hung-feeds-test.js

import { chromium } from 'playwright';

const BASE_URL = process.env.BASE_URL || 'http://localhost:3000';
const HUNG = [
  /^https:\/\/d2qwe1xndvncw9\.cloudfront\.net\/live\//,
  /^https:\/\/api\.downwind\.pro\//,
  /^https:\/\/api\.tidesandcurrents\.noaa\.gov\//,
];
const PAGES = ['', 'kihei.html', 'maliko.html', 'tides.html'];
// The longest live timeout (net.js LIVE_MS 5 s, tides 8 s) and room for
// the page's other loads.
const DRAWN_WITHIN = 25e3;

const browser = await chromium.launch();
const failures = [];
try {
  for (const page of [...PAGES, 'live.html']) {
    const ctx = await browser.newContext();
    const held = [];
    // Never answered: the request stays open, as with a dead server.
    await ctx.route(url => HUNG.some(re => re.test(url.href)), route => { held.push(route.request().url()); });
    const tab = await ctx.newPage();
    const url = `${BASE_URL}/${page}`;
    const t0 = Date.now();
    await tab.goto(url, { waitUntil: 'domcontentloaded' });
    try {
      if (page === 'live.html') {
        await tab.waitForFunction(() => /Can't reach the live feed/.test(document.querySelector('.live-status')?.textContent ?? ''),
          null, { timeout: DRAWN_WITHIN });
      } else {
        // Framework puts an <observablehq-loading> where a cell's output
        // goes until the cell has a value.
        await tab.waitForFunction(() => document.querySelectorAll('observablehq-loading').length === 0,
          null, { timeout: DRAWN_WITHIN });
      }
      console.log(`ok ${url} in ${((Date.now() - t0) / 1000).toFixed(1)} s (${held.length} hung requests)`);
    } catch {
      const left = await tab.evaluate(() => document.querySelectorAll('observablehq-loading').length);
      failures.push(`${url}: still loading after ${DRAWN_WITHIN / 1000} s (${left} cells; hung: ${held.join(', ')})`);
    }
    await ctx.close();
  }
} finally {
  await browser.close();
}
if (failures.length) {
  console.error(failures.join('\n'));
  process.exit(1);
}
