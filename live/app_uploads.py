"""GPX uploads from the phone app: a run file shared to the app, with the
foil and board picked there, waits here until the Matrix bot on pitrick
imports it the way it imports a GPX sent to the room (bot/app_uploads.py),
then the bot writes the import's report back and the app shows it.

Each upload is a small state machine, kept in the same SQLite file as the
run events (run_events.SCHEMA):

    queued     the app's signed POST /v1/uploads was stored
    importing  the bot took it (POST /v1/uploads/<id> {state: importing})
    done       imported; report {text, url, run}
    failed     report {why}; the app can send it again as a new upload
    trial      the watch app's runs while it's on trial next to the rider's
               usual recorder: kept for comparing (db/compare-tracks), never
               imported, so it can't replace the usual track

An upload may say where it came from (source, "watch/1.0") and ask to be a
trial (trial: true).

Foil and board are each a known name (any piece of one, as add-run takes
it), "new <name>" for one never ridden before, or "unspecified": the run
is imported without one, to be set later. The app can change them at any
time with a signed POST /v1/uploads/gear {key, id, foil, board}, the last
change winning. Before the bot takes an upload that's all there is to it;
the bot imports with the gear the upload has when it takes it (the reply
to its move to importing). A change that comes in while it's importing,
or once it's done, is counted (gear_seq) and waits until the bot has put
it on the run (gear_done), which the app sees as gearPending; the bot
finds those in GET /v1/uploads (regear) and reports each back with POST
/v1/uploads/<id> {gear: seq, why}.

The app makes the id (a UUID), so a resend after a lost reply finds the
one it already sent instead of a second copy. Only a device linked to a
rider (the bot's !link) can upload, as that rider. The app asks how its
uploads stand with a signed POST /v1/uploads/status {key, ids}.

An import the bot took and never finished (it restarted mid-import) is
listed again after STALE; the bot marks it failed rather than importing
it twice.
"""

import base64
import json
import re
from datetime import datetime, timedelta, timezone

from run_events import HST, Refused, person_of, verify

MAX_BODY = 12 << 20  # base64 of a long run's GPX, with room to spare
MAX_STATUS_BODY = 16 * 1024
STALE = timedelta(minutes=30)
ID = re.compile(r"^[0-9A-Za-z-]{8,64}$")
STATES = ("queued", "importing", "done", "failed", "trial")
MOVES = {"importing": ("queued",), "done": ("importing",), "failed": ("queued", "importing")}


def _now(now):
    return (now or datetime.now(timezone.utc)).astimezone(HST).isoformat(timespec="seconds")


def _text(req, key, limit, required=True):
    v = req.get(key)
    if v is None and not required:
        return None
    if not isinstance(v, str) or not v.strip() or len(v) > limit:
        raise Refused(f"{key} is a name of at most {limit} characters")
    return v.strip()


def _signed(body, sig_b64, limit):
    if len(body) > limit:
        raise Refused("too big")
    try:
        req = json.loads(body)
        person, raw = person_of(req["key"])
    except (ValueError, KeyError, TypeError) as e:
        raise Refused("body must be a JSON object with the device's key") from e
    verify(raw, body, sig_b64 or "")
    return req, person


def shown(row):
    """What the app sees of an upload: {id, state, received, finished,
    report, foil, board, gearPending, gearError}."""
    return {"id": row["id"], "state": row["state"], "received": row["received"],
            "finished": row["finished"], "report": json.loads(row["report"]) if row["report"] else None,
            "foil": row["foil"], "board": row["board"],
            "gearPending": row["state"] in ("importing", "done") and row["gear_seq"] > row["gear_done"],
            "gearError": row["gear_error"]}


def _mine(db, person, row):
    """Whether person may see to upload row: theirs, or their rider's (the
    watch sends a run itself and through its phone with the same id)."""
    if row["person"] == person:
        return True
    p = db.execute("SELECT rider FROM people WHERE person = ?", (person,)).fetchone()
    return bool(p and p["rider"] and p["rider"] == row["rider"])


def accept(db, body, sig_b64, now=None):
    """Store a signed upload {key, id, name, foil, board, gpx (base64)}.
    Returns how it stands (a resend returns the first one's state).
    Raises Refused."""
    req, person = _signed(body, sig_b64, MAX_BODY)
    uid = req.get("id")
    if not isinstance(uid, str) or not ID.match(uid):
        raise Refused("id is a UUID")
    old = db.execute("SELECT * FROM uploads WHERE id = ?", (uid,)).fetchone()
    p = db.execute("SELECT rider FROM people WHERE person = ?", (person,)).fetchone()
    if old:
        # The watch sends a run itself and through its phone with the same
        # id: any device of the same rider finds the one already sent.
        if not _mine(db, person, old):
            raise Refused("that id is taken")
        return shown(old)
    if not p or not p["rider"]:
        raise Refused("this device isn't linked to a rider yet")
    name = _text(req, "name", 200)
    foil = _text(req, "foil", 100)
    board = _text(req, "board", 100, required=False)
    source = _text(req, "source", 40, required=False)
    trial = req.get("trial", False)
    if not isinstance(trial, bool):
        raise Refused("trial is true or false")
    try:
        gpx = base64.b64decode(req.get("gpx") or "", validate=True)
    except ValueError as e:
        raise Refused("gpx is base64") from e
    if b"<gpx" not in gpx[:4096]:
        raise Refused("that isn't a GPX file")
    with db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("INSERT OR IGNORE INTO uploads(id, person, rider, received, name, foil, board, gpx, state, source)"
                   " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                   (uid, person, p["rider"], _now(now), name, foil, board, gpx, "trial" if trial else "queued", source))
    return shown(db.execute("SELECT * FROM uploads WHERE id = ?", (uid,)).fetchone())


def status(db, body, sig_b64):
    """Uploads by id, from a signed {key, ids}: {uploads: [...]}. A linked
    device sees its rider's uploads from any of their devices (the watch's
    runs on the phone); an unlinked one only its own. Others are left out."""
    req, person = _signed(body, sig_b64, MAX_STATUS_BODY)
    ids = req.get("ids")
    if not isinstance(ids, list) or len(ids) > 100 or not all(isinstance(i, str) for i in ids):
        raise Refused("ids is a list of at most 100 upload ids")
    p = db.execute("SELECT rider FROM people WHERE person = ?", (person,)).fetchone()
    rider = p["rider"] if p else None
    rows = db.execute(f"SELECT * FROM uploads WHERE (person = ? OR rider = ?) AND id IN ({','.join('?' * len(ids))})",
                      (person, rider, *ids)) if ids else []
    return {"uploads": [shown(r) for r in rows]}


def gear(db, body, sig_b64):
    """Change an upload's foil and board, from a signed {key, id, foil,
    board} by a device of its rider. Returns how it stands. Raises Refused."""
    req, person = _signed(body, sig_b64, MAX_STATUS_BODY)
    uid = req.get("id")
    if not isinstance(uid, str) or not ID.match(uid):
        raise Refused("id is a UUID")
    foil = _text(req, "foil", 100)
    board = _text(req, "board", 100, required=False)
    with db:
        db.execute("BEGIN IMMEDIATE")
        r = db.execute("SELECT * FROM uploads WHERE id = ?", (uid,)).fetchone()
        if not r or not _mine(db, person, r):
            raise Refused("no such upload")
        # Queued: the bot takes the gear as it is then. Importing or done:
        # it waits to be put on the run. Failed or trial: nothing to do.
        done = "gear_done" if r["state"] in ("queued", "importing", "done") else "gear_seq + 1"
        db.execute(f"UPDATE uploads SET foil = ?, board = ?, gear_seq = gear_seq + 1, gear_done = {done},"
                   " gear_error = NULL WHERE id = ?", (foil, board, uid))
    return shown(db.execute("SELECT * FROM uploads WHERE id = ?", (uid,)).fetchone())


def regear(db):
    """For the bot: imported uploads whose gear changed since, with the
    run to change: [{id, rider, foil, board, seq, run}]."""
    out = []
    for r in db.execute("SELECT * FROM uploads WHERE state = 'done' AND gear_seq > gear_done ORDER BY received"):
        run = (json.loads(r["report"]) if r["report"] else {}).get("run")
        out.append({"id": r["id"], "rider": r["rider"], "foil": r["foil"], "board": r["board"],
                    "seq": r["gear_seq"], "run": run})
    return out


def geared(db, uid, seq, why=None):
    """The bot put gear change seq on the run (or couldn't: why). A later
    change stays pending. Returns how it stands. Raises Refused."""
    if not isinstance(seq, int) or isinstance(seq, bool):
        raise Refused("gear is the change's number")
    if why is not None and not isinstance(why, str):
        raise Refused("why is text")
    with db:
        db.execute("BEGIN IMMEDIATE")
        r = db.execute("SELECT * FROM uploads WHERE id = ?", (uid,)).fetchone()
        if not r:
            raise Refused("no such upload")
        if not r["gear_done"] < seq <= r["gear_seq"]:
            return shown(r)  # already applied, or not a change it had
        db.execute("UPDATE uploads SET gear_done = ?, gear_error = ? WHERE id = ?",
                   (seq, why if seq == r["gear_seq"] else None, uid))
    return shown(db.execute("SELECT * FROM uploads WHERE id = ?", (uid,)).fetchone())


def waiting(db, now=None):
    """For the bot: queued uploads, and imports taken over STALE ago and
    never finished, oldest first, without the GPX."""
    stale = (now or datetime.now(timezone.utc)) - STALE
    return [{k: r[k] for k in ("id", "person", "rider", "received", "name", "foil", "board", "state", "taken")}
            for r in db.execute("SELECT * FROM uploads WHERE state IN ('queued', 'importing') ORDER BY received")
            if r["state"] == "queued" or datetime.fromisoformat(r["taken"]) < stale]


def trials(db, rider=None):
    """Trial uploads, newest first, without the GPX: for the comparison."""
    return [{k: r[k] for k in ("id", "rider", "received", "name", "foil", "board", "source")}
            for r in db.execute("SELECT * FROM uploads WHERE state = 'trial' AND (? IS NULL OR rider = ?)"
                                " ORDER BY received DESC", (rider, rider))]


def gpx(db, uid):
    """An upload's GPX, or None."""
    r = db.execute("SELECT gpx FROM uploads WHERE id = ?", (uid,)).fetchone()
    return r["gpx"] if r and r["gpx"] is not None else None


def move(db, uid, state, report=None, now=None):
    """The bot moves an upload on: queued -> importing -> done | failed.
    Returns how it stands; moving to importing, with the gear to import
    with (every change so far counts as done). Raises Refused for a move
    it can't make."""
    if state not in MOVES:
        raise Refused(f"state is one of {', '.join(MOVES)}")
    if report is not None and not isinstance(report, dict):
        raise Refused("report is an object")
    when = _now(now)
    with db:
        db.execute("BEGIN IMMEDIATE")
        r = db.execute("SELECT state FROM uploads WHERE id = ?", (uid,)).fetchone()
        if not r:
            raise Refused("no such upload")
        if r["state"] not in MOVES[state]:
            raise Refused(f"it's {r['state']}, not {' or '.join(MOVES[state])}")
        if state == "importing":
            db.execute("UPDATE uploads SET state = 'importing', taken = ?, gear_done = gear_seq WHERE id = ?",
                       (when, uid))
        else:  # the GPX is in the dwp database now; a failed one stays for a look
            db.execute("UPDATE uploads SET state = ?, finished = ?, report = ?"
                       + (", gpx = NULL" if state == "done" else "") + " WHERE id = ?",
                       (state, when, json.dumps(report or {}), uid))
    return shown(db.execute("SELECT * FROM uploads WHERE id = ?", (uid,)).fetchone())
