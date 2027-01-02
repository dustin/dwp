// pages-test.mjs (dwp #233)
// Every built page of both sites, on recorded data, with the same checks
// for all of them, and every radio, checkbox, select, slider and button
// driven once. No per-page code: a new page is picked up from dist/ by
// itself.
//
//   node tests/pages-test.mjs            # replay: serve tests/fixtures/pages
//   RECORD=1 node tests/pages-test.mjs   # record: fetch the real data, save it
//
// Needs a built dist/ (npm run build). It serves dist/hub and dist/rider
// itself and only talks to them over HTTP, so it doesn't care what built
// them (dwp's move off Observable Framework, #234).
//
// What it checks, on each page:
//  - no console errors, page errors or failed requests (same rules as
//    dashboard-test.js) and no error text drawn in the page;
//  - the page is no emptier than when it was recorded: no fewer charts
//    with marks, table rows or maps, and no more "No data"-style
//    placeholders (summary.json, written by RECORD=1);
//  - after each input is driven, still no errors.
//
// Which URLs: every .html in dist/<site>, bare, plus, for each page that
// other pages link to with a query string (run.html?id=…), the first such
// link found. BARE_SKIP lists pages that only make sense with a query.
//
// Data: RECORD=1 fetches every outside GET (the data host, the API, NOAA)
// with curl and saves it under tests/fixtures/pages, with the clock it ran
// at. Replay serves those and sets the browser's clock back to that time,
// so the pages ask for the same files. A file that isn't there is fetched
// live and named at the end: re-record when a page starts reading
// something new or a file's format changes. Writes to the API are never
// sent, in either mode. Map tiles and styles are never fetched, so maps
// are checked only for being there.

import fs from 'node:fs';
import path from 'node:path';
import http from 'node:http';
import zlib from 'node:zlib';
import crypto from 'node:crypto';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';
import { csvParse, csvFormat } from 'd3-dsv';

const run = promisify(execFile);
const HERE = path.dirname(fileURLToPath(import.meta.url));
const WEB = path.resolve(HERE, '..');
const DIST = path.join(WEB, 'dist');
const FIXTURES = path.join(HERE, 'fixtures', 'pages');
const RECORD = !!process.env.RECORD;
const SITES = (process.env.SITES || 'hub,rider').split(',');
// Only pages whose path contains this (e.g. ONLY=run.html), for trying one.
const ONLY = process.env.ONLY || '';
const WORKERS = Number(process.env.WORKERS || 4);
const OUT = path.join(WEB, 'test-output', 'pages');

// Pages that need a query string to show anything; they're tested only
// with the first link to them found on another page.
const BARE_SKIP = new Set([
  'rider/run.html', 'rider/track.html', 'rider/course.html',
  'rider/comparetrack.html', 'rider/togethertrack.html',
  'rider/compare.html', 'rider/together.html',
]);

// Each rider's runs.csv is cut to their newest runs when recorded, so the
// pages that read every run's track (runs, tides) read a few dozen, not
// hundreds, and the fixtures stay small enough to keep in git.
const KEEP_RUNS = Number(process.env.KEEP_RUNS || 30);
const RUNS_CSV = /\/runs\/rider%3D[^/]+\/runs\.csv$/;
function newestRuns(body) {
  const rows = csvParse(body.toString('utf8'));
  const keep = new Set([...rows].sort((a, b) => Number(b.ts) - Number(a.ts)).slice(0, KEEP_RUNS));
  return Buffer.from(csvFormat(rows.filter(r => keep.has(r)), rows.columns) + '\n');
}

// Buttons never pressed: they'd leave the page or change someone's data
// (writes are stubbed anyway, but a reload loses the page being tested).
const SKIP_BUTTON = /delete|remove|sign ?out|log ?out|\bban\b|reset/i;
// At most this many of each kind of input per page, so a long runs table
// doesn't turn into a thousand clicks.
const MAX_PER_KIND = 12;
const MAX_OPTIONS = 6;

// Never fetched, in either mode: map tiles and styles, and their fonts.
const NO_FETCH = /^https:\/\/([a-z0-9-]+\.)*(mapbox\.com|tiles\.mapbox\.com|openstreetmap\.org)\//;
// Third-party hosts whose outages the pages already show as unavailable.
const FLAKY_THIRD_PARTY = /^https:\/\/api\.tidesandcurrents\.noaa\.gov\//;

// Drawn text that means a page broke rather than had no data.
const ERROR_TEXT = /\b(TypeError|ReferenceError|RangeError|SyntaxError|RuntimeError)\b|is not defined|Cannot read properties of|is not a function/;

// ---------------------------------------------------------------- server

// dist/<site> over HTTP, as http-server and nginx serve it: /x tries
// /x.html, /dir/ tries /dir/index.html.
const TYPES = {
  '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json',
  '.csv': 'text/csv', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg',
  '.woff2': 'font/woff2', '.wasm': 'application/wasm', '.txt': 'text/plain',
};
function serve(root) {
  const server = http.createServer((req, res) => {
    let p = decodeURIComponent(new URL(req.url, 'http://x').pathname);
    let file = path.join(root, p);
    if (!file.startsWith(root)) return res.writeHead(403).end();
    if (p.endsWith('/')) file = path.join(file, 'index.html');
    else if (!fs.existsSync(file) && fs.existsSync(`${file}.html`)) file = `${file}.html`;
    fs.readFile(file, (err, body) => {
      if (err) return res.writeHead(404, { 'content-type': 'text/plain' }).end('not found');
      res.writeHead(200, { 'content-type': TYPES[path.extname(file)] ?? 'application/octet-stream' }).end(body);
    });
  });
  return new Promise(resolve => server.listen(0, '127.0.0.1', () => resolve(server)));
}

// -------------------------------------------------------------- fixtures

const INDEX_FILE = path.join(FIXTURES, 'index.json');
const SUMMARY_FILE = path.join(FIXTURES, 'summary.json');
const BODIES = path.join(FIXTURES, 'bodies');
const readJSON = (f, d) => (fs.existsSync(f) ? JSON.parse(fs.readFileSync(f, 'utf8')) : d);
// index.json: { time, responses: { url: { status, type, body } } }, body
// being a file under bodies/ (gzipped).
let index = RECORD ? { time: Date.now(), responses: {} } : readJSON(INDEX_FILE, null);
if (!index) {
  console.error(`No fixtures in ${FIXTURES}: run RECORD=1 node tests/pages-test.mjs first.`);
  process.exit(1);
}
const summaries = RECORD ? {} : readJSON(SUMMARY_FILE, {});
const missing = new Set();

// Cam stills and other pictures are kept as one tiny PNG: the pages only
// need something that loads.
const PIXEL = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=', 'base64');

async function curl(url, headers) {
  const hdr = path.join(OUT, `.hdr-${crypto.randomUUID()}`);
  const args = ['-sS', '--compressed', '--max-time', '30', '-D', hdr, '-o', '-'];
  for (const [k, v] of Object.entries(headers)) {
    if (/^(accept|referer|origin)$/i.test(k)) args.push('-H', `${k}: ${v}`);
  }
  args.push(url);
  try {
    const { stdout } = await run('curl', args, { encoding: 'buffer', maxBuffer: 256 << 20 });
    const head = fs.readFileSync(hdr, 'utf8').trim().split(/\r?\n\r?\n/).pop();
    const status = Number(head.match(/^HTTP\/\S+ (\d+)/)?.[1] ?? 502);
    const type = head.match(/^content-type:\s*(.+)$/im)?.[1].trim() ?? 'application/octet-stream';
    return { status, type, body: stdout };
  } catch (e) {
    return { status: 502, type: 'text/plain', body: Buffer.from(String(e.message)) };
  } finally {
    fs.rmSync(hdr, { force: true });
  }
}

const inflight = new Map();
async function recorded(url, headers) {
  const hit = index.responses[url];
  if (hit) {
    const body = hit.body ? zlib.gunzipSync(fs.readFileSync(path.join(BODIES, hit.body))) : Buffer.alloc(0);
    return { status: hit.status, type: hit.type, body };
  }
  if (!RECORD) missing.add(url);
  if (!inflight.has(url)) {
    inflight.set(url, curl(url, headers).then(r => {
      if (/^image\//.test(r.type) && r.status === 200) Object.assign(r, { type: 'image/png', body: PIXEL });
      if (RUNS_CSV.test(url) && r.status === 200) r.body = newestRuns(r.body);
      // A server error is kept out: it's an outage at record time, not
      // data, so replay fetches it live instead.
      if (RECORD && r.status < 500) {
        const name = crypto.createHash('sha1').update(url).digest('hex').slice(0, 16) + '.gz';
        fs.writeFileSync(path.join(BODIES, name), zlib.gzipSync(r.body, { level: 9 }));
        index.responses[url] = { status: r.status, type: r.type, body: name };
      }
      return r;
    }));
  }
  return inflight.get(url);
}

async function routeOutside(route, origins) {
  const req = route.request();
  const url = req.url();
  if (origins.some(o => url.startsWith(o)) || url.startsWith('data:') || url.startsWith('blob:')) return route.continue();
  if (NO_FETCH.test(url)) return route.abort('blockedbyclient');
  const cors = { 'access-control-allow-origin': '*' };
  // Writes never leave the test: answer them as the API would a success.
  if (req.method() === 'OPTIONS') return route.fulfill({ status: 204, headers: { ...cors, 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' } });
  if (req.method() !== 'GET') return route.fulfill({ status: 200, headers: cors, contentType: 'application/json', body: '{"ok":true}' });
  // Live streams can't be recorded: an empty one that asks not to be retried soon.
  if (/text\/event-stream/.test(req.headers().accept ?? '')) {
    return route.fulfill({ status: 200, headers: cors, contentType: 'text/event-stream', body: 'retry: 600000\n\n' });
  }
  const r = await recorded(url, req.headers());
  return route.fulfill({ status: r.status, headers: cors, contentType: r.type, body: r.body }).catch(() => {});
}

// ----------------------------------------------------------- page checks

// Optional files that 404 for some runs and days (see dashboard-test.js).
function isOptionalData(url) {
  return /^https:\/\/d2qwe1xndvncw9\.cloudfront\.net\/runs\/(beach-lines|hub)\.json$/.test(url) ||
    /^https:\/\/d2qwe1xndvncw9\.cloudfront\.net\/runs\/rider%3D[^/]+\/dwid%3D[^/]+\/current(_grid)?\.csv$/.test(url) ||
    /^https:\/\/d2qwe1xndvncw9\.cloudfront\.net\/[a-z_]+\/site%3D[^/]+\/day%3D[^/]+\/data\.csv$/.test(url);
}

function watch(page, origin, errors) {
  let excused = 0;
  page.on('response', r => {
    if (r.status() === 404 && isOptionalData(r.url())) excused++;
    else if (r.url().startsWith(origin) && r.status() >= 400) errors.push(`${r.status()} ${r.url()}`);
  });
  page.on('console', m => {
    if (m.type() !== 'error') return;
    const t = m.text();
    if (/Failed to load resource/.test(t) && /\b404\b/.test(t) && excused > 0) { excused--; return; }
    const at = m.location().url ?? '';
    if (FLAKY_THIRD_PARTY.test(at) || FLAKY_THIRD_PARTY.test(t) || NO_FETCH.test(at) || /ERR_BLOCKED_BY_CLIENT/.test(t)) return;
    // Maps get no style or tiles here.
    if (/mapbox|Failed to load resource: net::ERR_FAILED/i.test(t) && /mapbox/i.test(at + t)) return;
    errors.push(`console: ${t.slice(0, 300)} (${at})`);
  });
  page.on('pageerror', e => errors.push(`page error: ${e.message}`));
  page.on('requestfailed', r => {
    const why = r.failure()?.errorText ?? '';
    if (NO_FETCH.test(r.url()) || why === 'net::ERR_BLOCKED_BY_CLIENT') return;
    if (why === 'net::ERR_ABORTED') return; // canceled by the page itself
    errors.push(`request failed (${why}): ${r.url()}`);
  });
  page.on('dialog', d => d.dismiss().catch(() => {}));
  page.on('popup', p => p.close().catch(() => {}));
}

async function settle(page, ms = 300) {
  await page.waitForLoadState('networkidle', { timeout: 4000 }).catch(() => {});
  await page.waitForTimeout(ms);
}

// Sections below the fold draw when scrolled near (lazy.js): walk down.
async function scrollThrough(page) {
  for (let i = 0; i < 40; i++) {
    const bottom = await page.evaluate(() => {
      window.scrollBy(0, window.innerHeight);
      return window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 1;
    });
    await settle(page, 150);
    if (bottom) break;
  }
  await page.evaluate(() => window.scrollTo(0, 0));
  await settle(page, 300);
}

// What the page drew, in numbers that don't care how it's built.
function summarize() {
  const visible = el => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0; };
  const MARK = 'path, rect, circle, line, polygon, polyline, image';
  const charts = [...document.querySelectorAll('svg')].filter(svg => visible(svg) && svg.getBoundingClientRect().width > 60 &&
    [...svg.querySelectorAll(MARK)].some(m => !m.closest('[aria-label*="axis" i], [aria-label*="grid" i], [aria-label*="tick" i], defs, marker, clipPath'))).length;
  const rows = [...document.querySelectorAll('tbody tr')].filter(visible).length;
  const maps = [...document.querySelectorAll('canvas')].filter(c => visible(c) && c.width > 100).length;
  const PLACEHOLDER = /^\s*(no data|no runs|nothing yet|unavailable|loading|couldn['’]t load|can['’]t reach|failed to load)\b/i;
  const placeholders = [...document.querySelectorAll('body *')].filter(el =>
    el.children.length === 0 && visible(el) && PLACEHOLDER.test(el.textContent ?? '')).length;
  return { charts, rows, maps, placeholders };
}

async function drawnErrors(page) {
  return page.evaluate(re => {
    const text = document.body?.innerText ?? '';
    const found = text.match(new RegExp(re))?.[0];
    const cells = document.querySelectorAll('.observablehq--error').length;
    return [found && `drawn error text: "${found}"`, cells && `${cells} cell(s) show an error`].filter(Boolean);
  }, ERROR_TEXT.source);
}

// Each input on the page, named so it can be found again after the page
// redraws it: kind, name/label, value, and which of its kind it is.
function listInputs({ max, skip }) {
  const visible = el => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0 && !el.disabled; };
  const label = el => (el.labels?.[0]?.textContent ?? el.getAttribute('aria-label') ?? el.textContent ?? '').trim().slice(0, 40);
  const out = [];
  const add = (kind, els, opts = {}) => {
    const seen = new Map();
    for (const el of els) {
      if (!visible(el)) continue;
      const key = `${kind}|${el.name || ''}|${opts.byValue ? el.value : ''}|${label(el)}`;
      const n = seen.get(key) ?? 0;
      seen.set(key, n + 1);
      if (n > 0 && kind !== 'radio') continue;
      if (out.filter(o => o.kind === kind).length >= max) break;
      out.push({ kind, key, n, options: kind === 'select' ? el.options.length : 0 });
    }
  };
  add('radio', document.querySelectorAll('input[type=radio]'), { byValue: true });
  add('checkbox', document.querySelectorAll('input[type=checkbox]'));
  add('select', document.querySelectorAll('select'));
  add('range', document.querySelectorAll('input[type=range]'));
  add('summary', document.querySelectorAll('details > summary'));
  add('button', [...document.querySelectorAll('button, [role=button]')].filter(b => !new RegExp(skip, 'i').test(b.textContent ?? '') && b.type !== 'submit'));
  return out;
}

async function find(page, { kind, key, n }) {
  const handle = await page.evaluateHandle(({ kind, key, n }) => {
    const label = el => (el.labels?.[0]?.textContent ?? el.getAttribute('aria-label') ?? el.textContent ?? '').trim().slice(0, 40);
    const sel = { radio: 'input[type=radio]', checkbox: 'input[type=checkbox]', select: 'select', range: 'input[type=range]', summary: 'details > summary', button: 'button, [role=button]' }[kind];
    const same = [...document.querySelectorAll(sel)].filter(el =>
      `${kind}|${el.name || ''}|${kind === 'radio' ? el.value : ''}|${label(el)}` === key);
    return same[n] ?? null;
  }, { kind, key, n });
  return handle.asElement();
}

async function drive(page, input) {
  const el = await find(page, input);
  if (!el) return false;
  await el.scrollIntoViewIfNeeded({ timeout: 2000 }).catch(() => {});
  if (input.kind === 'select') {
    for (let i = 0; i < Math.min(input.options, MAX_OPTIONS); i++) {
      const again = await find(page, input);
      if (!again) break;
      await again.selectOption({ index: i }, { timeout: 2000 }).catch(() => {});
      await settle(page, 200);
    }
  } else if (input.kind === 'range') {
    for (const end of ['min', 'max']) {
      await el.evaluate((r, end) => {
        r.value = r[end] || (end === 'min' ? '0' : '100');
        r.dispatchEvent(new Event('input', { bubbles: true }));
        r.dispatchEvent(new Event('change', { bubbles: true }));
      }, end);
      await settle(page, 200);
    }
  } else {
    await el.click({ timeout: 2000 }).catch(() => {});
    await settle(page, 200);
    if (input.kind === 'checkbox') { // and back
      const again = await find(page, input);
      await again?.click({ timeout: 2000 }).catch(() => {});
      await settle(page, 200);
    }
  }
  return true;
}

// ------------------------------------------------------------------ run

function pagesOf(site) {
  const root = path.join(DIST, site);
  const walk = dir => fs.readdirSync(dir, { withFileTypes: true }).flatMap(e => {
    if (e.name.startsWith('_') || e.name.startsWith('.')) return [];
    const p = path.join(dir, e.name);
    return e.isDirectory() ? walk(p) : e.name.endsWith('.html') ? [path.relative(root, p)] : [];
  });
  return walk(root).sort();
}

// The page a link goes to, as a dist path: run?id=1 → run.html.
function pageOfLink(href, origin, pages) {
  if (!href.startsWith(origin)) return null;
  const u = new URL(href);
  let p = u.pathname.replace(/^\//, '');
  if (p === '' || p.endsWith('/')) p += 'index.html';
  else if (!p.endsWith('.html')) p += '.html';
  return pages.includes(p) ? { page: p, query: u.search } : null;
}

async function testUrl(browser, site, origin, rel, failures) {
  const url = `${origin}/${rel}`;
  const name = `${site}/${rel}`;
  const ctx = await browser.newContext({
    viewport: { width: 1280, height: 900 },
    timezoneId: 'Pacific/Honolulu',
    locale: 'en-US',
    acceptDownloads: true,
  });
  await ctx.clock.install({ time: index.time });
  await ctx.route('**/*', route => routeOutside(route, [origin]));
  const page = await ctx.newPage();
  const errors = [];
  watch(page, origin, errors);
  const t0 = Date.now();
  let links = [];
  let driven = 0;
  try {
    await page.goto(url, { waitUntil: 'load', timeout: 20000 });
    await settle(page, 1000);
    await scrollThrough(page);
    errors.push(...(await drawnErrors(page)));
    const now = await page.evaluate(summarize);
    if (RECORD) summaries[name] = now;
    else if (summaries[name]) {
      const was = summaries[name];
      for (const k of ['charts', 'rows', 'maps']) {
        if (now[k] < was[k]) errors.push(`${k}: ${now[k]}, recorded ${was[k]}`);
      }
      if (now.placeholders > was.placeholders) errors.push(`"No data"-style placeholders: ${now.placeholders}, recorded ${was.placeholders}`);
    } else errors.push('no recorded summary for this page: re-record');
    links = await page.evaluate(() => [...document.querySelectorAll('a[href]')].map(a => new URL(a.getAttribute('href'), document.baseURI).href));

    // Then every input, once.
    const inputs = await page.evaluate(listInputs, { max: MAX_PER_KIND, skip: SKIP_BUTTON.source });
    const home = new URL(page.url()).pathname;
    for (const input of inputs) {
      const before = errors.length;
      if (await drive(page, input)) driven++;
      if (new URL(page.url()).pathname !== home) { // it left the page: come back
        await page.goto(url, { waitUntil: 'load', timeout: 20000 }).catch(() => {});
        await settle(page, 500);
        await scrollThrough(page);
      }
      const drawn = await drawnErrors(page);
      errors.push(...drawn);
      if (errors.length > before) errors.splice(before, 0, `after ${input.kind} "${input.key.split('|').slice(1).filter(Boolean).join(' ')}":`);
    }
  } catch (e) {
    errors.push(`failed: ${e.message.split('\n')[0]}`);
  }
  const secs = ((Date.now() - t0) / 1000).toFixed(1);
  if (errors.length) {
    fs.mkdirSync(OUT, { recursive: true });
    await page.screenshot({ path: path.join(OUT, `${name.replace(/[^a-z0-9]+/gi, '_')}.png`), fullPage: true }).catch(() => {});
    failures.push({ name, errors });
    console.log(`✗ ${name} (${secs} s)\n${errors.map(e => `    ${e}`).join('\n')}`);
    if (process.env.GITHUB_ACTIONS) console.log(`::error title=${name}::${errors.slice(0, 3).join(' | ').replace(/\r?\n/g, ' ')}`);
  } else {
    console.log(`✓ ${name} (${secs} s, ${driven} inputs)`);
  }
  await ctx.close();
  return links;
}

// Run jobs WORKERS at a time, results in the jobs' order.
async function pool(jobs) {
  const out = new Array(jobs.length);
  let next = 0;
  await Promise.all(Array.from({ length: WORKERS }, async () => {
    while (next < jobs.length) { const i = next++; out[i] = await jobs[i](); }
  }));
  return out;
}

async function main() {
  if (!fs.existsSync(DIST)) throw new Error(`${DIST} missing: npm run build first`);
  fs.mkdirSync(OUT, { recursive: true });
  if (RECORD) { fs.rmSync(FIXTURES, { recursive: true, force: true }); fs.mkdirSync(BODIES, { recursive: true }); }
  const browser = await chromium.launch(process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {});
  const failures = [];
  const servers = [];
  let tested = 0;
  try {
    for (const site of SITES) {
      const server = await serve(path.join(DIST, site));
      servers.push(server);
      const origin = `http://127.0.0.1:${server.address().port}`;
      const pages = pagesOf(site);
      const bare = pages.filter(p => !BARE_SKIP.has(`${site}/${p}`));
      const keep = p => !ONLY || `${site}/${p}`.includes(ONLY);
      // First every page as it is, then the first linked variant of each
      // page that's linked with a query, found on the pages before it,
      // level by level, until no page gets a new one.
      const withQuery = new Map();
      let level = bare.filter(keep);
      for (let depth = 0; depth < 3 && level.length; depth++) {
        const linkLists = await pool(level.map(rel => () => testUrl(browser, site, origin, rel, failures)));
        tested += level.length;
        const found = [];
        for (const href of linkLists.flat()) {
          const to = pageOfLink(href, origin, pages);
          if (to?.query && !withQuery.has(to.page)) { withQuery.set(to.page, to.query); found.push(`${to.page}${to.query}`); }
        }
        level = found.filter(keep);
      }
      for (const p of BARE_SKIP) {
        const [s, rel] = p.split('/');
        if (s === site && keep(rel) && !withQuery.has(rel)) failures.push({ name: p, errors: ['no page links to it with a query, so it went untested'] });
      }
    }
  } finally {
    await browser.close();
    servers.forEach(s => s.close());
  }

  if (RECORD) {
    fs.writeFileSync(INDEX_FILE, JSON.stringify(index, null, 1) + '\n');
    fs.writeFileSync(SUMMARY_FILE, JSON.stringify(summaries, null, 1) + '\n');
    const bytes = fs.readdirSync(BODIES).reduce((n, f) => n + fs.statSync(path.join(BODIES, f)).size, 0);
    console.log(`\nRecorded ${Object.keys(index.responses).length} responses (${(bytes / 1e6).toFixed(1)} MB) at ${new Date(index.time).toISOString()}`);
  }
  if (missing.size) {
    console.log(`\n${missing.size} request(s) weren't recorded and were fetched live; re-record (RECORD=1) to pin them:`);
    [...missing].sort().slice(0, 20).forEach(u => console.log(`  ${u}`));
  }
  console.log(`\n${tested} pages, ${failures.length} failing`);
  if (failures.length) {
    console.log(failures.map(f => `  ${f.name}`).join('\n'));
    process.exit(1);
  }
}

main().catch(e => { console.error(e); process.exit(1); });
