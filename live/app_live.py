"""Live tracking from the watch app: while a run records, the watch posts the
points since its last send every 10 s, signed like the run events, and the
follow page (web/hub live.html) polls what's live. Kept in the same SQLite
file as the run events (run_events.SCHEMA), and only for LIVE_KEEP: the
whole track arrives later as an upload (app_uploads.py).

    POST /v1/live  {key, session, spot, started, points: [{t, lat, lon, spd,
                   hr}], ended}  -> {last: highest t stored for the session}

t is epoch seconds, spd m/s, hr bpm (either may be null). A batch may resend
points; a point is kept once per (session, t). The app resends everything
after `last`, so a dropped reply or a long stretch without signal catches
up. Only a device linked to a rider can send, as that rider.

    GET /v1/live?riders=a,b&after=T  -> {now, riders: [...]}

Public, for the follow page: each rider's latest session that is still
live (a point within ACTIVE, or ended within ENDED_SHOWN), with its points
after T (T=0: the whole trail, thinned to at most TRAIL points).

Quick messages (Dustin, 2026-12-04): a batch may carry `messages`
[{id, t, text, urgent}], short texts the rider picked from their list on
the watch or phone ("Going to be a while", "Need help"). Each is kept once
per (session, id) and the reply lists the ids stored, `messages`, so the
app stops resending them. The feed gives each rider the latest one,
`message` {id, t, text, urgent} or null. A rider whose latest message is
urgent stays listed at their last position for HELP_SHOWN, however long
ago the run went quiet, until they send another (app_push.py alerts
everyone with the app about urgent ones).

    GET /v1/live/messages?since=T  -> {messages: [...]}  received after T
                                       (token), for the bot's posts

A replay (live/dwp-live-replay) is a session of its own, playing again a
recent session or any GPX file; every listing carries `replay` {of,
started: when the original run started}, null for a real run, so the
page, the apps and the bot can say it's a replay.
"""

import json
import math
import re
import time
from datetime import datetime

from run_events import HST, Refused, person_of, verify

MAX_BODY = 256 * 1024
MAX_POINTS = 900
ID = re.compile(r"^[0-9A-Za-z-]{8,64}$")
SPOTS = ("kihei", "maliko")
ACTIVE = 15 * 60          # no point for this long: not live any more
ENDED_SHOWN = 30 * 60     # an ended run stays on the page this long
LIVE_KEEP = 2 * 86400     # then its points are dropped
MAX_AHEAD = 120           # device clocks run a little fast
TRAIL = 1500              # points in a first load
HELP_SHOWN = 12 * 3600    # a rider whose latest message is urgent stays listed this long
MAX_MESSAGES = 20         # in one batch
MAX_TEXT = 40             # characters in a message
# Added after live_sessions first shipped (run_events.connect): what a
# replay plays again (a session id, or "gpx:<file name>") and when that
# run first started.
LIVE_COLUMNS = {"replay_of": "TEXT", "replay_started": "REAL"}

SCHEMA = """
CREATE TABLE IF NOT EXISTS live_sessions(  -- a run the watch is recording (app_live.py)
  id TEXT PRIMARY KEY,                     -- the app's UUID for the run
  person TEXT NOT NULL,
  rider TEXT NOT NULL,
  spot TEXT,
  started REAL NOT NULL,                   -- epoch seconds, the device's clock
  last REAL,                               -- the latest point's t
  ended REAL                               -- when the last batch said so (server clock)
);
CREATE INDEX IF NOT EXISTS live_sessions_rider ON live_sessions(rider, last);
CREATE TABLE IF NOT EXISTS live_points(
  session TEXT NOT NULL,
  t REAL NOT NULL,
  lat REAL NOT NULL,
  lon REAL NOT NULL,
  spd REAL,
  hr INTEGER,
  PRIMARY KEY(session, t)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS live_messages(  -- quick messages sent from a live run (app_live.py)
  session TEXT NOT NULL,
  id TEXT NOT NULL,                        -- the app's id for the message
  t REAL NOT NULL,                         -- when it was sent, the device's clock
  text TEXT NOT NULL,
  urgent INTEGER NOT NULL,                 -- 1: alerts everyone, stays on the map
  received REAL NOT NULL,                  -- server clock
  PRIMARY KEY(session, id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS live_messages_received ON live_messages(received);
"""


def _num(v, lo, hi, what, nullable=False):
    if v is None and nullable:
        return None
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or not lo <= v <= hi:
        raise Refused(f"{what} out of range")
    return v


def _point(p, now):
    if not isinstance(p, dict):
        raise Refused("a point is an object")
    t = _num(p.get("t"), now - LIVE_KEEP, now + MAX_AHEAD, "t")
    hr = _num(p.get("hr"), 20, 250, "hr", nullable=True)
    return (float(t), float(_num(p.get("lat"), -90, 90, "lat")), float(_num(p.get("lon"), -180, 180, "lon")),
            _num(p.get("spd"), 0, 60, "spd", nullable=True), int(hr) if hr is not None else None)


def _message(m, now):
    if not isinstance(m, dict):
        raise Refused("a message is an object")
    mid, text = m.get("id"), m.get("text")
    if not isinstance(mid, str) or not ID.match(mid):
        raise Refused("a message's id is a UUID")
    if not isinstance(text, str) or not 0 < len(text.strip()) <= MAX_TEXT or \
            any(ord(c) < 32 or 0x7f <= ord(c) < 0xa0 for c in text):
        raise Refused(f"a message's text is 1 to {MAX_TEXT} characters on one line")
    t = _num(m.get("t"), now - LIVE_KEEP, now + MAX_AHEAD, "message t")
    return (mid, float(t), text.strip(), int(m.get("urgent") is True))


def accept(db, body, sig_b64, now=None, changes=None):
    """Store a signed batch of live points. Returns {last}. Raises Refused.
    With a list for changes, adds "started" when this batch began the
    session and "ended" when it ended it (dwp-api's nudges)."""
    now = now if now is not None else time.time()
    if len(body) > MAX_BODY:
        raise Refused("too big")
    try:
        req = json.loads(body)
        person, raw = person_of(req["key"])
    except (ValueError, KeyError, TypeError) as e:
        raise Refused("body must be a JSON object with the device's key") from e
    verify(raw, body, sig_b64 or "")
    sid = req.get("session")
    if not isinstance(sid, str) or not ID.match(sid):
        raise Refused("session is a UUID")
    spot = req.get("spot")
    if spot is not None and spot not in SPOTS:
        raise Refused(f"spot is one of {', '.join(SPOTS)} or null")
    try:
        started = datetime.fromisoformat(req["started"]).timestamp()
    except (KeyError, TypeError, ValueError) as e:
        raise Refused("started is an ISO time with its offset") from e
    points = req.get("points")
    if not isinstance(points, list) or len(points) > MAX_POINTS:
        raise Refused(f"points is a list of at most {MAX_POINTS}")
    rows = [_point(p, now) for p in points]  # all or nothing
    messages = req.get("messages", [])
    if not isinstance(messages, list) or len(messages) > MAX_MESSAGES:
        raise Refused(f"messages is a list of at most {MAX_MESSAGES}")
    msgs = [_message(m, now) for m in messages]
    ended = req.get("ended") is True
    p = db.execute("SELECT rider FROM people WHERE person = ?", (person,)).fetchone()
    if not p or not p["rider"]:
        raise Refused("this device isn't linked to a rider yet")
    with db:
        db.execute("BEGIN IMMEDIATE")
        old = db.execute("SELECT person, ended FROM live_sessions WHERE id = ?", (sid,)).fetchone()
        if old and old["person"] != person:
            raise Refused("that session is taken")
        if not old:
            db.execute("INSERT INTO live_sessions(id, person, rider, spot, started) VALUES (?, ?, ?, ?, ?)",
                       (sid, person, p["rider"], spot, started))
        db.executemany("INSERT OR IGNORE INTO live_points(session, t, lat, lon, spd, hr) VALUES (?, ?, ?, ?, ?, ?)",
                       [(sid, *r) for r in rows])
        new = [m for m in msgs if not db.execute("SELECT 1 FROM live_messages WHERE session = ? AND id = ?",
                                                 (sid, m[0])).fetchone()]
        db.executemany("INSERT INTO live_messages(session, id, t, text, urgent, received) VALUES (?, ?, ?, ?, ?, ?)",
                       [(sid, *m, now) for m in new])
        db.execute("UPDATE live_sessions SET last = (SELECT max(t) FROM live_points WHERE session = :s),"
                   " spot = coalesce(:spot, spot), ended = CASE WHEN :ended THEN coalesce(ended, :now) ELSE ended END"
                   " WHERE id = :s", {"s": sid, "spot": spot, "ended": ended, "now": now})
        _prune(db, now)
    if changes is not None:
        changes += ["started"] * (not old) + ["ended"] * (ended and (not old or old["ended"] is None)) + \
            ["message"] * bool(new)
    last = db.execute("SELECT last FROM live_sessions WHERE id = ?", (sid,)).fetchone()["last"]
    out = {"last": last}
    if msgs:
        out["messages"] = [m[0] for m in msgs]
    return out


def _prune(db, now):
    gone = [r["id"] for r in db.execute("SELECT id FROM live_sessions WHERE coalesce(last, started) < ?",
                                        (now - LIVE_KEEP,))]
    for sid in gone:
        db.execute("DELETE FROM live_points WHERE session = ?", (sid,))
        db.execute("DELETE FROM live_messages WHERE session = ?", (sid,))
        db.execute("DELETE FROM live_sessions WHERE id = ?", (sid,))


def live(db, riders=None, after=0.0, now=None):
    """What the follow page shows: {now, riders: [{rider, session, spot,
    started, last, ended, replay, message, points: [[t, lat, lon, spd, hr],
    ...]}]}. A session whose latest message is urgent stays for HELP_SHOWN."""
    now = now if now is not None else time.time()
    out = []
    for s in db.execute("SELECT s.*, m.id AS m_id, m.t AS m_t, m.text AS m_text, m.urgent AS m_urgent"
                        " FROM live_sessions s LEFT JOIN live_messages m ON m.session = s.id AND m.id ="
                        " (SELECT id FROM live_messages WHERE session = s.id ORDER BY t DESC, received DESC LIMIT 1)"
                        " WHERE s.last IS NOT NULL AND ((s.ended IS NULL AND s.last >= ?) OR s.ended >= ?"
                        "  OR (m.urgent = 1 AND m.t >= ?)) ORDER BY s.rider, s.last DESC",
                        (now - ACTIVE, now - ENDED_SHOWN, now - HELP_SHOWN)):
        if riders and s["rider"] not in riders:
            continue
        if out and out[-1]["rider"] == s["rider"]:
            continue  # a rider's latest session only
        pts = [[r["t"], r["lat"], r["lon"], r["spd"], r["hr"]] for r in db.execute(
            "SELECT t, lat, lon, spd, hr FROM live_points WHERE session = ? AND t > ? ORDER BY t", (s["id"], after))]
        if not after and len(pts) > TRAIL:
            step = math.ceil(len(pts) / TRAIL)
            pts = pts[::step] + ([pts[-1]] if (len(pts) - 1) % step else [])
        out.append({"rider": s["rider"], "session": s["id"], "spot": s["spot"],
                    "started": s["started"], "last": s["last"], "ended": s["ended"],
                    "replay": replay(s), "message": latest(s), "points": pts})
    return {"now": now, "riders": out}


def latest(s):
    """{id, t, text, urgent} from a live() row's m_ columns, else None."""
    return {"id": s["m_id"], "t": s["m_t"], "text": s["m_text"], "urgent": bool(s["m_urgent"])} if s["m_id"] else None


def messages(db, since):
    """Messages received after `since` (server clock), oldest first, for the
    bot: [{rider, session, spot, id, t, text, urgent, received, lat, lon,
    replay, after_urgent}]. after_urgent: the message before it in the run
    was urgent (it answers a help request)."""
    out = []
    for m in db.execute("SELECT m.*, s.rider, s.spot, s.replay_of, s.replay_started FROM live_messages m"
                        " JOIN live_sessions s ON s.id = m.session WHERE m.received > ? ORDER BY m.received, m.t",
                        (since,)):
        out.append({"rider": m["rider"], "session": m["session"], "spot": m["spot"], "id": m["id"], "t": m["t"],
                    "text": m["text"], "urgent": bool(m["urgent"]), "received": m["received"],
                    **position(db, m["session"], m["t"]), "replay": replay(m),
                    "after_urgent": after_urgent(db, m["session"], m["t"], m["id"])})
    return out


def position(db, sid, t):
    """{lat, lon} of the point nearest before t (else the first after), or nulls."""
    p = db.execute("SELECT lat, lon FROM live_points WHERE session = ? AND t <= ? ORDER BY t DESC LIMIT 1",
                   (sid, t)).fetchone() or \
        db.execute("SELECT lat, lon FROM live_points WHERE session = ? ORDER BY t LIMIT 1", (sid,)).fetchone()
    return {"lat": p["lat"], "lon": p["lon"]} if p else {"lat": None, "lon": None}


def after_urgent(db, sid, t, mid):
    """Whether the message before (t, mid) in session sid was urgent."""
    p = db.execute("SELECT urgent FROM live_messages WHERE session = ? AND (t < ? OR (t = ? AND id != ?))"
                   " ORDER BY t DESC LIMIT 1", (sid, t, t, mid)).fetchone()
    return bool(p and p["urgent"])


def replay(s):
    """{of, started} when session row s replays another, else None."""
    return {"of": s["replay_of"], "started": s["replay_started"]} if s["replay_of"] else None


def km(db, sid):
    pts = db.execute("SELECT lat, lon FROM live_points WHERE session = ? ORDER BY t", (sid,)).fetchall()
    return round(sum(_metres(a, b) for a, b in zip(pts, pts[1:])) / 1000, 2)


def started(db, since):
    """Sessions that started, or were last heard from, after `since` (epoch
    s), for the bot's "started a run" and "finished" posts: [{rider,
    session, spot, started, last, ended, km, replay}]."""
    return [{"rider": r["rider"], "session": r["id"], "spot": r["spot"], "started": r["started"],
             "last": r["last"], "ended": r["ended"], "km": km(db, r["id"]), "replay": replay(r)}
            for r in db.execute("SELECT * FROM live_sessions WHERE started > ? OR coalesce(ended, last) > ?"
                                " ORDER BY started", (since, since))]


def _metres(a, b):
    la1, la2 = math.radians(a["lat"]), math.radians(b["lat"])
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin(math.radians(b["lon"] - a["lon"]) / 2) ** 2
    return 2 * 6371e3 * math.asin(math.sqrt(h))
