// Signing in on a rider's site (dwp #97). The browser is a device on the
// API's /app, like the apps: it makes an Ed25519 key with WebCrypto (not
// extractable, kept in IndexedDB), signs each body, and asks to be the
// site's rider. The rider's phone links it with the code it shows (You →
// Link a browser), or an admin approves the request the bot posts. No
// passwords and no cookies: clearing the site's data makes it a new device,
// linked again the same way.
//
// Same rule as the apps: nothing here ever holds up a page. Calls time out
// quickly, the last known account is kept in localStorage for the first
// draw, and changes go through an outbox that sends them again later.

const API = 'https://api.downwind.pro';
const TIMEOUT_MS = 6000;
const DB = 'dwp-sign-in';
const STORE = 'keys';
const ACCOUNT = 'dwp-account';
const OUTBOX = 'dwp-outbox';
const PENDING = 'dwp-pending-gear';
const EDITS = 'dwp-pending-edits';

// --- The key -----------------------------------------------------------

function idb(mode, f) {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open(DB, 1);
    open.onupgradeneeded = () => open.result.createObjectStore(STORE);
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const tx = open.result.transaction(STORE, mode);
      const req = f(tx.objectStore(STORE));
      tx.oncomplete = () => { open.result.close(); resolve(req?.result); };
      tx.onerror = () => { open.result.close(); reject(tx.error); };
    };
  });
}

const b64 = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes)));
const hex = bytes => [...new Uint8Array(bytes)].map(b => b.toString(16).padStart(2, '0')).join('');

// Whether this browser can sign in at all: Ed25519 in WebCrypto (Safari 17,
// Chrome 137, Firefox 129) and IndexedDB.
export async function supported() {
  if (!globalThis.crypto?.subtle || !globalThis.indexedDB) return false;
  try {
    await crypto.subtle.generateKey({ name: 'Ed25519' }, false, ['sign', 'verify']);
    return true;
  } catch {
    return false;
  }
}

let keyP = null;

// This browser's key, {pair, key (base64 public key), device (its id, as
// the API names it: sha256 of the key, 32 hex digits)}, or null before
// sign-in. make: create it if there is none.
export function deviceKey({ make = false } = {}) {
  if (keyP && !make) return keyP;
  keyP = (async () => {
    let pair = await idb('readonly', s => s.get('device')).catch(() => null);
    if (!pair && make) {
      pair = await crypto.subtle.generateKey({ name: 'Ed25519' }, false, ['sign', 'verify']);
      await idb('readwrite', s => s.put(pair, 'device'));
    }
    if (!pair) return null;
    const raw = await crypto.subtle.exportKey('raw', pair.publicKey);
    const device = hex(await crypto.subtle.digest('SHA-256', raw)).slice(0, 32);
    return { pair, key: b64(raw), device };
  })();
  return keyP;
}

// The code the phone takes: the device's first 8 hex digits, as A3F9-12BC.
export const linkCode = device => `${device.slice(0, 4)}-${device.slice(4, 8)}`.toUpperCase();

// --- Calls -------------------------------------------------------------

// A refusal from the API (a 4xx with its {error}), as opposed to not
// reaching it at all.
export class Refused extends Error {}

// POST a signed body to an /app route: the reply, or Refused, or another
// error when the API can't be reached in time.
export async function call(route, fields = {}) {
  const k = await deviceKey();
  if (!k) throw new Refused('not signed in');
  const body = new TextEncoder().encode(JSON.stringify({ key: k.key, ...fields }));
  const sig = await crypto.subtle.sign({ name: 'Ed25519' }, k.pair.privateKey, body);
  const r = await fetch(API + route, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Signature': b64(sig) },
    body,
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  const reply = await r.json().catch(() => ({}));
  if (r.status >= 400 && r.status < 500 && r.status !== 429) throw new Refused(reply.error || `refused (${r.status})`);
  if (!r.ok) throw new Error(reply.error || `the API answered ${r.status}`);
  if (reply.state?.account !== undefined) remember(reply.state.account);
  return reply;
}

// --- The account -------------------------------------------------------

function remember(account) {
  localStorage.setItem(ACCOUNT, JSON.stringify(account ?? null));
}

// The account as last heard, at once: {name, status: pending | linked |
// refused | expired, why} or null (never asked).
export function lastAccount() {
  try {
    return JSON.parse(localStorage.getItem(ACCOUNT) || 'null');
  } catch {
    return null;
  }
}

// The account as the API has it now (the apps' plain refresh), or the last
// known one when the API can't be reached.
export async function refresh() {
  if (!(await deviceKey())) return null;
  try {
    return (await call('/app/events', { events: [] })).state?.account ?? null;
  } catch {
    return lastAccount();
  }
}

// What the browser says about itself with its ask, for the admin room.
function about() {
  const ua = navigator.userAgent;
  const browser = /Edg\//.test(ua) ? 'Edge' : /Firefox\//.test(ua) ? 'Firefox'
    : /Chrome\//.test(ua) ? 'Chrome' : /Safari\//.test(ua) ? 'Safari' : 'a browser';
  const os = /iPhone|iPad/.test(ua) ? 'iOS' : /Android/.test(ua) ? 'Android' : /Mac OS X/.test(ua) ? 'macOS'
    : /Windows/.test(ua) ? 'Windows' : /Linux/.test(ua) ? 'Linux' : null;
  return { model: browser, ...(os ? { os } : {}), via: location.hostname };
}

// Ask to be rider on this browser: makes the key when there is none. The
// account after asking (pending until the phone or an admin says yes).
export async function signIn(rider) {
  await deviceKey({ make: true });
  const reply = await call('/app/events', { events: [], claim: rider, kind: 'browser', ...about() });
  return reply.state?.account ?? null;
}

// Forget this browser's key and everything kept for it. The device stays
// on the server until it's unlinked there (the bot's !unlink).
export async function signOut() {
  await idb('readwrite', s => s.delete('device')).catch(() => {});
  keyP = null;
  for (const k of [ACCOUNT, OUTBOX, PENDING, EDITS]) localStorage.removeItem(k);
}

// Whether this browser may change rider's runs: linked as that rider.
export function canEdit(account, rider) {
  return account?.status === 'linked' && account?.name === rider;
}

// --- The outbox --------------------------------------------------------

function readList(name) {
  try {
    return JSON.parse(localStorage.getItem(name) || '[]');
  } catch {
    return [];
  }
}

const outbox = () => readList(OUTBOX);

// Send each change still waiting, oldest first; a refusal drops it (and
// says why through its onRefused), anything else keeps it for next time.
// Changes queued while a flush runs go out in the same flush.
let flushing = null;
const refusedBy = new Map(); // item id -> onRefused, for this page's sends
export function flush(onRefused = () => {}) {
  flushing ??= (async () => {
    const tried = new Set();
    let item;
    while ((item = outbox().find(i => !tried.has(i.id)))) {
      tried.add(item.id);
      try {
        await call(item.route, item.fields);
      } catch (e) {
        if (!(e instanceof Refused)) break;
        (refusedBy.get(item.id) ?? onRefused)(item, e.message);
      }
      refusedBy.delete(item.id);
      localStorage.setItem(OUTBOX, JSON.stringify(outbox().filter(i => i.id !== item.id)));
    }
  })().finally(() => { flushing = null; });
  return flushing;
}

// Queue a change and try to send it now.
export function send(route, fields, onRefused) {
  const item = { id: crypto.randomUUID(), route, fields, at: Date.now() };
  localStorage.setItem(OUTBOX, JSON.stringify([...outbox(), item]));
  if (onRefused) refusedBy.set(item.id, onRefused);
  return flush();
}

// --- A run's gear ------------------------------------------------------

// How long a change shows as on its way before the published runs.csv is
// trusted again: the bot publishes within minutes.
const PENDING_FOR_MS = 60 * 60 * 1000;

// Changes asked for that the published data may not show yet:
// {run: {kind: name}}.
export function pendingGear() {
  const now = Date.now();
  const out = {};
  for (const p of readList(PENDING)) {
    if (now - p.at < PENDING_FOR_MS) (out[p.run] ??= {})[p.kind] = p.name;
  }
  return out;
}

// Set a run's gear (kind: foil, board, ...; name as !gear takes it, a
// piece of a name, "new <name>" or "unspecified"). Shown at once as on its
// way; the bot does it and the site shows it once published.
export function setRunGear(run, kind, name, onRefused) {
  const list = readList(PENDING).filter(p => !(p.run === run && p.kind === kind) && Date.now() - p.at < PENDING_FOR_MS);
  localStorage.setItem(PENDING, JSON.stringify([...list, { run, kind, name, at: Date.now() }]));
  return send('/app/run-gear', { run, kind, name }, (item, why) => {
    localStorage.setItem(PENDING, JSON.stringify(readList(PENDING).filter(p => !(p.run === run && p.kind === kind))));
    onRefused?.(item, why);
  });
}

// --- A run's trim and top speed (dwp #112) -------------------------------

// Edits asked for on run that the published data may not show yet:
// {trim: {action, start?, end?}, glitch: {action, at?}}.
export function pendingEdits(run) {
  const now = Date.now();
  const out = {};
  for (const p of readList(EDITS)) {
    if (p.run === run && now - p.at < PENDING_FOR_MS) out[p.what] = p.fields;
  }
  return out;
}

const ROUTES = { trim: '/app/trim', glitch: '/app/glitch', split: '/app/split' };

// Ask for an edit of run (what: trim, glitch or split; fields as its route takes
// them, e.g. {action: 'set', start, end}). Shown at once as on its way;
// the bot does it and the site shows it once published.
export function editRun(run, what, fields, onRefused) {
  const keep = p => !(p.run === run && p.what === what) && Date.now() - p.at < PENDING_FOR_MS;
  localStorage.setItem(EDITS, JSON.stringify([...readList(EDITS).filter(keep), { run, what, fields, at: Date.now() }]));
  return send(ROUTES[what], { run, ...fields }, (item, why) => {
    localStorage.setItem(EDITS, JSON.stringify(readList(EDITS).filter(keep)));
    onRefused?.(item, why);
  });
}
