"""Run plans and ratings from the watch and phone apps: who's going, who
went, how it was. The apps send signed events to dwp-api (api/v1/events),
which keeps them in an append-only SQLite log on aws1; live-wind reads the
log for the counts in live/watch/*.json, and db/run-events-sync copies it
into the dwp database (run_events, db/schema.sql) for longer-term use.

No sign-in: each install makes an Ed25519 key, signs every request with it,
and is known by a hash of its public key. One state per (person, run, kind),
the one with the highest seq that person sent, so late, repeated or
out-of-order deliveries all settle the same way.

People (devices) and riders: an app can claim a name ({key, claim, events}),
which waits until a room admin links the device to that dwp rider with the
bot's !link (POST /v1/people); every ack says where the claim stands. A
rider's devices count once between them. A phone vouches for its paired
watch ({devices: [person]}), and the watch then follows the phone's link,
so linking the phone links both. A hidden person (!hide) is still
stored and synced, and their own app still shows what they said, but
they're left out of the counts everyone else sees.

A run is "YYYY-MM-DD/<spot>/HH": the HST day, the spot (kihei, maliko) and
the hour the run starts, so a second run that day is its own run.

    going {run, at: "HH:MM"}   plan to start then       } kind "plan"
    not-going {run}            cancel the plan          }
    went {run}                 did it                   } kind "outcome"
    didnt-go {run}             said going, didn't       }
    rate {run, score: 0-10}    how it was               } kind "rate"

Went is automatic (dwp #71): when a recorded run's live session (app_live)
has a spot and has gone on for WENT_AFTER, the server adds a went of its
own for the run its rider said they were going to that day at that spot
(the plan nearest the start), or else the run of the hour it started. It's
stored as the device's event with a negative seq, so it never meets the
device's own counter. A device's went, didnt-go and clear-outcome are
acked and dropped (IGNORED), so old builds' outboxes still drain.

One rider, many devices (dwp #70): a device's group is its rider, or else
the phone that vouched for it, or else itself. The public counts count a
group once, and every ack carries `mine`, the group's latest state per run
and kind for today and yesterday, so each of a rider's devices shows what
any of them said (and the went the server inferred).
"""

import base64
import hashlib
import json
import re
import sqlite3
from datetime import datetime, timedelta, timezone

HST = timezone(timedelta(hours=-10))
SPOTS = ("kihei", "maliko")
# clear-outcome and clear-rate take back a went / didn't-go or a rating
# (the apps' Undo): the person said nothing of that kind, so no count has it.
KIND = {"going": "plan", "not-going": "plan", "went": "outcome", "didnt-go": "outcome", "rate": "rate",
        "clear-outcome": "outcome", "clear-rate": "rate"}
# Outcomes are the server's alone now (went is inferred from live runs):
# from a device these are acked, so old builds' outboxes drain, and not kept.
IGNORED = ("went", "didnt-go", "clear-outcome")
RUN = re.compile(r"^(\d{4}-\d{2}-\d{2})/(" + "|".join(SPOTS) + r")/(\d{2})$")
CLOCK = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")
MAX_AGE = timedelta(days=2)  # older signed events are refused
MAX_AHEAD = timedelta(minutes=10)  # device clocks run a little fast
MAX_BATCH = 100
WENT_AFTER = 10 * 60  # seconds a recorded run goes on before it counts as went (#71)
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
CREATE TABLE IF NOT EXISTS people(       -- what we know about a person (the bot's !people)
  person TEXT PRIMARY KEY,
  hidden INTEGER NOT NULL DEFAULT 0,     -- 1: left out of the public counts
  note TEXT,
  changed TEXT,
  rider TEXT,                            -- the dwp rider this device is linked to
  claim TEXT,                            -- the name the app asked for, until linked or refused
  refused TEXT,                          -- a claim that was turned down
  vouched_by TEXT,                       -- the phone that said this is its watch; links follow it
  claimed TEXT,                          -- when the claim came in; it expires after CLAIM_TTL
  why TEXT                               -- why refused: "not approved", "expired"
);
CREATE TABLE IF NOT EXISTS uploads(      -- GPX files from the phone app (app_uploads.py)
  id TEXT PRIMARY KEY,                   -- the app's UUID, so a resend finds the first
  person TEXT NOT NULL,
  rider TEXT NOT NULL,                   -- the person's rider when it came in
  received TEXT NOT NULL,
  name TEXT NOT NULL,                    -- the file's name
  foil TEXT NOT NULL,                    -- as picked in the app; "new <name>" for a new one,
                                         -- "unspecified" for none; changed by POST /v1/uploads/gear
  board TEXT,
  gpx BLOB,                              -- dropped once imported
  state TEXT NOT NULL,                   -- queued, importing, done, failed (old rows: trial)
  taken TEXT,                            -- when the bot started importing it
  finished TEXT,
  report TEXT                            -- JSON: {text, url, run} or {why}
);
CREATE INDEX IF NOT EXISTS uploads_state ON uploads(state);
"""
# Added after uploads first shipped. gear_seq counts the app's gear changes;
# gear_done is the last one the run has (taken with it, or applied after);
# gear_error says why the latest couldn't be applied.
UPLOAD_COLUMNS = {"source": "TEXT", "gear_seq": "INTEGER NOT NULL DEFAULT 0",
                  "gear_done": "INTEGER NOT NULL DEFAULT 0", "gear_error": "TEXT"}
PEOPLE_COLUMNS = ("rider", "claim", "refused", "vouched_by", "claimed", "why")
CLAIM_TTL = timedelta(hours=24)  # a claim nobody answers expires; the app can ask again  # added after people first shipped

# Names that can't be claimed: they're (or may become) downwind.pro hosts.
RESERVED = {"api", "www", "hub", "admin", "root", "mail", "live", "cams", "cam", "db", "cdn", "static",
            "app", "apps", "dwp", "downwind", "help", "status", "login", "auth", "account", "support",
            "test", "dev", "staging", "ns", "ns1", "ns2", "smtp", "imap", "ftp", "bot", "matrix"}
NAME = re.compile(r"^[a-z][a-z0-9-]{1,19}$")
PERSON = re.compile(r"^[0-9a-f]{32}$")
MAX_DEVICES = 4


class Refused(Exception):
    """A request that's wrong in itself: the client shouldn't resend it."""


def connect(path, readonly=False):
    if readonly:
        db = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
    else:
        db = sqlite3.connect(path, timeout=10, isolation_level=None)
        db.executescript(SCHEMA)
        import app_live
        import app_push
        db.executescript(app_live.SCHEMA)
        db.executescript(app_push.SCHEMA)
        import app_exports
        db.executescript(app_exports.SCHEMA)
        import app_health
        db.executescript(app_health.SCHEMA)
        have = {r[1] for r in db.execute("PRAGMA table_info(uploads)")}
        for col, kind in UPLOAD_COLUMNS.items():
            if col not in have:
                db.execute(f"ALTER TABLE uploads ADD COLUMN {col} {kind}")
        have = {r[1] for r in db.execute("PRAGMA table_info(live_sessions)")}
        for col, kind in app_live.LIVE_COLUMNS.items():
            if col not in have:
                db.execute(f"ALTER TABLE live_sessions ADD COLUMN {col} {kind}")
        have = {r[1] for r in db.execute("PRAGMA table_info(push_devices)")}
        for col, kind in app_push.PUSH_COLUMNS.items():
            if col not in have:
                db.execute(f"ALTER TABLE push_devices ADD COLUMN {col} {kind}")
        have = {r[1] for r in db.execute("PRAGMA table_info(people)")}
        for col in PEOPLE_COLUMNS:
            if col not in have:
                db.execute(f"ALTER TABLE people ADD COLUMN {col} TEXT")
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
    claim = req.get("claim")
    if claim is not None and not isinstance(claim, str):
        raise Refused("claim is a name")
    devices = req.get("devices") or []
    if not isinstance(devices, list) or len(devices) > MAX_DEVICES or \
            not all(isinstance(d, str) and PERSON.match(d) for d in devices):
        raise Refused(f"devices is a list of at most {MAX_DEVICES} person hashes")
    received = now.astimezone(HST).isoformat(timespec="seconds")
    with db:
        db.execute("BEGIN IMMEDIATE")
        for seq, ts, cmd, run, at, score in rows:
            if cmd in IGNORED:
                continue
            db.execute("INSERT OR IGNORE INTO events(person, seq, ts, received, cmd, run, at, score)"
                       " VALUES (?, ?, ?, ?, ?, ?, ?, ?)", (person, seq, ts, received, cmd, run, at, score))
        if claim is not None:
            _claim(db, person, claim.strip().lower(), received)
        for d in devices:
            _vouch(db, person, d, received)
    expire(db, now)
    acked = db.execute("SELECT max(seq) FROM events WHERE person = ? AND seq > 0", (person,)).fetchone()[0]
    acked = max([acked or 0] + [r[0] for r in rows if r[2] in IGNORED])
    return {"acked": acked, "account": account(db, person), "mine": mine(db, person, now)}


def devices(db, person):
    """Every device in person's group (#70): its rider's devices, or the
    phone that vouched for it and the phone's other devices, or itself and
    what it vouched for."""
    p = db.execute("SELECT rider, vouched_by FROM people WHERE person = ?", (person,)).fetchone()
    if p and p["rider"]:
        rows = db.execute("SELECT person FROM people WHERE rider = ?", (p["rider"],))
    else:
        head = (p and p["vouched_by"]) or person
        rows = db.execute("SELECT person FROM people WHERE vouched_by = ? AND rider IS NULL", (head,))
        return sorted({person, head, *(r[0] for r in rows)})
    return sorted({person, *(r[0] for r in rows)})


def _later(old, r):
    """Whether event row r replaces old for the same (group, run, kind):
    within a device the higher seq (rows come in seq order), between
    devices, or against a went the server made, the later ts."""
    if old is None:
        return True
    if old["device"] == r["device"] and old["seq"] > 0 and r["seq"] > 0:
        return True
    return datetime.fromisoformat(r["ts"]) >= datetime.fromisoformat(old["ts"])


def mine(db, person, now=None):
    """What person's group said (and the server inferred) about today's and
    yesterday's runs: [{run, cmd, at, score}], one per run and kind, run
    order."""
    now = now or datetime.now(timezone.utc)
    today = now.astimezone(HST).date()
    days = [(today - timedelta(days=1)).isoformat(), today.isoformat()]
    group = devices(db, person)
    marks = ",".join("?" * len(group))
    out = {}
    for r in db.execute(f"SELECT person AS device, seq, ts, cmd, run, at, score FROM events"
                        f" WHERE person IN ({marks}) AND substr(run, 1, 10) IN (?, ?) ORDER BY person, seq",
                        (*group, *days)):
        k = (r["run"], KIND[r["cmd"]])
        if _later(out.get(k), r):
            out[k] = dict(r)
    return [{"run": s["run"], "cmd": s["cmd"], "at": s["at"], "score": s["score"]}
            for _, s in sorted(out.items())]


def went(db, person, spot, started, now=None):
    """The went a recorded run adds (#71): for the run person's group said
    they were going to that HST day at spot, the plan nearest the start,
    or else the run of the hour it started. Returns the event's id, or
    None if the group already went to that run. Call in a transaction."""
    now = now or datetime.now(timezone.utc)
    start = datetime.fromtimestamp(started, HST)
    group = devices(db, person)
    marks = ",".join("?" * len(group))
    plans = {}
    for r in db.execute(f"SELECT person AS device, seq, ts, cmd, run, at FROM events WHERE person IN ({marks})"
                        f" AND run LIKE ? AND cmd IN ('going', 'not-going') ORDER BY person, seq",
                        (*group, f"{start.date().isoformat()}/{spot}/%")):
        if _later(plans.get(r["run"]), r):
            plans[r["run"]] = dict(r)
    mins = start.hour * 60 + start.minute
    going = sorted((abs(int(p["at"][:2]) * 60 + int(p["at"][3:]) - mins), run)
                   for run, p in plans.items() if p["cmd"] == "going")
    run = going[0][1] if going else f"{start.date().isoformat()}/{spot}/{start.hour:02d}"
    if db.execute(f"SELECT 1 FROM events WHERE person IN ({marks}) AND run = ? AND cmd = 'went' AND seq < 0",
                  (*group, run)).fetchone():
        return None
    seq = db.execute("SELECT coalesce(min(min(seq), 0), 0) - 1 FROM events WHERE person = ?", (person,)).fetchone()[0]
    return db.execute("INSERT INTO events(person, seq, ts, received, cmd, run) VALUES (?, ?, ?, ?, 'went', ?)",
                      (person, seq, start.isoformat(timespec="seconds"),
                       now.astimezone(HST).isoformat(timespec="seconds"), run)).lastrowid


def name_problem(name):
    """Why a name can't be claimed or linked, or None."""
    if not NAME.match(name):
        return "2-20 letters, digits or -, starting with a letter"
    if name in RESERVED:
        return "that name is reserved"
    return None


def _claim(db, person, name, when):
    # A bad name is answered in the ack, never by refusing the batch, so a
    # claim can't cost the events that came with it.
    p = db.execute("SELECT rider, claim, refused, why FROM people WHERE person = ?", (person,)).fetchone()
    if p and name == p["rider"]:  # back to the name it has: drop any other ask
        db.execute("UPDATE people SET claim = NULL, refused = NULL, why = NULL, changed = ? WHERE person = ?",
                   (when, person))
        return
    if p and (name == p["claim"] or (name == p["refused"] and not p["claim"] and p["why"] != "expired")):
        return  # already asked, or already turned down (an expired one can ask again)
    bad = name_problem(name)
    db.execute("INSERT INTO people(person, claim, claimed, refused, why, changed) VALUES (?, ?, ?, ?, ?, ?)"
               " ON CONFLICT(person) DO UPDATE SET claim = excluded.claim, claimed = excluded.claimed,"
               " refused = excluded.refused, why = excluded.why, changed = excluded.changed",
               (person, None if bad else name, None if bad else when, name if bad else None, bad, when))


def expire(db, now=None):
    """Turn claims nobody answered within CLAIM_TTL into expired ones."""
    now = now or datetime.now(timezone.utc)
    cutoff = (now - CLAIM_TTL).astimezone(HST).isoformat(timespec="seconds")
    when = now.astimezone(HST).isoformat(timespec="seconds")
    with db:
        db.execute("UPDATE people SET refused = claim, why = 'expired', claim = NULL, changed = ?"
                   " WHERE claim IS NOT NULL AND claimed < ?", (when, cutoff))


def _vouch(db, phone, device, when):
    # The device follows the phone's rider from now on, unless a room admin
    # already linked it to someone directly.
    if device == phone:
        return
    rider = db.execute("SELECT rider FROM people WHERE person = ?", (phone,)).fetchone()
    rider = rider and rider["rider"]
    db.execute("INSERT INTO people(person, vouched_by, rider, changed) VALUES (?, ?, ?, ?)"
               " ON CONFLICT(person) DO UPDATE SET vouched_by = excluded.vouched_by, rider = excluded.rider,"
               " changed = excluded.changed"
               " WHERE people.vouched_by = excluded.vouched_by OR people.rider IS NULL",
               (device, phone, rider, when))
    if rider:  # linked through the phone: nothing left to ask for
        db.execute("UPDATE people SET claim = NULL, refused = NULL WHERE person = ? AND vouched_by = ?",
                   (device, phone))


def account(db, person):
    """Where this device stands: {name, status} with status linked,
    pending or refused (and why), or {} if it never claimed a name."""
    p = db.execute("SELECT rider, claim, refused, why FROM people WHERE person = ?", (person,)).fetchone()
    if not p:
        return {}
    if p["claim"]:
        return {"name": p["claim"], "status": "pending"}
    if p["refused"]:
        if p["why"] == "expired":
            return {"name": p["refused"], "status": "expired", "why": "nobody answered; ask again"}
        return {"name": p["refused"], "status": "refused",
                "why": p["why"] or name_problem(p["refused"]) or "not approved"}
    if p["rider"]:
        return {"name": p["rider"], "status": "linked"}
    return {}


def after(db, last_id, limit=1000):
    """Events after id last_id, oldest first, for the sync."""
    return [dict(r) for r in db.execute(
        "SELECT * FROM events WHERE id > ? ORDER BY id LIMIT ?", (last_id, limit))]


def _has_people(db):
    # a read-only connection to a log made before the people table existed
    return db.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'people'").fetchone()


def current(db, runs_like, public=False):
    """Each person's latest state per (run, kind) for runs matching a LIKE
    pattern: [{person, known, run, cmd, at, score}] (known: linked to a
    rider, public only). public leaves out hidden people and counts a
    group's devices as one person (the rider, or the phone a watch follows):
    within a device the highest seq wins, between devices the latest ts."""
    if public and _has_people(db):
        q = ("SELECT coalesce(p.rider, p.vouched_by, e.person) AS person, p.rider IS NOT NULL AS known,"
             " e.person AS device,"
             " e.seq, e.ts, e.cmd, e.run, e.at, e.score FROM events e LEFT JOIN people p USING (person)"
             " WHERE e.run LIKE ? AND NOT coalesce(p.hidden, 0) ORDER BY e.person, e.seq")
    else:
        q = ("SELECT person, 0 AS known, person AS device, seq, ts, cmd, run, at, score FROM events"
             " WHERE run LIKE ? ORDER BY person, seq")
    out = {}
    for r in db.execute(q, (runs_like,)):
        k = (r["person"], r["run"], KIND[r["cmd"]])
        if _later(out.get(k), r):
            out[k] = dict(r)
    return [{k: v for k, v in s.items() if k not in ("device", "ts", "seq")} for s in out.values()]


def _tally(states):
    going, went, didnt, scores = {}, 0, 0, []
    for s in states:
        if s["cmd"] == "going":
            going[s["at"]] = going.get(s["at"], 0) + 1
        elif s["cmd"] == "went":
            went += 1
        elif s["cmd"] == "didnt-go":
            didnt += 1
        elif s["cmd"] == "rate":
            scores.append(s["score"])
    return {"going": [{"at": at, "n": n} for at, n in sorted(going.items())], "went": went, "didntGo": didnt,
            "rated": {"n": len(scores), "avg": round(sum(scores) / len(scores), 1)} if scores else None}


def counts(states, spot):
    """What the apps show for a spot's runs, by start hour: {runs: [{run,
    hour, going: [{at, n}], went, didntGo, rated: {n, avg}, unknown}]}.
    The top-level counts are known riders (devices linked to one); unknown
    has the same counts for devices nobody has linked, or is null."""
    by_run = {}
    for s in states:
        m = RUN.match(s["run"])
        if m and m.group(2) == spot:
            by_run.setdefault((int(m.group(3)), s["run"]), []).append(s)
    runs = []
    for (hour, run), ss in sorted(by_run.items()):
        unknown = [s for s in ss if not s.get("known")]
        r = {"run": run, "hour": hour, **_tally([s for s in ss if s.get("known")])}
        r["unknown"] = _tally(unknown) if unknown else None
        runs.append(r)
    return {"runs": runs}


def find_person(db, prefix):
    """The one person whose hash starts with prefix. Raises Refused."""
    if len(prefix) < 4:
        raise Refused("give at least 4 characters of the person")
    found = [r[0] for r in db.execute(
        "SELECT person FROM events WHERE person LIKE ? || '%' UNION SELECT person FROM people"
        " WHERE person LIKE ? || '%'", (prefix, prefix))]
    if len(found) != 1:
        raise Refused(f"{len(found)} people match {prefix!r}")
    return found[0]


ACTIONS = ("hide", "unhide", "link", "unlink", "refuse")


def change(db, person, action, rider=None, note=None, now=None):
    """What a room admin did to a person (POST /v1/people): hide, unhide,
    link (to rider; also approves a claim), unlink, refuse (a claim).
    Returns the person's row. Raises Refused."""
    if action not in ACTIONS:
        raise Refused(f"action is one of {', '.join(ACTIONS)}")
    if action == "link":
        if not isinstance(rider, str) or name_problem(rider):
            raise Refused(f"rider: {name_problem(rider or '') or 'a name'}")
    person = find_person(db, person)
    when = (now or datetime.now(timezone.utc)).astimezone(HST).isoformat(timespec="seconds")
    sets = {"hide": "hidden = 1", "unhide": "hidden = 0",
            "link": "rider = :rider, claim = NULL, refused = NULL, why = NULL",
            "unlink": "rider = NULL",
            "refuse": "refused = coalesce(claim, refused), claim = NULL, why = 'not approved'"}[action]
    with db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("INSERT OR IGNORE INTO people(person, changed) VALUES (:person, :when)",
                   {"person": person, "when": when})
        db.execute(f"UPDATE people SET {sets}, note = coalesce(:note, note), changed = :when"
                   " WHERE person = :person", {"person": person, "rider": rider, "note": note, "when": when})
        if action in ("link", "unlink"):  # its watch follows
            db.execute("UPDATE people SET rider = :rider, claim = NULL, refused = NULL, changed = :when"
                       " WHERE vouched_by = :person",
                       {"person": person, "rider": rider if action == "link" else None, "when": when})
    return dict(db.execute("SELECT * FROM people WHERE person = ?", (person,)).fetchone())


def people(db, since=None):
    """People with events received since an ISO time (and everyone in the
    people table when since is None), latest first: [{person, first, last,
    n, runs, hidden, note, rider, claim, refused, changed}]."""
    rows = db.execute(
        "WITH ev AS (SELECT person, min(received) AS first, max(received) AS last, count(*) AS n,"
        " group_concat(DISTINCT run) AS runs FROM events GROUP BY person),"
        " everyone AS (SELECT person FROM ev UNION SELECT person FROM people)"
        " SELECT x.person, ev.first, ev.last, coalesce(ev.n, 0) AS n, ev.runs,"
        " coalesce(p.hidden, 0) AS hidden, p.note, p.rider, p.claim, p.refused, p.vouched_by, p.claimed, p.why,"
        " p.changed"
        " FROM everyone x LEFT JOIN ev USING (person) LEFT JOIN people p USING (person)"
        " ORDER BY coalesce(ev.last, p.changed) DESC")
    out = [dict(r) for r in rows]
    if since is not None:
        out = [r for r in out if max(r["last"] or "", r["changed"] or "") >= since]
    return out
