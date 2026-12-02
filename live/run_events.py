"""Run plans and ratings from the watch and phone apps: who's going, who
went, how it was. The apps send signed events to dwp-api (api/v1/events),
which keeps them in an append-only SQLite log on aws1; live-wind reads the
log for the counts in live/watch/*.json, and db/run-events-sync copies it
into the dwp database (run_events, db/schema.sql) for longer-term use.

No sign-in: each install makes an Ed25519 key, signs every request with it,
and is known by a hash of its public key. One state per (person, run, kind),
the one with the highest seq that person sent, so late, repeated or
out-of-order deliveries all settle the same way.

A hidden person (people.hidden, set with dwp-people) is still stored and
synced, and their own app still shows what they said, but they're left out
of the counts everyone else sees.

A run is "YYYY-MM-DD/<spot>/HH": the HST day, the spot (kihei, maliko) and
the hour the run starts, so a second run that day is its own run.

    going {run, at: "HH:MM"}   plan to start then       } kind "plan"
    not-going {run}            cancel the plan          }
    went {run}                 did it                   } kind "outcome"
    didnt-go {run}             said going, didn't       }
    rate {run, score: 0-10}    how it was               } kind "rate"
"""

import base64
import hashlib
import json
import re
import sqlite3
from datetime import datetime, timedelta, timezone

HST = timezone(timedelta(hours=-10))
SPOTS = ("kihei", "maliko")
KIND = {"going": "plan", "not-going": "plan", "went": "outcome", "didnt-go": "outcome", "rate": "rate"}
RUN = re.compile(r"^(\d{4}-\d{2}-\d{2})/(" + "|".join(SPOTS) + r")/(\d{2})$")
CLOCK = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")
MAX_AGE = timedelta(days=2)  # older signed events are refused
MAX_AHEAD = timedelta(minutes=10)  # device clocks run a little fast
MAX_BATCH = 100
MAX_BODY = 64 * 1024

SCHEMA = """
PRAGMA journal_mode = WAL;
CREATE TABLE IF NOT EXISTS events(
  id INTEGER PRIMARY KEY AUTOINCREMENT,  -- log order; the sync reads after its last id
  person TEXT NOT NULL,                  -- hash of the device's public key
  seq INTEGER NOT NULL,                  -- the device's own counter
  ts TEXT NOT NULL,                      -- when the device made it (its clock)
  received TEXT NOT NULL,                -- when the server stored it
  cmd TEXT NOT NULL,
  run TEXT NOT NULL,
  at TEXT,                               -- going: HH:MM
  score INTEGER,                         -- rate: 0-10
  UNIQUE(person, seq)
);
CREATE INDEX IF NOT EXISTS events_run ON events(run);
CREATE TABLE IF NOT EXISTS people(       -- what we know about a person (dwp-people)
  person TEXT PRIMARY KEY,
  hidden INTEGER NOT NULL DEFAULT 0,     -- 1: left out of the public counts
  note TEXT,
  changed TEXT
);
"""


class Refused(Exception):
    """A request that's wrong in itself: the client shouldn't resend it."""


def connect(path, readonly=False):
    if readonly:
        db = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
    else:
        db = sqlite3.connect(path, timeout=10, isolation_level=None)
        db.executescript(SCHEMA)
        db.execute("PRAGMA synchronous = FULL")  # an ack means it's on disk
    db.row_factory = sqlite3.Row
    return db


def person_of(key_b64):
    raw = base64.b64decode(key_b64, validate=True)
    if len(raw) != 32:
        raise Refused("key must be a 32-byte Ed25519 public key")
    return hashlib.sha256(raw).hexdigest()[:32], raw


def verify(raw_key, body, sig_b64):
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    try:
        Ed25519PublicKey.from_public_bytes(raw_key).verify(base64.b64decode(sig_b64, validate=True), body)
    except (InvalidSignature, ValueError) as e:
        raise Refused("bad signature") from e


def _event(e, now):
    """Check one event; returns the row values or raises Refused."""
    if not isinstance(e, dict):
        raise Refused("an event is an object")
    cmd, run, seq = e.get("cmd"), e.get("run"), e.get("seq")
    if cmd not in KIND:
        raise Refused(f"unknown cmd {cmd!r}")
    if not isinstance(run, str) or not RUN.match(run):
        raise Refused(f"bad run {run!r}")
    if not isinstance(seq, int) or isinstance(seq, bool) or seq < 1:
        raise Refused("seq must be a positive integer")
    try:
        ts = datetime.fromisoformat(e["ts"])
    except (KeyError, TypeError, ValueError) as err:
        raise Refused("bad ts") from err
    if ts.tzinfo is None:
        raise Refused("ts needs an offset")
    if not now - MAX_AGE <= ts <= now + MAX_AHEAD:
        raise Refused("ts out of range")
    at = score = None
    if cmd == "going":
        at = e.get("at")
        if not isinstance(at, str) or not CLOCK.match(at):
            raise Refused("going needs at: HH:MM")
    if cmd == "rate":
        score = e.get("score")
        if not isinstance(score, int) or isinstance(score, bool) or not 0 <= score <= 10:
            raise Refused("rate needs score 0-10")
    return seq, ts.isoformat(timespec="seconds"), cmd, run, at, score


def accept(db, body, sig_b64, now=None):
    """Store a signed batch {key, events: [...]}. Returns {"acked": the
    highest seq the server holds for this key}. Raises Refused."""
    now = now or datetime.now(timezone.utc)
    if len(body) > MAX_BODY:
        raise Refused("too big")
    try:
        req = json.loads(body)
        person, raw = person_of(req["key"])
    except (ValueError, KeyError, TypeError) as e:
        raise Refused("body must be {key, events}") from e
    verify(raw, body, sig_b64 or "")
    events = req.get("events")
    if not isinstance(events, list) or len(events) > MAX_BATCH:
        raise Refused(f"events must be a list of at most {MAX_BATCH}")
    rows = [_event(e, now) for e in events]  # all or nothing
    received = now.astimezone(HST).isoformat(timespec="seconds")
    with db:
        db.execute("BEGIN IMMEDIATE")
        for seq, ts, cmd, run, at, score in rows:
            db.execute("INSERT OR IGNORE INTO events(person, seq, ts, received, cmd, run, at, score)"
                       " VALUES (?, ?, ?, ?, ?, ?, ?, ?)", (person, seq, ts, received, cmd, run, at, score))
    acked = db.execute("SELECT max(seq) FROM events WHERE person = ?", (person,)).fetchone()[0]
    return {"acked": acked or 0}


def after(db, last_id, limit=1000):
    """Events after id last_id, oldest first, for the sync."""
    return [dict(r) for r in db.execute(
        "SELECT * FROM events WHERE id > ? ORDER BY id LIMIT ?", (last_id, limit))]


def _has_people(db):
    # a read-only connection to a log made before the people table existed
    return db.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'people'").fetchone()


def current(db, runs_like, public=False):
    """Each person's latest state per (run, kind) for runs matching a LIKE
    pattern: [{person, run, kind, cmd, at, score}]. public leaves out
    hidden people."""
    q = "SELECT person, seq, cmd, run, at, score FROM events WHERE run LIKE ?"
    if public and _has_people(db):
        q += " AND person NOT IN (SELECT person FROM people WHERE hidden)"
    out = {}
    for r in db.execute(q + " ORDER BY seq", (runs_like,)):
        out[(r["person"], r["run"], KIND[r["cmd"]])] = dict(r)
    return list(out.values())


def counts(states, spot):
    """What the apps show for a spot's runs: {runs: [{run, hour, going:
    [{at, n}], went, didntGo, rated: {n, avg}}]}, by start hour."""
    by_run = {}
    for s in states:
        m = RUN.match(s["run"])
        if not m or m.group(2) != spot:
            continue
        r = by_run.setdefault(s["run"], {"run": s["run"], "hour": int(m.group(3)), "going": {},
                                         "went": 0, "didntGo": 0, "scores": []})
        if s["cmd"] == "going":
            r["going"][s["at"]] = r["going"].get(s["at"], 0) + 1
        elif s["cmd"] == "went":
            r["went"] += 1
        elif s["cmd"] == "didnt-go":
            r["didntGo"] += 1
        elif s["cmd"] == "rate":
            r["scores"].append(s["score"])
    runs = []
    for r in sorted(by_run.values(), key=lambda r: r["hour"]):
        scores = r.pop("scores")
        r["going"] = [{"at": at, "n": n} for at, n in sorted(r["going"].items())]
        r["rated"] = {"n": len(scores), "avg": round(sum(scores) / len(scores), 1)} if scores else None
        runs.append(r)
    return {"runs": runs}


def find_person(db, prefix):
    """The one person whose hash starts with prefix. Raises Refused."""
    if len(prefix) < 4:
        raise Refused("give at least 4 characters of the person")
    found = [r[0] for r in db.execute("SELECT DISTINCT person FROM events WHERE person LIKE ? || '%'",
                                      (prefix,))]
    if len(found) != 1:
        raise Refused(f"{len(found)} people match {prefix!r}")
    return found[0]


def set_hidden(db, person, hidden, note=None, now=None):
    changed = (now or datetime.now(timezone.utc)).astimezone(HST).isoformat(timespec="seconds")
    with db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("INSERT INTO people(person, hidden, note, changed) VALUES (?, ?, ?, ?)"
                   " ON CONFLICT(person) DO UPDATE SET hidden = excluded.hidden,"
                   " note = coalesce(excluded.note, note), changed = excluded.changed",
                   (person, int(hidden), note, changed))


def people(db, since):
    """Everyone who sent events received since an ISO time, latest first:
    [{person, first, last, n, runs, hidden, note}]."""
    return [dict(r) for r in db.execute(
        "SELECT person, min(received) AS first, max(received) AS last, count(*) AS n,"
        " group_concat(DISTINCT run) AS runs, coalesce(p.hidden, 0) AS hidden, p.note"
        " FROM events LEFT JOIN people p USING (person) GROUP BY person HAVING max(received) >= ? ORDER BY last DESC", (since,))]
