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

import { again, outcome, replaced, text } from './edit-rows.js';

const API = 'https://api.downwind.pro';
const TIMEOUT_MS = 6000;
const DB = 'dwp-sign-in';
const STORE = 'keys';
const ACCOUNT = 'dwp-account';
const OUTBOX = 'dwp-outbox';
const PENDING = 'dwp-pending-gear';
const EDITS = 'dwp-pending-edits';
const SENT = 'dwp-sent-edits';
const DELETED = 'dwp-deleted-runs';
const UNITS_UNSENT = 'dwp-units-unsent';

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
// reaching it at all. status is what it answered with, for the ones a
// refusal's words don't say (a 413 for a body that's too big).
export class Refused extends Error {
  constructor(why, status) {
    super(why);
    this.status = status;
  }
}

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
  if (r.status >= 400 && r.status < 500 && r.status !== 429) throw new Refused(reply.error || `refused (${r.status})`, r.status);
  if (!r.ok) throw new Error(reply.error || `the API answered ${r.status}`);
  if (reply.state?.account !== undefined) remember(reply.state.account);
  if (Array.isArray(reply.state?.edits)) localStorage.setItem(SENT, JSON.stringify(reply.state.edits));
  if (route !== '/app/units') followUnits(reply.state).catch(() => {});
  return reply;
}

// --- Display units (dwp #255) ------------------------------------------

// A linked browser reads in its person's units: what the API keeps is
// taken here for the next page (this one stays as it was drawn). A choice
// this browser made that hasn't reached the API yet goes first, and so
// does one made before signing in, when the person has none of their own
// (units_set false: dwp #258, since defaults they picked elsewhere read
// the same as none). (units.js is loaded only then: it brings d3 with it.)
async function followUnits(state) {
  if (!state?.units || state.account?.status !== 'linked') return;
  const { isDefault, load, save } = await import('./units.js');
  const unsent = localStorage.getItem(UNITS_UNSENT);
  const here = load();
  if (unsent || (state.units_set === false && !isDefault(here))) {
    sendUnits(unsent ? JSON.parse(unsent) : here);
    return;
  }
  save(state.units, { reload: false });
}

function sendUnits(units) {
  localStorage.setItem(UNITS_UNSENT, JSON.stringify(units));
  return call('/app/units', { units })
    .then(() => localStorage.removeItem(UNITS_UNSENT))
    .catch(e => { if (e instanceof Refused) localStorage.removeItem(UNITS_UNSENT); });
}

// The Units page's onSave: sends the choice on for a signed-in browser,
// waiting at most a moment so the page's reload isn't held up. What
// doesn't get there in time goes with a later call.
export function saveUnits(units) {
  if (lastAccount()?.status !== 'linked') return Promise.resolve();
  return Promise.race([sendUnits(units), new Promise(r => setTimeout(r, 1500))]);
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
  for (const k of [ACCOUNT, OUTBOX, PENDING, EDITS, SENT, UNITS_UNSENT]) localStorage.removeItem(k);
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
const dropFromOutbox = ids => localStorage.setItem(OUTBOX, JSON.stringify(outbox().filter(i => !ids.has(i.id))));

// What a refusal of a batch of edits drops: the one it names ("edits[i]:
// why"), and only that one. A refusal that names none — this device isn't
// linked to a rider yet, a bad signature, a body that isn't one — is about
// none of them, so nothing is dropped and they're sent again later, as the
// apps keep theirs (Edits.swift, Edits.kt).
export function refusalsIn(message, edits) {
  const [, i, why] = message.match(/^edits\[(\d+)\]: (.*)$/) ?? [];
  if (i === undefined) return [];
  const one = edits[+i];
  return one ? [{ id: one.id, error: why ?? message }] : [];
}

// Send what's waiting, oldest first. Edits (dwp #175) go to /app/edits;
// dwp-api acks each once, however often it's sent. A refusal drops a change
// and says why; no answer keeps it for next time. Items from before edits
// ({route, fields}) still go one by one to their own routes. Changes queued
// while a flush runs go out in the same flush.
const BATCH = 50; // what dwp-api takes at once (API.Edits maxBatch)
let flushing = null;
const refusedBy = new Map(); // item id -> onRefused, for this page's sends
// Who a refusal is told to: the callback this page queued the edit with, and
// the page's own — what watch or flush was last given — for an edit left
// over from an earlier page, sent by a flush nobody asked for. Read when a
// refusal comes, so one set while a flush runs is used by it.
let defaultRefused = () => {};
const tellRefused = (item, why) => (refusedBy.get(item.id) ?? defaultRefused)(item, why);

export function flush(onRefused) {
  if (onRefused) defaultRefused = onRefused;
  flushing ??= (async () => {
    // How many go at once. A from or a to is at most 2 KB (API.Edits
    // maxValue) and the body at most 64 KB, so a batch of pin edits with
    // descriptions can be too much: a 413 halves what was just sent, as
    // LiveSender halves its own (dwp #228), down to one that is too big on
    // its own and can never go — that one is refused, and the rest go on.
    let at = BATCH;
    for (;;) {
      const edits = outbox().filter(i => i.edit).slice(0, at);
      if (!edits.length) break;
      let reply;
      try {
        reply = await call('/app/edits', { edits: edits.map(i => i.edit) });
      } catch (e) {
        if (!(e instanceof Refused)) return;
        if (e.status === 413) {
          if (edits.length > 1) {
            at = Math.max(1, edits.length >> 1);
            continue; // not dropped: half of them, at once
          }
          tellRefused(edits[0], 'this change is too big to send');
          refusedBy.delete(edits[0].id);
          forgetPending(edits[0].id);
          dropFromOutbox(new Set([edits[0].id]));
          // That edit was too big, not the batch: take a whole one again.
          at = BATCH;
          continue;
        }
        // A refusal that names none of them keeps them all and stops the
        // flush here: the batch goes again on the next send, not in this one.
        const bad = refusalsIn(e.message, edits);
        if (!bad.length) return;
        reply = { acked: [], refused: bad };
      }
      const gone = new Set([...(reply.acked ?? []), ...(reply.refused ?? []).map(r => r.id)]);
      for (const r of reply.refused ?? []) {
        const item = edits.find(i => i.id === r.id);
        if (item) tellRefused(item, r.error);
        refusedBy.delete(r.id);
        forgetPending(r.id);
      }
      for (const id of reply.acked ?? []) refusedBy.delete(id);
      // Only what moved leaves the outbox, so the rest of the batch goes
      // again at once rather than waiting for the next send.
      dropFromOutbox(gone);
      if (!gone.size) return; // nothing moved: try again later
    }
    const tried = new Set();
    let item;
    while ((item = outbox().find(i => i.route && !tried.has(i.id)))) {
      tried.add(item.id);
      try {
        await call(item.route, item.fields);
      } catch (e) {
        if (!(e instanceof Refused)) break;
        tellRefused(item, e.message);
      }
      refusedBy.delete(item.id);
      dropFromOutbox(new Set([item.id]));
    }
  })().finally(() => { flushing = null; });
  return flushing;
}

// Queue edits ({subject?, run?, field, from?, to}; from left out when this
// page can't know it) and try to send them now. Their ids, as kept. The
// subject (what it's of: run, gear or rider) is the run's when there's a run.
export function sendEdits(edits, onRefused) {
  const made = Date.now() / 1000;
  const items = edits.map(e => {
    const id = crypto.randomUUID();
    const subject = e.subject ?? (e.run ? 'run' : e.field.split(':')[0] === 'gear-item' ? 'gear' : 'rider');
    return { id, edit: { id, subject, ...e, made }, at: Date.now() };
  });
  localStorage.setItem(OUTBOX, JSON.stringify([...outbox(), ...items]));
  if (onRefused) for (const i of items) refusedBy.set(i.id, onRefused);
  startTicking();
  flush();
  return items.map(i => i.id);
}

// --- Sending what waits (dwp #228) --------------------------------------
// A change made offline waits in the outbox until something sends it again.
// Only a page load used to: the browser coming back online, its tab being
// looked at, and a tick while anything waits do it too now, as the apps do
// (Edits.swift, Edits.kt). None of it waits on the network.

const FLUSH_MS = 60 * 1000;
let ticking = null;
let watching = false;

// Nothing waits: don't keep a timer for it.
function tick() {
  if (outbox().length) flush();
  else stopTicking();
}

function startTicking() {
  ticking ??= setInterval(tick, FLUSH_MS);
}

function stopTicking() {
  clearInterval(ticking);
  ticking = null;
}

// Send what waits when the browser comes back or its tab is looked at again,
// and every minute while the outbox has edits. onRefused is who a refusal is
// told to when nothing on this page asked for the send. Call once on a page
// that edits; the sends it starts are the same however often it's called.
export function watch(onRefused) {
  if (onRefused) defaultRefused = onRefused;
  if (watching) return;
  watching = true;
  const back = () => { if (navigator.onLine && !document.hidden) flush(); };
  addEventListener('online', back);
  document.addEventListener('visibilitychange', back);
  if (outbox().length) startTicking();
}

// --- What became of the rider's edits ----------------------------------

const sent = () => readList(SENT);
const UNDONE = new Set(['conflict', 'refused', 'failed']);

// Whether an edit came to nothing (so what it changes shouldn't show).
function undone(id) {
  return UNDONE.has(sent().find(e => e.id === id)?.state);
}

// A refused edit's pending change goes at once.
function forgetPending(id) {
  for (const name of [PENDING, EDITS]) {
    localStorage.setItem(name, JSON.stringify(readList(name).filter(p => !(p.ids ?? []).includes(id))));
  }
}

const cap = s => s.charAt(0).toUpperCase() + s.slice(1);

// What an edit changes, in words: "Foil: Orca 685 → Spitfire 1180".
function what(e) {
  const [name, of = ''] = e.field.split(/:(.*)/);
  const clock = t => new Date(t * 1000).toLocaleTimeString('en-US', { timeZone: 'Pacific/Honolulu', hour12: false });
  switch (name) {
    case 'activity': return `Activity: ${text(e.from)} → ${text(e.to)}`;
    case 'downwind': return e.to ? 'Downwind' : 'Not downwind';
    case 'gear': return `${cap(of)}: ${text(e.from)} → ${text(e.to)}`;
    case 'trim': return e.to === 'auto' ? 'Auto trim' : e.to === null ? 'Undo trim'
      : `Trim to ${e.to.start ? clock(e.to.start) : 'the start'}–${e.to.end ? clock(e.to.end) : 'the end'}`;
    case 'glitch': return `${e.to ? 'Drop' : 'Put back'} the top speed reading at ${clock(+of)}`;
    case 'split': return e.to ? `Split at ${clock(e.to.at)}` : 'Split';
    case 'join': return 'Join the next part back on';
    case 'deleted': return e.to ? 'Delete the run' : 'Bring the run back';
    case 'pin': {
      const to = e.to ?? {};
      if (!e.from) return `Add a ${to.icon ?? 'pin'}${to.on_track ? ' on the track' : ''} at ${clock(to.t)}${to.note ? `: ${to.note}` : ''}`;
      if (to.deleted === true) return 'Delete a pin';
      if (to.deleted === false) return 'Put a pin back';
      const parts = [];
      if ('on_track' in to) parts.push(to.on_track ? 'put a pin on the track' : 'take a pin off the track');
      if ('t' in to) parts.push(`move a pin to ${clock(to.t)}`);
      if ('note' in to) parts.push(to.note ? `title "${to.note}"` : 'no title');
      if ('icon' in to) parts.push(`icon ${to.icon || '📍'}`);
      if ('description' in to) parts.push(to.description ? 'new description' : 'no description');
      return cap(parts.join(', ') || 'Pin');
    }
    case 'gear-item': {
      const to = e.to ?? {};
      if (!e.from) return `New ${of}: ${to.name ?? ''}`;
      const parts = [];
      if (to.name && to.name !== e.from.name) parts.push(`renamed ${to.name}`);
      if (typeof to.retired === 'boolean') parts.push(to.retired ? 'retired' : 'back in use');
      if (to.for) parts.push("what it's for");
      return `${e.from.name}: ${parts.join(', ')}`;
    }
    default: return e.field;
  }
}

// The rider's edits (of run and the runs split off it or joined to it, when
// given), waiting first, then as dwp-api last said, newest first: {id,
// what, outcome, state, made, mine, replaced, again}. again: for a conflict no later
// edit has replaced, the same change from what it is now ("Use mine").
export function editHistory(run) {
  const of = e => !run || e.run === run || e.to?.run === run || e.from?.with === run;
  const waiting = outbox().filter(i => i.edit && of(i.edit)).reverse().map(i => ({ ...i.edit, id: i.id, state: 'waiting', mine: true }));
  const known = new Set(waiting.map(w => w.id));
  const all = [...waiting, ...sent().filter(e => of(e) && !known.has(e.id))];
  return all.map(e => ({ id: e.id, what: what(e), outcome: outcome(e, all), state: e.state, made: e.made, mine: e.mine,
    replaced: replaced(e, all), again: again(e, all) }));
}

// --- A run's gear ------------------------------------------------------

// How long a change shows as on its way before the published runs.csv is
// trusted again: the bot publishes within minutes.
const PENDING_FOR_MS = 60 * 60 * 1000;
const live = p => Date.now() - p.at < PENDING_FOR_MS && !(p.ids ?? []).some(undone);

// Changes asked for that the published data may not show yet:
// {run: {kind: name}}.
export function pendingGear() {
  const out = {};
  for (const p of readList(PENDING)) {
    if (live(p)) (out[p.run] ??= {})[p.kind] = p.name;
  }
  return out;
}

// Set a run's gear (kind: foil, board, ...; name as it is, "new <name>" or
// "unspecified"), from what it was (null for none; undefined when this page
// can't be sure). Shown at once as on its way; the bot does it and the site
// shows it once published.
export function setRunGear(run, kind, name, onRefused, from) {
  const to = name === 'unspecified' ? null : name.replace(/^new /, '');
  const ids = sendEdits([{ run, field: `gear:${kind}`, ...(from === undefined ? {} : { from }), to }], onRefused);
  const list = readList(PENDING).filter(p => !(p.run === run && p.kind === kind) && Date.now() - p.at < PENDING_FOR_MS);
  localStorage.setItem(PENDING, JSON.stringify([...list, { run, kind, name, at: Date.now(), ids }]));
  return flushing ?? Promise.resolve();
}

// --- A run's trim, top speed and split (dwp #112, #148) -------------------

// Edits asked for on run that the published data may not show yet:
// {trim: {action, start?, end?}, glitch: {action, at?}, split: {action, at?}}.
export function pendingEdits(run) {
  const out = {};
  for (const p of readList(EDITS)) {
    if (p.run === run && live(p)) out[p.what] = p.fields;
  }
  return out;
}

// The edits for an ask of run. was: what the page shows now, as run.json
// has it: trim ({start_tsi, end_tsi}) for a trim, dropped ([[t, km/h]]) to
// put readings back.
function editsFor(run, what, fields, was) {
  const ends = t => ({ start: t?.start_tsi ?? null, end: t?.end_tsi ?? null });
  switch (`${what} ${fields.action}`) {
    case 'trim set': return [{ run, field: 'trim', from: ends(was), to: { start: fields.start, end: fields.end } }];
    case 'trim auto': return [{ run, field: 'trim', from: ends(was), to: 'auto' }];
    case 'trim undo': return [{ run, field: 'trim', from: ends(was), to: null }];
    case 'glitch drop': return [{ run, field: `glitch:${Math.round(fields.at)}`, from: false, to: true }];
    case 'glitch restore': return (was ?? []).map(([t]) => ({ run, field: `glitch:${Math.round(t)}`, from: true, to: false }));
    case 'split split': return [{ run, field: 'split', from: null, to: { at: fields.at, run: crypto.randomUUID() } }];
    case 'split join': return [{ run, field: 'join', from: { with: fields.with }, to: null }];
    case 'activity set': return [{ run, field: 'activity', ...(was === undefined ? {} : { from: was }), to: fields.to }];
    case 'downwind set': return [{ run, field: 'downwind', from: was, to: fields.to }];
    default: throw new Error(`no such edit: ${what} ${fields.action}`);
  }
}

// Ask for an edit of run (what: trim, glitch, split, activity or downwind; fields e.g.
// {action: 'set', start, end}, {action: 'join', with}; was as editsFor
// takes it). Shown at once as on its way; the bot does it and the site
// shows it once published.
export function editRun(run, what, fields, onRefused, was) {
  const ids = sendEdits(editsFor(run, what, fields, was), onRefused);
  const keep = p => !(p.run === run && p.what === what) && Date.now() - p.at < PENDING_FOR_MS;
  localStorage.setItem(EDITS, JSON.stringify([...readList(EDITS).filter(keep), { run, what, fields, at: Date.now(), ids }]));
  return flushing ?? Promise.resolve();
}

// Save a run's pins (dwp #192): edits as pinsPanel makes them ([{field,
// from, to}]); pins, the panel's pins as saved, show as on their way until
// the next publish.
export function editPins(run, edits, pins, onRefused) {
  const ids = sendEdits(edits.map(e => ({ run, ...e })), onRefused);
  const keep = p => !(p.run === run && p.what === 'pins') && Date.now() - p.at < PENDING_FOR_MS;
  localStorage.setItem(EDITS, JSON.stringify([...readList(EDITS).filter(keep), { run, what: 'pins', fields: pins, at: Date.now(), ids }]));
  return flushing ?? Promise.resolve();
}

// Delete a run (the deleted field). This browser keeps it as recently
// deleted, with summary ({label, km, sec}: what the list shows), for
// DELETED_FOR_MS, so it can be brought back: restoreRun imports its upload
// again, as a new run with its gear and recorded pins but without later
// trims, glitch fixes, activity or pin edits.
const DELETED_FOR_MS = 30 * 24 * 60 * 60 * 1000;
export function recentlyDeleted() {
  return readList(DELETED).filter(d => Date.now() - d.at < DELETED_FOR_MS).sort((a, b) => b.at - a.at);
}
export function deleteRun(run, summary, onRefused) {
  sendEdits([{ run, field: 'deleted', from: false, to: true }], onRefused);
  localStorage.setItem(DELETED, JSON.stringify([...recentlyDeleted().filter(d => d.run !== run), { run, ...summary, at: Date.now() }]));
  return flushing ?? Promise.resolve();
}
export function restoreRun(run, onRefused) {
  sendEdits([{ run, field: 'deleted', from: true, to: false }], onRefused);
  localStorage.setItem(DELETED, JSON.stringify(recentlyDeleted().filter(d => d.run !== run)));
  return flushing ?? Promise.resolve();
}

// "Use mine" on a conflict: the same change again, from what it is now.
export function sendAgain(edit, onRefused) {
  sendEdits([edit], onRefused);
  return flushing ?? Promise.resolve();
}
