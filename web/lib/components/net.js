// Every network read the site makes goes through here, so that none can
// hang (dwp #177): a slow or dead server must never hold up a page, or a
// card, for long. What each caller shows when a read fails is written
// beside the call.
//
// The timeout counts time with nothing arriving, not the whole download:
// it restarts when the reply's headers come and on every chunk of its body.
// A big file on a slow phone connection still loads as long as it keeps
// moving, and a server that answers and then stalls still times out.

import * as d3 from 'npm:d3';

// Small files that change all the time (live/*.json, the live API): the
// page has something else to show, so it doesn't wait long.
export const LIVE_MS = 5000;
// Published files (runs.csv, a run's track, day CSVs): what most of a page
// is drawn from, so they get longer.
export const FILE_MS = 15000;

export class TimeoutError extends Error {
  constructor(url, ms) {
    // Shown where the card would be, so it says what didn't come, not where
    // from.
    const name = decodeURIComponent(new URL(url, location.href).pathname.split('/').filter(Boolean).at(-1) ?? url);
    super(`No answer in ${ms / 1000} s loading ${name}. Reload to try again.`);
    this.name = 'TimeoutError';
  }
}

// fetch(), aborted after `timeout` ms with nothing arriving. Resolves with
// the body's text; rejects on a timeout, a network error or a reply that
// isn't 2xx (like d3's loaders).
export async function fetchText(url, { timeout = FILE_MS, signal, ...init } = {}) {
  const ctl = new AbortController();
  let timedOut = false;
  let timer;
  const arm = () => {
    clearTimeout(timer);
    timer = setTimeout(() => { timedOut = true; ctl.abort(); }, timeout);
  };
  const onAbort = () => ctl.abort();
  signal?.addEventListener('abort', onAbort, { once: true });
  arm();
  try {
    const r = await fetch(url, { ...init, signal: ctl.signal });
    arm();
    if (!r.ok) throw new Error(`${r.status} ${r.statusText}: ${url}`);
    if (!r.body?.getReader) return await r.text();
    const reader = r.body.getReader();
    const decoder = new TextDecoder();
    let text = '';
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      arm();
      text += decoder.decode(value, { stream: true });
    }
    return text + decoder.decode();
  } catch (e) {
    throw timedOut ? new TimeoutError(url, timeout) : e;
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener('abort', onAbort);
  }
}

// JSON, or null for an empty reply (d3.json gives undefined for a 204).
export async function fetchJSON(url, opts) {
  const text = await fetchText(url, opts);
  return text ? JSON.parse(text) : null;
}

// A CSV's rows, as d3.csv(url, row) would give them.
export async function fetchCSV(url, row, opts) {
  return d3.csvParse(await fetchText(url, opts), row);
}
