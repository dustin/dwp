// The Edits list's rows (dwp #175): how each went, in words, and whether
// a conflict still offers "Use mine". The same rule as the apps' EditRow
// (DwpFeed Edits.swift, shared feed/Edits.kt): testcases/edit-rows.json.

const STILL = new Set(['waiting', 'queued', 'applied', 'same']);

// Whether a conflict has been replaced: a later edit (made after it) of the
// same field of the same run is waiting, queued, done or already so.
// rows: the list, any order ({field, run, made, state}).
export function replaced(e, rows) {
  return e.state === 'conflict' && rows.some(o => o !== e && o.field === e.field && (o.run ?? null) === (e.run ?? null)
    && o.made > e.made && STILL.has(o.state));
}

const clock = t => new Date(t * 1000).toLocaleTimeString('en-US', { timeZone: 'Pacific/Honolulu', hourCycle: 'h23' });

// A value as the list says it; a pin field's as the pin: icon, title, time.
export function text(v, field = '') {
  if (field.startsWith('pin:')) {
    if (v == null) return 'gone';
    if (v.deleted) return 'deleted';
    return [v.icon || '📍', v.note, v.t != null ? `at ${clock(v.t)}` : null].filter(Boolean).join(' ');
  }
  return v === undefined ? '?' : v === null ? 'none' : typeof v === 'boolean' ? (v ? 'yes' : 'no')
    : Array.isArray(v) ? v.join(', ') : typeof v === 'object' ? (v.name ?? '…') : String(v);
}

// How it went, in words. rows: the whole list, to tell a replaced conflict.
export function outcome(e, rows = []) {
  switch (e.state) {
    case 'waiting': return 'Waiting to send';
    case 'queued': return 'Sent, waiting for the server';
    case 'applied': return 'Done';
    case 'same': return 'Already that';
    case 'conflict': return replaced(e, rows) ? 'Replaced by a later edit' : `Not changed: it's ${text(e.current, e.field)} now`;
    case 'refused': return `Not done${e.why ? `: ${e.why}` : ''}`;
    case 'failed': return `Failed${e.why ? `: ${e.why}` : ''}`;
    default: return e.state;
  }
}

// For a conflict not yet replaced: the same change, from what it is now ("Use mine").
export function again(e, rows = []) {
  return e.state === 'conflict' && !replaced(e, rows)
    ? { ...(e.run ? { run: e.run } : {}), field: e.field, from: e.current ?? null, to: e.to } : null;
}
