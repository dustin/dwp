"""Data exports asked for from the apps' You page (dwp #42): the app asks,
the Matrix bot on pitrick builds the zip the way !export does (db/export,
bot/app_exports.py) and reports the link back here, and the app gets a
push notification that takes it to its You page, where the link is.

    POST /v1/exports         {key, platform, app, token}, signed: ask for an
                             export of the device's rider. The push fields
                             are optional (no notification without them).
                             -> {export: {...}}
    POST /v1/exports/status  {key}, signed -> {export: {...} | null}, the
                             rider's latest
    GET  /v1/exports         waiting exports (token), for the bot
    POST /v1/exports/<id>    {state, url, expires, runs, size, why} (token):
                             the bot moves it on

Each export is a small state machine, in the run events' SQLite file:

    queued     asked for
    building   the bot took it
    done       url (good until expires), runs, size
    failed     why

Only a device linked to a rider can ask, for that rider. Asking again while
one is queued or building returns that one (with this device's push token
for the notification). An export the bot took and never finished is listed
again after STALE, and the bot marks it failed.

The notification goes once, when it's done or failed, from dwp-api's push
sender thread (app_push.run), to the device that asked.
"""

import json
import time
import uuid

from app_push import target
from run_events import Refused, person_of, verify

MAX_BODY = 8 * 1024
STALE = 30 * 60
MOVES = {"building": ("queued",), "done": ("building",), "failed": ("queued", "building")}

SCHEMA = """
CREATE TABLE IF NOT EXISTS exports(        -- data exports from the apps (app_exports.py)
    id TEXT PRIMARY KEY,
    person TEXT NOT NULL,                  -- the device that asked
    rider TEXT NOT NULL,
    requested REAL NOT NULL,               -- unix seconds
    state TEXT NOT NULL,                   -- queued | building | done | failed
    taken REAL,
    finished REAL,
    platform TEXT, app TEXT, token TEXT,   -- where the notification goes
    url TEXT, expires REAL, runs INTEGER, size INTEGER, why TEXT,
    notified INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS exports_rider ON exports(rider, requested);
CREATE INDEX IF NOT EXISTS exports_state ON exports(state);
"""


def _signed(body, sig_b64):
    if len(body) > MAX_BODY:
        raise Refused("too big")
    try:
        req = json.loads(body)
        person, raw = person_of(req["key"])
    except (ValueError, KeyError, TypeError) as e:
        raise Refused("body must be a JSON object with the device's key") from e
    verify(raw, body, sig_b64 or "")
    return req, person


def _rider(db, person):
    p = db.execute("SELECT rider FROM people WHERE person = ?", (person,)).fetchone()
    if not p or not p["rider"]:
        raise Refused("this device isn't linked to a rider yet")
    return p["rider"]


def shown(row, now=None):
    """What the app sees: {id, state, requested, finished, url, expires,
    runs, size, why}. A done export past its expiry shows as expired."""
    if row is None:
        return None
    now = now if now is not None else time.time()
    state = row["state"]
    if state == "done" and row["expires"] and row["expires"] <= now:
        state = "expired"
    return {"id": row["id"], "state": state, "requested": row["requested"], "finished": row["finished"],
            "url": row["url"] if state == "done" else None, "expires": row["expires"],
            "runs": row["runs"], "size": row["size"], "why": row["why"]}


def request(db, body, sig_b64, now=None):
    """Ask for an export. Raises Refused."""
    now = now if now is not None else time.time()
    req, person = _signed(body, sig_b64)
    rider = _rider(db, person)
    push = target(req) if req.get("token") else (None, None, None)
    with db:
        db.execute("BEGIN IMMEDIATE")
        old = db.execute("SELECT * FROM exports WHERE rider = ? AND state IN ('queued', 'building')"
                         " ORDER BY requested DESC LIMIT 1", (rider,)).fetchone()
        if old:
            db.execute("UPDATE exports SET person = ?, platform = ?, app = ?, token = ? WHERE id = ?",
                       (person, *push, old["id"]))
            eid = old["id"]
        else:
            eid = uuid.uuid4().hex
            db.execute("INSERT INTO exports(id, person, rider, requested, state, platform, app, token)"
                       " VALUES (?, ?, ?, ?, 'queued', ?, ?, ?)", (eid, person, rider, now, *push))
    return {"export": shown(db.execute("SELECT * FROM exports WHERE id = ?", (eid,)).fetchone(), now)}


def status(db, body, sig_b64, now=None):
    """The device's rider's latest export. Raises Refused."""
    req, person = _signed(body, sig_b64)
    rider = _rider(db, person)
    row = db.execute("SELECT * FROM exports WHERE rider = ? ORDER BY requested DESC LIMIT 1", (rider,)).fetchone()
    return {"export": shown(row, now)}


def waiting(db, now=None):
    """For the bot: queued exports, and ones taken STALE ago and never finished."""
    now = now if now is not None else time.time()
    return [{k: r[k] for k in ("id", "rider", "state", "requested")}
            for r in db.execute("SELECT * FROM exports WHERE state = 'queued'"
                                " OR (state = 'building' AND taken < ?) ORDER BY requested", (now - STALE,))]


def move(db, eid, state, report, now=None):
    """The bot moves an export on. Raises Refused."""
    now = now if now is not None else time.time()
    row = db.execute("SELECT * FROM exports WHERE id = ?", (eid,)).fetchone()
    if not row:
        raise Refused("no such export")
    if state not in MOVES:
        raise Refused(f"state is one of {', '.join(MOVES)}")
    if row["state"] not in MOVES[state]:
        raise Refused(f"it's {row['state']}, so it can't be {state}")
    report = report or {}
    if state == "building":
        db.execute("UPDATE exports SET state = 'building', taken = ? WHERE id = ?", (now, eid))
    elif state == "done":
        url, expires = report.get("url"), report.get("expires")
        if not isinstance(url, str) or not url.startswith("https://") or len(url) > 2000:
            raise Refused("url is the https link")
        if not isinstance(expires, (int, float)):
            raise Refused("expires is unix seconds")
        db.execute("UPDATE exports SET state = 'done', finished = ?, url = ?, expires = ?, runs = ?, size = ?"
                   " WHERE id = ?", (now, url, expires, report.get("runs"), report.get("size"), eid))
    else:
        db.execute("UPDATE exports SET state = 'failed', finished = ?, why = ? WHERE id = ?",
                   (now, str(report.get("why") or "it didn't work")[:500], eid))
    return shown(db.execute("SELECT * FROM exports WHERE id = ?", (eid,)).fetchone(), now)


def message(row):
    if row["state"] == "done":
        size = f", {row['size'] / 1e6:.1f} MB" if row["size"] else ""
        runs = f"{row['runs']:,} runs{size}. " if row["runs"] else ""
        return {"title": "Your data export is ready",
                "body": f"{runs}Open the You page to copy the download link.",
                "data": {"kind": "export", "session": row["id"], "state": "done"}}
    return {"title": "Your data export didn't work",
            "body": (row["why"] or "Try again from the You page.")[:200],
            "data": {"kind": "export", "session": row["id"], "state": "failed"}}


def notify(db, send):
    """Tell each finished export's device, once. Returns how many were sent."""
    n = 0
    for row in db.execute("SELECT * FROM exports WHERE state IN ('done', 'failed') AND notified = 0").fetchall():
        db.execute("UPDATE exports SET notified = 1 WHERE id = ?", (row["id"],))
        if row["token"] and send({"person": row["person"], "platform": row["platform"], "app": row["app"],
                                  "token": row["token"]}, message(row)) == "ok":
            n += 1
    return n
