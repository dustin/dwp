// dashboard-test.js
// Simple test to verify dashboard loads and links work without errors

import fs from 'fs';
import path from 'path';
import { chromium } from 'playwright';
import { csvParse } from 'd3-dsv';

const BASE_URL = process.env.BASE_URL || 'http://localhost:3000';
// Which site BASE_URL serves: rider (a rider's dashboard, the default) or
// hub (downwind.pro itself).
const SITE = process.env.SITE || 'rider';
const RUNS_CSV = process.env.RUNS_CSV || 'https://d2qwe1xndvncw9.cloudfront.net/runs/rider%3Ddustin/runs.csv';
// How many of the newest runs to always test, so a bad recent import shows
// up right away instead of whenever the random sample happens to hit it.
const RECENT_RUNS = Number(process.env.RECENT_RUNS || 3);

// The hub's pages that are always tested (its index doesn't link them all).
const HUB_PAGES = [
  'kihei.html', 'maliko.html', 'buoy.html', 'buoy/pauwela.html', 'buoy/waimea.html',
  'wind.html', 'tides.html', 'versus.html?a=dustin&b=walter', 'bot.html', 'privacy.html', 'delete.html', 'import.html',
];

// Pages that are always tested, in addition to the random sample below.
async function requiredLinks() {
  if (SITE === 'hub') return HUB_PAGES.map(p => `${BASE_URL}/${p}`);
  const res = await fetch(RUNS_CSV);
  if (!res.ok) throw new Error(`${RUNS_CSV}: ${res.status}`);
  const rows = csvParse(await res.text());
  const recent = rows
    // Downwind runs only: a run that wasn't a downwinder has no run page
    // (dwp #98), so its link would 404.
    .filter(r => r.id && r.downwind !== 'false')
    .sort((a, b) => Number(b.ts) - Number(a.ts))
    .slice(0, RECENT_RUNS)
    .map(r => `${BASE_URL}/run.html?id=${r.id}`);
  return [`${BASE_URL}/buoy.html`, `${BASE_URL}/foils.html`, `${BASE_URL}/boards.html`, ...recent];
}

// Wind/swell CSVs live on the external data host and simply don't exist for
// some runs/days. The app catches those fetch failures (data.js fetchWind /
// fetchSwell / fetchCsvForDay) and renders "No data" UI, but the browser still
// logs one "Failed to load resource ... 404" console error per missing file.
// Chromium's console text doesn't name the failed resource, so scoping is
// done by URL: each 404 response on an optional-data path excuses exactly
// one subsequent 404 console message (the response event fires first).
// Only these exact shapes are excused:
//   https://d2qwe1xndvncw9.cloudfront.net/wind/site%3D<site>/day%3D<day>/data.csv
//   https://d2qwe1xndvncw9.cloudfront.net/swell_partition/site%3D<site>/day%3D<day>/data.csv
//   https://d2qwe1xndvncw9.cloudfront.net/swell_spectrum/site%3D<site>/day%3D<day>/data.csv
//   https://d2qwe1xndvncw9.cloudfront.net/cam_motion/site%3D<site>/day%3D<day>/data.csv
//   https://d2qwe1xndvncw9.cloudfront.net/cam_images/site%3D<site>/day%3D<day>/data.csv
//   https://d2qwe1xndvncw9.cloudfront.net/wind_forecast/site%3D<site>/day%3D<day>/data.csv
//     (a model run only reaches so many days out; the cards show what there is)
//   https://d2qwe1xndvncw9.cloudfront.net/runs/beach-lines.json
//     (the course lines, dwp #143: maps draw without them, and the file
//     only exists once a publish with it has run)
//   https://d2qwe1xndvncw9.cloudfront.net/runs/hub.json
//     (the hub front page's summary, dwp #155: without it the page makes
//     the same from the riders' runs.csv files)
// The track CSV (/runs/.../data.csv) is deliberately excluded -- a missing
// track is a real failure.
function isOptionalDataRequest(url) {
  return (
    url === 'https://d2qwe1xndvncw9.cloudfront.net/runs/beach-lines.json' ||
    url === 'https://d2qwe1xndvncw9.cloudfront.net/runs/hub.json' ||
    // A run's ocean current (#241): only runs off Kīhei and the north shore have one.
    /^https:\/\/d2qwe1xndvncw9\.cloudfront\.net\/runs\/rider%3D[^/]+\/dwid%3D[^/]+\/current(_grid)?\.csv$/.test(url) ||
    /^https:\/\/d2qwe1xndvncw9\.cloudfront\.net\/(wind|wind_forecast|current_forecast|swell_partition|swell_spectrum|cam_motion|cam_images)\/site%3D[^/]+\/day%3D[^/]+\/data\.csv$/.test(
      url
    )
  );
}

// NOAA's tide API sometimes errors without CORS headers, so the browser
// reports a CORS block and a failed fetch. The tide cards already show
// that as unavailable; it's NOAA's outage, not a site error.
const FLAKY_THIRD_PARTY = /^https:\/\/api\.tidesandcurrents\.noaa\.gov\//;
const KEYLESS_MAPBOX = /^https:\/\/api\.mapbox\.com\/.*[?&]access_token=(&|$)/;

function isFlakyThirdPartyNoise(text) {
  return /https:\/\/api\.tidesandcurrents\.noaa\.gov\//.test(text) &&
    /CORS policy|Failed to load resource/.test(text);
}

function isMissingDataNoise(text) {
  return /Failed to load resource:.*\b404\b/.test(text);
}

// On GitHub Actions, also report a failing page as an annotation so it shows
// on the run summary without digging through the log.
function annotate(link, messages) {
  if (!process.env.GITHUB_ACTIONS) return;
  const first = messages.slice(0, 3).join(' | ').replace(/\r?\n/g, ' ');
  console.log(`::error title=${link.replace(/[:,]/g, ' ')}::${first}`);
}

function attachErrorListeners(pg, bucket) {
  // Count of un-attributed 404s on optional-data paths. Each excuses one
  // subsequent "Failed to load resource ... 404" console message.
  let excusedPending = 0;

  pg.on('response', response => {
    if (response.status() === 404 && isOptionalDataRequest(response.url())) {
      excusedPending++;
      console.log(`  (ignoring missing-data 404: ${response.url()})`);
      return;
    }
    // Same-origin failures stay fatal: our own pages and assets must load.
    if (response.url().startsWith(BASE_URL) && response.status() >= 400) {
      bucket.push(`Bad same-origin response: ${response.status()} ${response.url()}`);
    }
  });

  pg.on('console', msg => {
    if (msg.type() !== 'error') return;
    if (isMissingDataNoise(msg.text()) && excusedPending > 0) {
      excusedPending--;
      return;
    }
    if (isFlakyThirdPartyNoise(msg.text()) || FLAKY_THIRD_PARTY.test(msg.location().url ?? '')) {
      console.log(`  (ignoring flaky third-party error: ${msg.text().slice(0, 120)})`);
      return;
    }
    const location = msg.location();
    bucket.push(
      `Console error: ${msg.text()} (at ${location.url}:${location.lineNumber}:${location.columnNumber})`
    );
  });

  pg.on('pageerror', error => {
    bucket.push(`Page error: ${error.message}\nStack: ${error.stack}`);
  });

  pg.on('requestfailed', request => {
    const reason = request.failure()?.errorText ?? 'unknown';
    // Third-party fetches (Mapbox tiles/styles) get canceled when the map
    // re-renders or the page closes; that isn't a site error.
    if (reason === 'net::ERR_ABORTED' && !request.url().startsWith(BASE_URL)) {
      console.log(`  (ignoring aborted third-party request: ${request.url()})`);
      return;
    }
    // Dependabot PRs get no secrets, so token.js has an empty Mapbox token
    // and every tile request fails; that says nothing about the site.
    if (KEYLESS_MAPBOX.test(request.url())) {
      console.log(`  (ignoring Mapbox request with no token: ${request.url()})`);
      return;
    }
    if (FLAKY_THIRD_PARTY.test(request.url())) {
      console.log(`  (ignoring flaky third-party request: ${request.url()})`);
      return;
    }
    bucket.push(`Request failed (${reason}): ${request.url()}`);
  });
}

// Sections below the fold render only when scrolled near (components/lazy.js),
// so walk down the page until nothing new appears. This also exercises those
// sections for errors before the full-page screenshot.
async function renderLazySections(pg) {
  for (let i = 0; i < 50; i++) {
    const atBottom = await pg.evaluate(() => {
      window.scrollBy(0, window.innerHeight);
      return window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 1;
    });
    await pg.waitForLoadState('networkidle', { timeout: 5000 }).catch(() => {});
    await pg.waitForTimeout(300);
    if (atBottom && (await pg.evaluate(
      () => window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 1
    ))) break;
  }
  await pg.evaluate(() => window.scrollTo(0, 0));
  await pg.waitForTimeout(500);
}

async function runTests() {
  const browser = await chromium.launch({
    headless: true,
    args: ['--disable-blink-features=AutomationControlled', '--disable-dev-shm-usage'],
  });

  const context = await browser.newContext({
    userAgent:
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    viewport: { width: 1920, height: 1080 },
    locale: 'en-US',
    timezoneId: 'America/Los_Angeles',
    permissions: ['geolocation'],
  });

  const page = await context.newPage();

  const errors = [];
  const testedUrls = new Set();

  // Create output directory for screenshots and HTML
  const outputDir = path.join(process.cwd(), 'test-output', SITE);
  if (!fs.existsSync(outputDir)) {
    fs.mkdirSync(outputDir, { recursive: true });
  }

  // Listen for console errors, page errors, and failed requests.
  attachErrorListeners(page, errors);

  console.log(`Testing index page at ${BASE_URL}...`);
  await page.goto(BASE_URL, { waitUntil: 'networkidle' });
  testedUrls.add(BASE_URL);

  // Wait a bit for any graphs to render
  await page.waitForTimeout(2000);
  await renderLazySections(page);

  // Save screenshot and HTML of index page
  await page.screenshot({ path: `${outputDir}/index-page.png`, fullPage: true });
  const indexHtml = await page.content();
  fs.writeFileSync(`${outputDir}/index-page.html`, indexHtml);
  console.log(`📸 Saved screenshot to ${outputDir}/index-page.png`);
  console.log(`📄 Saved HTML to ${outputDir}/index-page.html`);

  if (errors.length > 0) {
    console.error('❌ Errors on index page:');
    errors.forEach(err => console.error('  -', err));
    annotate(BASE_URL, errors);
    await browser.close();
    process.exit(1);
  }

  console.log('✓ Index page loaded successfully');

  // Find all links on the page
  const links = await page.evaluate(baseUrl => {
    return Array.from(document.querySelectorAll('a[href]'))
      .map(a => new URL(a.getAttribute('href'), document.baseURI).href) // SVG <a> has no string .href
      .filter(
        href => href.startsWith(baseUrl) && !href.includes('#') // Skip anchor links
      );
  }, BASE_URL);

  // Load one page, record its errors, and return the same-origin links on it
  // (or none if it failed).
  async function testPage(link, prefix = '') {
    console.log(`Testing${prefix ? ` (${prefix})` : ''}: ${link}`);
    const linkErrors = [];
    const linkPage = await context.newPage();
    attachErrorListeners(linkPage, linkErrors);
    let pageLinks = [];

    try {
      // Pages with a live stream (live.html's EventSource) never go network
      // idle, so wait for load and then give idle a bounded chance.
      await linkPage.goto(link, { waitUntil: 'load', timeout: 10000 });
      await linkPage.waitForLoadState('networkidle', { timeout: 5000 }).catch(() => {});
      await linkPage.waitForTimeout(2000);
      await renderLazySections(linkPage);

      // Save screenshot of subpage
      const sanitizedUrl = (prefix ? `${prefix}_` : '') + link.replace(/[^a-z0-9]/gi, '_');
      await linkPage.screenshot({ path: `${outputDir}/${sanitizedUrl}.png`, fullPage: true });
      const linkHtml = await linkPage.content();
      fs.writeFileSync(`${outputDir}/${sanitizedUrl}.html`, linkHtml);

      if (linkErrors.length > 0) {
        console.error(`  ❌ Errors on ${link}:`);
        linkErrors.forEach(err => console.error('    -', err));
        console.error(`  📸 Screenshot saved to ${outputDir}/${sanitizedUrl}.png`);
        annotate(link, linkErrors);
        errors.push(...linkErrors);
      } else {
        console.log(`  ✓ ${link} loaded successfully`);
        pageLinks = await linkPage.evaluate(baseUrl => {
          return Array.from(document.querySelectorAll('a[href]'))
            .map(a => new URL(a.getAttribute('href'), document.baseURI).href) // SVG <a> has no string .href
            .filter(href => href.startsWith(baseUrl) && !href.includes('#'));
        }, BASE_URL);
      }
    } catch (error) {
      console.error(`  ❌ Failed to load ${link}: ${error.message}`);
      annotate(link, [error.message.split('\n')[0]]);
      errors.push(`Failed to load ${link}: ${error.message}`);
    }

    await linkPage.close();
    testedUrls.add(link);
    return pageLinks;
  }

  const level2Links = []; // Collect links from level 1 pages for second level

  // Always test buoys, foils, and the most recent runs.
  const required = await requiredLinks();
  console.log(`Testing ${required.length} required pages` + (SITE === 'hub' ? '' : ` (buoy, foils, ${RECENT_RUNS} most recent runs)`));
  for (const link of required) {
    if (testedUrls.has(link)) continue;
    level2Links.push(...(await testPage(link, 'required')));
  }

  // Then a random sample of the rest of the index page's links.
  const uniqueLinks = [...new Set(links)].filter(link => !testedUrls.has(link));
  const sampleSize = Math.min(5, uniqueLinks.length); // Test up to 5 random links
  const shuffled = uniqueLinks.sort(() => Math.random() - 0.5);
  const sampledLinks = shuffled.slice(0, sampleSize);

  console.log(
    `\nFound ${uniqueLinks.length} other unique links, testing ${sampledLinks.length} random samples`
  );

  for (const link of sampledLinks) {
    if (testedUrls.has(link)) continue;
    level2Links.push(...(await testPage(link)));
  }

  // Test Level 2 links (links from the sampled pages)
  const uniqueLevel2Links = [...new Set(level2Links)].filter(link => !testedUrls.has(link));

  if (uniqueLevel2Links.length > 0) {
    const level2SampleSize = Math.min(10, uniqueLevel2Links.length);
    const shuffledLevel2 = uniqueLevel2Links.sort(() => Math.random() - 0.5);
    const sampledLevel2Links = shuffledLevel2.slice(0, level2SampleSize);

    console.log(
      `\nFound ${uniqueLevel2Links.length} level 2 links, testing ${sampledLevel2Links.length} random samples`
    );

    for (const link of sampledLevel2Links) {
      await testPage(link, 'level2');
    }
  }

  await browser.close();

  if (errors.length > 0) {
    // Everything, including what the index page (still open) said after its
    // own check, e.g. the Live now banner once someone is live.
    console.error('\n❌ Tests failed with errors:');
    errors.forEach(err => console.error('  -', err));
    annotate(`${BASE_URL} (all pages)`, errors);
    process.exit(1);
  }

  console.log('\n✅ All tests passed!');
  process.exit(0);
}

runTests().catch(error => {
  console.error('Test runner error:', error);
  process.exit(1);
});
