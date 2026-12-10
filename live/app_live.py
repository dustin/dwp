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
up. A device linked to a rider sends as that rider; any other device can
send too (Dustin, 2026-12-05: install and go, no sign-up first), as a
made-up name from its key, guest_name(), e.g. "swift-honu". The hyphen
keeps it apart from real riders' names, and it stays the same for that
device until it's linked.

    GET /v1/live?riders=a,b&after=T  -> {now, riders: [...]}

Public, for the follow page: each rider's latest session that is still
live, or finished within FINISH_SHOWN (see below), with its points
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

Gear and destination (dwp #60, #62): a batch may carry `foil` and `board`
(names, or null), and `destination` {name, lat, lon}, the beach the rider
means to finish at, or null for none. Each is kept from the latest batch
that has the key, so a rider can change their mind mid-run. The feed gives
each rider foil, board, destination and, while live with a destination,
`eta` {km, kmh, minutes}: straight-line km to go, and how fast they've been
closing on it over the last ETA_WINDOW (minutes null when they aren't
getting closer).

Finished runs (dwp #59): a rider's latest session stays listed for
FINISH_SHOWN after its last point (or its end), with `state` "live",
"ended" (the app ended it) or "quiet" (no point for ACTIVE), so the
viewers can say where they landed or were last seen.

Nearby riders (Dustin, 2026-12-05): a batch may carry `near` T, the
newest point time the app has from earlier replies (0 the first time), and
the reply then carries `near` {now, riders: [...]}, shaped like GET
/v1/live, with everyone else live (or asking for help) within NEAR_M of
the session's latest point: their points after T, or just their latest
when there are none. The app asks only while its radar, Near field or
Near complication is showing, so a live run reads who's around without
any request of its own.

Escorts (dwp #68, Dustin 2026-12-05): someone not riding, say on a
support boat, can share their position from the phone app. Their batches
carry `escort` {label: the escort's name (or null), icon: an emoji they
picked (or null: ESCORT_ICON), for: [rider names they're with, maybe
none]}, in every batch (Dustin 2026-12-06: a name and an icon of their
choice, no kinds; an older app's `kind` is still taken, and ignored), with points as usual (hr
null) and no messages or destination. An escort session never shows among
the riders, the bot's posts or push alerts: GET /v1/live and a `near`
reply list them apart, under `escorts` [{name, session, label, icon, for,
last, points}] (name: the device's rider or guest name), only while live, with points after T (T=0: the last
ESCORT_TAIL). For now everyone sees every escort; `for` is shown, and is
there for filtering by crews later.

A replay (live/dwp-live-replay) is a session of its own, playing again a
recent session or any GPX file; every listing carries `replay` {of,
started: when the original run started}, null for a real run, so the
page, the apps and the bot can say it's a replay.
"""

import hashlib
import json
import math
import re
import time
from collections import namedtuple
from datetime import datetime

from run_events import HST, WENT_AFTER, Refused, person_of, verify
from run_events import went as add_went

MAX_BODY = 256 * 1024
MAX_POINTS = 900
ID = re.compile(r"^[0-9A-Za-z-]{8,64}$")
SPOTS = ("kihei", "maliko")
ACTIVE = 15 * 60          # no point for this long: not live any more
FINISH_SHOWN = 60 * 60    # an ended or quiet run stays on the page this long (#59)
ETA_WINDOW = 30           # seconds of track the ETA's closing speed comes from (#62): short, so foiling vs down shows at once
MAX_NAME = 100            # characters in a foil, board or destination name
LIVE_KEEP = 2 * 86400     # then its points are dropped
MAX_AHEAD = 120           # device clocks run a little fast
TRAIL = 1500              # points in a first load
MESSAGE_SHOWN = 15 * 60   # a plain quick message ("I'm OK") shows this long; an urgent one stays
HELP_SHOWN = 12 * 3600    # a rider whose latest message is urgent stays listed this long
MAX_MESSAGES = 20         # in one batch
MAX_TEXT = 40             # characters in a message
ESCORT_ICON = "🛥️"        # an escort that picked none
MAX_ICON = 16             # characters in an escort's icon (an emoji can be several)
ESCORT_TAIL = 10 * 60     # seconds of an escort's track in a first load
MAX_FOR = 20              # riders an escort is with
NEAR_M = 10_000           # riders this close come back with a batch that asks for `near`
# Added after live_sessions first shipped (run_events.connect): what a
# replay plays again (a session id, or "gpx:<file name>") and when that
# run first started.
LIVE_COLUMNS = {"replay_of": "TEXT", "replay_started": "REAL",
                # Gear and where they're headed (#60, #62), from the latest batch with them.
                "foil": "TEXT", "board": "TEXT", "dest": "TEXT", "dest_lat": "REAL", "dest_lon": "REAL",
                # Each change of destination during a run counts up (app_push notifies on it).
                "dest_seq": "INTEGER", "dest_at": "REAL",
                # Escorts (#68): its icon (null for a rider's run), its name, JSON list of riders it's with.
                "escort": "TEXT", "escort_label": "TEXT", "escort_for": "TEXT",
                # The went this run added to the run events (#71): its id, 0 if the rider had one already.
                "went": "INTEGER"}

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


def _name(v, what):
    if v is None:
        return None
    if not isinstance(v, str) or not 0 < len(v.strip()) <= MAX_NAME:
        raise Refused(f"{what} is a name of at most {MAX_NAME} characters, or null")
    return v.strip()


def _extras(req):
    """{column: value} for the gear and destination keys the batch has."""
    out = {}
    for k in ("foil", "board"):
        if k in req:
            out[k] = _name(req[k], k)
    if "destination" in req:
        d = req["destination"]
        if d is None:
            out.update(dest=None, dest_lat=None, dest_lon=None)
        elif isinstance(d, dict):
            out.update(dest=_name(d.get("name"), "destination name"),
                       dest_lat=float(_num(d.get("lat"), -90, 90, "destination lat")),
                       dest_lon=float(_num(d.get("lon"), -180, 180, "destination lon")))
        else:
            raise Refused("destination is {name, lat, lon} or null")
    return out


def _escort(e):
    """(icon, label, for JSON) from a batch's escort object. Raises Refused.
    The icon goes in the escort column, which marks the session as one."""
    if not isinstance(e, dict):
        raise Refused("escort is {label, icon, for}")
    icon = e.get("icon")
    if icon is not None and (not isinstance(icon, str) or not 0 < len(icon.strip()) <= MAX_ICON
                             or any(ord(c) < 128 for c in icon.strip())):
        raise Refused("an escort's icon is an emoji, or null")
    label = e.get("label")
    if label is not None and (not isinstance(label, str) or not 0 < len(label.strip()) <= MAX_TEXT
                              or any(ord(c) < 32 for c in label)):
        raise Refused(f"an escort's label is 1 to {MAX_TEXT} characters, or null")
    who = e.get("for") or []
    if not isinstance(who, list) or len(who) > MAX_FOR or \
            not all(isinstance(r, str) and 0 < len(r) <= MAX_TEXT for r in who):
        raise Refused(f"an escort's for is a list of at most {MAX_FOR} rider names")
    return icon.strip() if icon else ESCORT_ICON, label.strip() if label else None, json.dumps(list(dict.fromkeys(who)))


Batch = namedtuple("Batch", "sid person spot started rows msgs extras escort ended near_after now")
"""A signed batch, checked and normalised, with no database in sight. What
both stores start from: feed.apply() for the in-memory one, accept() for
the log."""


def parse(body, sig_b64, now=None):
    """Check a signed batch and normalise it. Raises Refused. Nothing here
    reads or writes: a store gets a Batch and decides what to do with it."""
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
    extras = _extras(req)
    escort = _escort(req["escort"]) if req.get("escort") is not None else None
    if escort and (msgs or extras):
        raise Refused("an escort sends no messages, gear or destination")
    ended = req.get("ended") is True
    near_after = req.get("near")
    if near_after is not None:
        near_after = float(_num(near_after, 0, now + MAX_AHEAD, "near"))
    return Batch(sid=sid, person=person, spot=spot, started=started, rows=rows, msgs=msgs,
                 extras=extras, escort=escort, ended=ended, near_after=near_after, now=now)


def accept(db, body, sig_b64, now=None, changes=None):
    """Store a signed batch of live points in the log. Returns {last}.
    Raises Refused. With a list for changes, adds "started" when this batch
    began the session and "ended" when it ended it (dwp-api's nudges)."""
    b = parse(body, sig_b64, now)
    now, sid, person, spot, started = b.now, b.sid, b.person, b.spot, b.started
    rows, msgs, extras, escort, ended = b.rows, b.msgs, b.extras, b.escort, b.ended
    near_after = b.near_after
    p = db.execute("SELECT rider FROM people WHERE person = ?", (person,)).fetchone()
    rider = p["rider"] if p and p["rider"] else guest_name(person)
    with db:
        db.execute("BEGIN IMMEDIATE")
        old = db.execute("SELECT person, ended, dest, escort FROM live_sessions WHERE id = ?", (sid,)).fetchone()
        if old and old["person"] != person:
            raise Refused("that session is taken")
        if old and (old["escort"] is None) != (escort is None):
            raise Refused("a run can't become an escort, or an escort a run")
        if not old:
            db.execute("INSERT INTO live_sessions(id, person, rider, spot, started) VALUES (?, ?, ?, ?, ?)",
                       (sid, person, rider, spot, started))
        if escort:
            db.execute("UPDATE live_sessions SET escort = ?, escort_label = ?, escort_for = ? WHERE id = ?",
                       (*escort, sid))
        db.executemany("INSERT OR IGNORE INTO live_points(session, t, lat, lon, spd, hr) VALUES (?, ?, ?, ?, ?, ?)",
                       [(sid, *r) for r in rows])
        new = [m for m in msgs if not db.execute("SELECT 1 FROM live_messages WHERE session = ? AND id = ?",
                                                 (sid, m[0])).fetchone()]
        db.executemany("INSERT INTO live_messages(session, id, t, text, urgent, received) VALUES (?, ?, ?, ?, ?, ?)",
                       [(sid, *m, now) for m in new])
        db.execute("UPDATE live_sessions SET last = (SELECT max(t) FROM live_points WHERE session = :s),"
                   " spot = coalesce(:spot, spot), ended = CASE WHEN :ended THEN coalesce(ended, :now) ELSE ended END"
                   " WHERE id = :s", {"s": sid, "spot": spot, "ended": ended, "now": now})
        if old and extras.get("dest") and extras["dest"] != old["dest"]:
            # A destination set or changed during the run (not with its first batch).
            extras |= {"dest_seq": None, "dest_at": now}
        if extras:
            db.execute(f"UPDATE live_sessions SET {', '.join(f'{k} = ?' if k != 'dest_seq' else 'dest_seq = coalesce(dest_seq, 0) + 1' for k in extras)} WHERE id = ?",
                       (*(v for k, v in extras.items() if k != "dest_seq"), sid))
        s = db.execute("SELECT spot, started, last, went FROM live_sessions WHERE id = ?", (sid,)).fetchone()
        if not escort and s["spot"] and s["went"] is None and (s["last"] or 0) - s["started"] >= WENT_AFTER:
            gone = add_went(db, person, s["spot"], s["started"], datetime.fromtimestamp(now, HST))
            db.execute("UPDATE live_sessions SET went = ? WHERE id = ?", (gone or 0, sid))
        _prune(db, now)
    if changes is not None and not escort:
        changes += ["started"] * (not old) + ["ended"] * (ended and (not old or old["ended"] is None)) + \
            ["message"] * bool(new)
    last = db.execute("SELECT last FROM live_sessions WHERE id = ?", (sid,)).fetchone()["last"]
    out = {"last": last}
    if msgs:
        out["messages"] = [m[0] for m in msgs]
    if near_after is not None:
        out["near"] = near(db, sid, near_after, now)
    return out


def near(db, sid, after, now=None):
    """{now, riders} as live() gives them, but only the others within NEAR_M
    of session sid's latest point, live or asking for help, each with its
    points after `after` or else its latest point."""
    now = now if now is not None else time.time()
    me = db.execute("SELECT s.rider, p.lat, p.lon FROM live_sessions s JOIN live_points p ON p.session = s.id"
                    " WHERE s.id = ? ORDER BY p.t DESC LIMIT 1", (sid,)).fetchone()
    if not me:
        return {"now": now, "riders": [], "escorts": []}
    out = []
    for r in live(db, after=after, now=now)["riders"]:
        if r["rider"] == me["rider"] or not (r["state"] == "live" or (r["message"] or {}).get("urgent")):
            continue
        if not r["points"]:
            p = db.execute("SELECT t, lat, lon, spd, hr FROM live_points WHERE session = ? ORDER BY t DESC LIMIT 1",
                           (r["session"],)).fetchone()
            r["points"] = [[p["t"], p["lat"], p["lon"], p["spd"], p["hr"]]]
        last = r["points"][-1]
        if _metres(me, {"lat": last[1], "lon": last[2]}) <= NEAR_M:
            out.append(r)
    close = [e for e in escorts(db, after, now, latest_too=True) if e["session"] != sid
             and _metres(me, {"lat": e["points"][-1][1], "lon": e["points"][-1][2]}) <= NEAR_M]
    return {"now": now, "riders": out, "escorts": close}


GUEST_WORDS = (
    ["swift", "salty", "lucky", "sunny", "breezy", "steady", "bold", "quiet", "happy", "wild", "brave", "calm",
     "eager", "flying", "gliding", "rolling", "misty", "golden", "silver", "teal", "coral", "sandy", "stormy", "windy",
     "zippy", "jolly", "clever", "nimble", "plucky", "mellow", "frothy", "glassy"],
    ["honu", "nai'a", "mano", "kohola", "ulua", "opihi", "iwa", "nene", "pueo", "moa", "heron", "tern",
     "petrel", "gull", "otter", "seal", "dolphin", "orca", "marlin", "tuna", "wahoo", "mahi", "squid", "crab",
     "ray", "eel", "shark", "whale", "puffin", "pelican", "albatross", "osprey"])


def guest_name(person):
    """A name for a device not linked to a rider, from its person hash
    (hex): adjective-animal, the same every time. A person that isn't hex
    (a replay's "replay") is hashed first, so nothing asking it a name
    fails (#74)."""
    try:
        n = int(person[:8], 16)
    except ValueError:
        n = int(hashlib.sha256(person.encode()).hexdigest()[:8], 16)
    adj, animal = GUEST_WORDS
    return f"{adj[n % len(adj)]}-{animal[(n // len(adj)) % len(animal)]}".replace("'", "")


def _prune(db, now):
    gone = [r["id"] for r in db.execute("SELECT id FROM live_sessions WHERE coalesce(last, started) < ?",
                                        (now - LIVE_KEEP,))]
    for sid in gone:
        db.execute("DELETE FROM live_points WHERE session = ?", (sid,))
        db.execute("DELETE FROM live_messages WHERE session = ?", (sid,))
        db.execute("DELETE FROM live_sessions WHERE id = ?", (sid,))


def live(db, riders=None, after=0.0, now=None):
    """What the follow page shows: {now, riders: [{rider, session, spot,
    started, last, ended, state, replay, message, foil, board, destination,
    eta, points: [[t, lat, lon, spd, hr], ...]}]}. A session whose latest
    message is urgent stays for HELP_SHOWN."""
    now = now if now is not None else time.time()
    out = []
    for s in db.execute("SELECT s.*, m.id AS m_id, m.t AS m_t, m.text AS m_text, m.urgent AS m_urgent"
                        " FROM live_sessions s LEFT JOIN live_messages m ON m.session = s.id AND m.id ="
                        " (SELECT id FROM live_messages WHERE session = s.id ORDER BY t DESC, received DESC LIMIT 1)"
                        " WHERE s.last IS NOT NULL AND s.escort IS NULL AND (max(s.last, coalesce(s.ended, 0)) >= ?"
                        "  OR (m.urgent = 1 AND m.t >= ?)) ORDER BY s.rider, s.last DESC",
                        (now - FINISH_SHOWN, now - HELP_SHOWN)):
        if riders and s["rider"] not in riders:
            continue
        if out and out[-1]["rider"] == s["rider"]:
            continue  # a rider's latest session only
        pts = [[r["t"], r["lat"], r["lon"], r["spd"], r["hr"]] for r in db.execute(
            "SELECT t, lat, lon, spd, hr FROM live_points WHERE session = ? AND t > ? ORDER BY t", (s["id"], after))]
        if not after and len(pts) > TRAIL:
            step = math.ceil(len(pts) / TRAIL)
            pts = pts[::step] + ([pts[-1]] if (len(pts) - 1) % step else [])
        state = "ended" if s["ended"] is not None else "live" if s["last"] >= now - ACTIVE else "quiet"
        dest = {"name": s["dest"], "lat": s["dest_lat"], "lon": s["dest_lon"]} if s["dest"] else None
        out.append({"rider": s["rider"], "session": s["id"], "spot": s["spot"],
                    "started": s["started"], "last": s["last"], "ended": s["ended"], "state": state,
                    "replay": replay(s), "message": latest(s, now), "foil": s["foil"], "board": s["board"],
                    "destination": dest, "eta": eta(db, s["id"], dest) if dest and state == "live" else None,
                    "points": pts})
    return {"now": now, "riders": out, "escorts": escorts(db, after, now)}


def escorts(db, after=0.0, now=None, latest_too=False):
    """Live escorts (#68): [{name, session, label, icon, for, last, points}],
    points after `after` (0: the last ESCORT_TAIL); with latest_too, an
    escort with none after it still comes with its latest point. A device
    with two live escort sessions shows its latest only."""
    now = now if now is not None else time.time()
    out, seen = [], set()
    for s in db.execute("SELECT * FROM live_sessions WHERE escort IS NOT NULL AND ended IS NULL AND last >= ?"
                        " ORDER BY last DESC", (now - ACTIVE,)):
        if s["person"] in seen:
            continue
        seen.add(s["person"])
        pts = [[r["t"], r["lat"], r["lon"], r["spd"]] for r in db.execute(
            "SELECT t, lat, lon, spd FROM live_points WHERE session = ? AND t > ? ORDER BY t",
            (s["id"], after or s["last"] - ESCORT_TAIL))]
        if not pts and latest_too:
            pts = [[r["t"], r["lat"], r["lon"], r["spd"]] for r in db.execute(
                "SELECT t, lat, lon, spd FROM live_points WHERE session = ? ORDER BY t DESC LIMIT 1", (s["id"],))]
        out.append({"name": s["rider"], "session": s["id"], "label": s["escort_label"],
                    "icon": s["escort"] if s["escort"] != "escort" else ESCORT_ICON,
                    "for": json.loads(s["escort_for"] or "[]"), "last": s["last"], "points": pts})
    return sorted(out, key=lambda e: (e["label"] or e["name"]).lower())


def eta(db, sid, dest, window=None):
    """{km, kmh, minutes} to dest from the session's latest point: kmh is how
    fast they closed on it over the last ETA_WINDOW (it can be negative),
    minutes null unless they're getting closer."""
    last = db.execute("SELECT t, lat, lon FROM live_points WHERE session = ? ORDER BY t DESC LIMIT 1",
                      (sid,)).fetchone()
    if not last:
        return None
    first = db.execute("SELECT t, lat, lon FROM live_points WHERE session = ? AND t >= ? ORDER BY t LIMIT 1",
                       (sid, last["t"] - (window or ETA_WINDOW))).fetchone()
    to_go = _metres(last, {"lat": dest["lat"], "lon": dest["lon"]})
    out = {"km": round(to_go / 1000, 2), "kmh": None, "minutes": None}
    if first and last["t"] - first["t"] >= 15:
        closing = (_metres(first, {"lat": dest["lat"], "lon": dest["lon"]}) - to_go) / (last["t"] - first["t"])
        out["kmh"] = round(closing * 3.6, 1)
        if closing > 0.3:  # about 1 km/h: slower than that isn't getting there
            out["minutes"] = round(to_go / closing / 60)
    return out


def latest(s, now=None):
    """{id, t, text, urgent} from a live() row's m_ columns, else None; a
    plain one received over MESSAGE_SHOWN ago is gone (Dustin 2026-12-05),
    an urgent one stays."""
    if s["m_id"] and not s["m_urgent"] and now is not None and s["m_t"] < now - MESSAGE_SHOWN:
        return None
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
            for r in db.execute("SELECT * FROM live_sessions WHERE escort IS NULL AND (started > ? OR coalesce(ended, last) > ?)"
                                " ORDER BY started", (since, since))]


def _metres(a, b):
    la1, la2 = math.radians(a["lat"]), math.radians(b["lat"])
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin(math.radians(b["lon"] - a["lon"]) / 2) ** 2
    return 2 * 6371e3 * math.asin(math.sqrt(h))
