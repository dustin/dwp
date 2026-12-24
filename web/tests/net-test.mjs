#!/usr/bin/env node
// net.js (dwp #177): every read gives up after a while with nothing
// arriving, but a slow download that keeps moving still finishes.
//
//   node tests/net-test.mjs
//
// Against a local server that stalls in the ways a real one can.

import assert from 'node:assert';
import http from 'node:http';
import { loadWeb } from '../lib/node-web.mjs';

const { component } = await loadWeb();
const { fetchText, fetchJSON, fetchCSV, TimeoutError } = await component('net.js');

const sleep = ms => new Promise(r => setTimeout(r, ms));
const server = http.createServer(async (req, res) => {
  if (req.url === '/never') return; // no headers, ever
  if (req.url === '/missing') { res.writeHead(404); return res.end(); }
  res.writeHead(200);
  if (req.url === '/stalls') { res.write('a,b\n'); return; } // headers, a chunk, then nothing
  if (req.url === '/slow') { // 1.2 s in all, never 300 ms without a chunk
    res.write('a,b\n');
    for (let i = 0; i < 6; i++) { await sleep(200); res.write(`${i},${i * 2}\n`); }
    return res.end();
  }
  res.end('{"ok": true}');
});
await new Promise(r => server.listen(0, '127.0.0.1', r));
const base = `http://127.0.0.1:${server.address().port}`;

// No answer at all, or an answer that stops: a TimeoutError, on time.
for (const path of ['/never', '/stalls']) {
  const t0 = Date.now();
  await assert.rejects(fetchText(base + path, { timeout: 400 }), e => e instanceof TimeoutError, path);
  assert(Date.now() - t0 < 1500, `${path} gave up in time`);
}

// Slow but moving: longer than the timeout in all, and it still loads.
const rows = await fetchCSV(base + '/slow', d => ({ a: +d.a, b: +d.b }), { timeout: 500 });
assert.equal(rows.length, 6);
assert.deepEqual(rows.at(-1), { a: 5, b: 10 });

// Not found rejects, like d3's loaders, and isn't a timeout.
await assert.rejects(fetchText(base + '/missing'), e => !(e instanceof TimeoutError) && /404/.test(e.message));

assert.deepEqual(await fetchJSON(base + '/ok'), { ok: true });

server.closeAllConnections();
server.close();
console.log('net ok');
