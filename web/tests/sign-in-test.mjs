#!/usr/bin/env node
// sign-in.js's outbox (dwp #228): what it sends, and what a refusal of it
// drops. Only a refusal that names one edit ("edits[i]: why", as dwp-api's
// API.Edits parseEdits words it) drops that edit; a body too big for the API
// (a 413) is sent in half, and a refusal that names none — the device isn't
// linked to a rider yet — keeps them all to send again later, as the apps
// keep theirs (Edits.swift, Edits.kt).
//
//   node tests/sign-in-test.mjs
//
// The browser's globals are set before the component is imported, so it is
// imported after them. A key that stands in for a real one keeps this off the
// node version's WebCrypto, which has no Ed25519 in every version this runs
// on; nothing here verifies a signature.

import assert from 'node:assert';

const stored = new Map();
globalThis.localStorage = {
  getItem: k => (stored.has(k) ? stored.get(k) : null),
  setItem: (k, v) => stored.set(k, String(v)),
  removeItem: k => stored.delete(k),
};
// crypto is a getter on the global, so it has to be defined over.
Object.defineProperty(globalThis, 'crypto', {
  configurable: true,
  value: {
    subtle: {
      generateKey: async () => ({ publicKey: {}, privateKey: {} }),
      exportKey: async () => new Uint8Array(32).fill(7),
      digest: async () => new Uint8Array(32).fill(3),
      sign: async () => new Uint8Array(64),
    },
    randomUUID: (() => { let n = 0; return () => `00000000-0000-4000-8000-${String(++n).padStart(12, '0')}`; })(),
  },
});
globalThis.indexedDB = {
  open() {
    const req = {};
    const objectStore = { get: k => ({ result: k === 'device' ? { publicKey: {}, privateKey: {} } : undefined }) };
    setTimeout(() => {
      req.result = {
        close() {},
        transaction: () => {
          const tx = { oncomplete: null, onerror: null, objectStore: () => objectStore };
          setTimeout(() => tx.oncomplete?.(), 0); // after idb has set it
          return tx;
        },
      };
      req.onsuccess?.();
    }, 0);
    return req;
  },
};

const { refusalsIn, flush } = await import('../lib/components/sign-in.js');

const LIMIT = 64 * 1024; // API.Edits maxBody: a body over it is a 413
let asked = []; // the batches sent, oldest first
let told = []; // the refusals the page was told of
let answer = () => ({ status: 200, body: {} }); // what /app/edits answers, per case
globalThis.fetch = async (url, init) => {
  const body = new TextDecoder().decode(init.body); // call() sends bytes
  const edits = JSON.parse(body).edits;
  asked.push(edits.length);
  const a = answer(new TextEncoder().encode(body).length, edits);
  return { status: a.status, ok: a.status < 400, json: async () => a.body };
};

// Edits waiting in the outbox, as sendEdits would have left them: queued here
// rather than through sendEdits, which would also start a minute's tick.
const outbox = () => JSON.parse(stored.get('dwp-outbox') ?? '[]');
const queue = (n, note = '') => {
  const items = [];
  for (let i = 0; i < n; i++) {
    const id = crypto.randomUUID();
    items.push({ id, edit: { id, subject: 'run', run: 'r1', field: 'pin:x', from: null, to: { note } }, at: Date.now() });
  }
  stored.set('dwp-outbox', JSON.stringify(items));
  return items;
};
const acked = (bytes, batch) => (bytes > LIMIT
  ? { status: 413, body: { error: 'body size' } }
  : { status: 200, body: { acked: batch.map(e => e.id) } });

// --- What a refusal of a batch drops ---------------------------------------

const edits = [0, 1, 2].map(i => ({ id: `edit-${i}`, edit: { id: `edit-${i}`, field: 'trim', to: null } }));

// The one it names, and only that one, with the reason it gives.
assert.deepEqual(refusalsIn('edits[2]: from and to are at most 2048 bytes', edits),
  [{ id: 'edit-2', error: 'from and to are at most 2048 bytes' }]);
assert.deepEqual(refusalsIn('edits[0]: id is a UUID', edits), [{ id: 'edit-0', error: 'id is a UUID' }]);

// A refusal that names none: kept, and sent again later. Each of these is
// what dwp-api answers a batch with when the trouble isn't one edit — the
// first of them whenever a browser edits before its phone links it
// (api/src/Store/Edits.hs acceptEdits).
for (const why of [
  "this device isn't linked to a rider yet",
  'bad signature',
  'key must be a 32-byte Ed25519 public key',
  'body must be {key, edits}',
  'edits is a list of 1 to 50 edits',
]) {
  assert.deepEqual(refusalsIn(why, edits), [], `a refusal of none of them drops nothing: ${why}`);
}

// An index that isn't in this batch names nothing here either.
assert.deepEqual(refusalsIn('edits[7]: not an object', edits), []);

// --- A body too big for the API is sent in half, not stuck for good --------

// 40 pin edits with 2 KB notes are over the limit as one batch, and go once
// there are half as many.
answer = acked;
asked = [];
queue(40, 'x'.repeat(2000));
await flush();
assert.deepEqual(asked, [40, 20, 20], `the whole batch, then half of it: ${asked}`);
assert.equal(outbox().length, 0, 'all 40 went');

// --- One edit too big on its own is refused, and the rest go together ------

// Half of three is one, which is still too big: that edit can never go, so
// it is refused and the other two go as a whole batch, not one at a time.
answer = acked;
asked = [];
told = [];
const big = queue(3);
stored.set('dwp-outbox', JSON.stringify([
  { ...big[0], edit: { ...big[0].edit, to: { note: 'x'.repeat(70 * 1024) } } },
  ...big.slice(1),
]));
flush((item, why) => told.push(why));
await flush();
assert.deepEqual(asked, [3, 1, 2], `halved to the one that was too big, then a whole batch: ${asked}`);
assert.deepEqual(told, ['this change is too big to send'], `the rider is told: ${JSON.stringify(told)}`);
assert.equal(outbox().length, 0, 'the two that could go are gone');

// --- A refusal that names one edit doesn't hold up the others -------------

let calls = 0; // the first call refuses one edit, the next acks the rest
answer = (bytes, batch) => (++calls === 1
  ? { status: 400, body: { error: 'edits[1]: the field is not one' } }
  : { status: 200, body: { acked: batch.map(e => e.id) } });
asked = [];
told = [];
calls = 0;
queue(4);
await flush();
assert.deepEqual(asked, [4, 3], `the rest of the batch went at once: ${asked}`);
assert.deepEqual(told, ['the field is not one'], `only the named edit is told: ${JSON.stringify(told)}`);

// --- A refusal that names none keeps them all ------------------------------

answer = () => ({ status: 400, body: { error: "this device isn't linked to a rider yet" } });
queue(3);
asked = [];
await flush();
assert.equal(outbox().length, 3, 'kept, to be sent again later');

console.log('sign-in ok');