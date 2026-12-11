"""Live run notifications (dwp issues #43, #44): the apps register a push
token and say whose runs they want to hear about, and dwp-api tells them
when a live session (app_live.py) starts or ends.

    POST /v1/push  {key, platform, app, token, riders, started, ended,
                   messages, help, replays, guests, arriving, going}
                   -> {ok, riders, started, ended, messages, help, replays, guests, arriving, going}

Signed with the device's key like the run events. platform is "apns",
"apns-sandbox" (a debug build) or "fcm" (Android, dwp #48), app the bundle
id the token belongs to (the iPhone or the watch app; pro.downwind.app on
Android), riders "all" or a list of rider names (whose runs start, end,
messages and plans come through; arriving has its own riders),
started / ended / messages whether to notify on each (messages: the
quick messages riders send from a run, app_live.py), help whether urgent
messages ("Need help") from anyone come through (on unless it says
false: they go to every device with the app, whatever it follows),
replays whether replays (live/dwp-live-replay) count too (off unless asked
for), guests whether unknown riders (devices not linked to a rider, which
go live under a made-up name, app_live.guest_name) count too (off unless
asked for, Dustin 2026-12-05; their help requests reach everyone anyway),
going whether riders saying they're going to a run (run_events.py) count,
arriving the riders this device wants to hear are nearly there (dwp #75):
[{rider, minutes, every}], every true for every run, else `day` (the HST
date it was asked on; it lapses at that day's end and fires at most once).
Only this device hears it, and the rider is never told who asked. A number
there (the old app's setting for everyone) counts as none. token null (or
every switch off and no arriving) unregisters the device. Any device can register; it needn't be
linked to a rider.

What gets sent, checked every TICK seconds by the sender thread in dwp-api:

- started: a session's first point. A rider who starts again within
  RESTART of their last session ending is carrying on, so no second
  "started".
- ended: the app ended the session, or it went quiet for ACTIVE (15 min,
  the same rule as the bot's 🏁 posts), and no new session from that rider
  started within RESTART: the run, counted from the first session of the
  chain, is over.
- message: each quick message once, to devices with messages on that
  follow the rider. An urgent one goes to every device with help on,
  Time Sensitive on iOS; the message after an urgent one (often "I'm OK")
  goes to both, so everyone who heard about the trouble hears it's over.
  Replays send none.
- destination: a rider sets or changes where they're headed during a run
  (dwp #62), to the same devices as a plain message, with the ETA when
  there is one. Only the latest change; ended runs send none, and a replay's
  (dwp-live-replay --dest) goes to devices that take replays.
- arriving: a live rider is within the minutes a device asked for of
  their destination (dwp #67, #75: push_arrivals, per rider), by the ETA
  over both the last 30 s and ARRIVE_STEADY s, so a burst of speed isn't
  enough. Once per session, destination and threshold; a new destination
  can notify again, except a today-only request, which is used up.
- going: a rider says they're going to a run (the apps' Going, run_events.py),
  moves their start time, or takes it back ("not going" only after a
  "going" was handled). A rider's devices count once, hidden people never,
  unlinked devices only with guests. Each plan waits SETTLE after its
  latest change, so a quick undo or a few taps on the time send one
  notification or none, and nothing is sent once its start time has passed.
- never for escorts (app_live.py, dwp #68): they send no messages or
  destination, and their sessions don't start or end runs.
- never to the rider's own devices. Replays say they're replays, and the
  restart rule leaves them out (Dustin, for testing): each replay's start and
  end notify at once, and real runs and replays never carry each other on.
- each (session, kind) once (push_sent), whatever happens to the sends; an
  event older than LATE is marked sent without sending, so a sender that
  was off never floods anyone with old news.

APNs answers 410 or BadDeviceToken, FCM UNREGISTERED, for a token that's
gone: that device is dropped.

FCM messages are data only (no "notification"): the Android app always
builds the alert itself, so a tap opens the live map on the rider and the
app decides whether the watch shows it (apps/android/phone LiveAlerts.kt).
"""

import json
import threading
import time

from datetime import datetime, timedelta

from app_live import ACTIVE, after_urgent, eta, guest_name, km, position
from run_events import HST, RUN, Refused, current, person_of, verify

MAX_BODY = 8 * 1024
MAX_RIDERS = 50
PLATFORMS = ("apns", "apns-sandbox", "fcm")
APPS = ("pro.downwind.app", "pro.downwind.app.watch")
RESTART = 5 * 60   # a new session this soon after the last one carries the run on
LATE = 30 * 60     # older news than this is never sent
ARRIVE_STEADY = 120  # the longer window the arriving ETA must agree with
MAX_ARRIVING = 120   # minutes a device may ask for
MAX_ASKS = 50        # riders one device may ask about
TICK = 15
SETTLE = 60        # a plan must stand this long before it notifies
PLAN_DAYS = 2      # plans received this recently are looked at (run_events.MAX_AGE)
SPOTS = {"kihei": "Kīhei", "maliko": "Maliko"}
FOLLOW = "https://downwind.pro/live.html"

# Added after push_devices first shipped (run_events.connect).
PUSH_COLUMNS = {"replays": "INTEGER NOT NULL DEFAULT 0", "messages": "INTEGER NOT NULL DEFAULT 0",
                "help": "INTEGER NOT NULL DEFAULT 1", "guests": "INTEGER NOT NULL DEFAULT 0",
                "arriving": "INTEGER NOT NULL DEFAULT 0", "going": "INTEGER NOT NULL DEFAULT 0"}

SCHEMA = """
CREATE TABLE IF NOT EXISTS push_devices(   -- who wants live run notifications (app_push.py)
  person TEXT PRIMARY KEY,                 -- the device (hash of its key)
  platform TEXT NOT NULL,                  -- apns, apns-sandbox, fcm
  app TEXT NOT NULL,                       -- bundle id: the APNs topic
  token TEXT NOT NULL,
  riders TEXT,                             -- JSON list of riders; null: everyone
  started INTEGER NOT NULL,
  ended INTEGER NOT NULL,
  updated REAL NOT NULL,
  replays INTEGER NOT NULL DEFAULT 0,      -- 1: replays notify too
  messages INTEGER NOT NULL DEFAULT 0,     -- 1: quick messages from riders it follows
  help INTEGER NOT NULL DEFAULT 1,         -- 1: urgent messages from anyone
  guests INTEGER NOT NULL DEFAULT 0,       -- 1: unknown riders (devices not linked) too
  arriving INTEGER NOT NULL DEFAULT 0,     -- minutes: a rider that close to their destination (0: off)
  going INTEGER NOT NULL DEFAULT 0         -- 1: riders saying they're going to a run
);
CREATE TABLE IF NOT EXISTS push_arrivals(  -- "tell me when they're close" (dwp #75), one per device and rider
  person TEXT NOT NULL,                    -- the device asking (push_devices.person)
  rider TEXT NOT NULL,
  minutes INTEGER NOT NULL,
  day TEXT,                                -- HST date a today-only request is for; null: every run
  fired TEXT,                              -- HST date a today-only request was used
  PRIMARY KEY(person, rider)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS push_sent(      -- each (session, kind) is handled once
  session TEXT NOT NULL,                   -- a live session, or plan:<run>:<rider or device>
  kind TEXT NOT NULL,                      -- started, ended, message:<id>, plan:<event id>
  at REAL NOT NULL,
  sent INTEGER NOT NULL,                   -- devices it went to (0: skipped)
  PRIMARY KEY(session, kind)
) WITHOUT ROWID;
"""


def target(req):
    """(platform, app, token) from a request's push fields. Raises Refused."""
    platform, app, token = req.get("platform"), req.get("app"), req.get("token")
    if platform not in PLATFORMS:
        raise Refused(f"platform is one of {', '.join(PLATFORMS)}")
    if platform == "fcm":  # FCM registration tokens: case matters, and they have : - _
        if not isinstance(token, str) or not 8 <= len(token) <= 400 or \
                not all(c.isascii() and (c.isalnum() or c in ":-_") for c in token):
            raise Refused("token is the FCM registration token")
    else:
        if not isinstance(token, str) or not 8 <= len(token) <= 400 or not token.isalnum():
            raise Refused("token is the push token as hex")
        token = token.lower()
    if app not in APPS:
        raise Refused(f"app is one of {', '.join(APPS)}")
    return platform, app, token


def register(db, body, sig_b64, now=None):
    """Store (or drop) a device's push registration. Raises Refused."""
    now = now if now is not None else time.time()
    if len(body) > MAX_BODY:
        raise Refused("too big")
    try:
        req = json.loads(body)
        person, raw = person_of(req["key"])
    except (ValueError, KeyError, TypeError) as e:
        raise Refused("body must be a JSON object with the device's key") from e
    verify(raw, body, sig_b64 or "")
    token, started, ended = req.get("token"), req.get("started") is True, req.get("ended") is True
    messages, help_ = req.get("messages") is True, req.get("help") is not False
    going = req.get("going") is True
    asks = _asks(req.get("arriving"))
    if token is None or not (started or ended or messages or help_ or going or asks):
        db.execute("DELETE FROM push_devices WHERE person = ?", (person,))
        db.execute("DELETE FROM push_arrivals WHERE person = ?", (person,))
        return {"ok": True, "riders": None, "started": False, "ended": False, "messages": False, "help": False,
                "replays": False, "guests": False, "arriving": [], "going": False}
    platform, app, token = target(req)
    riders = req.get("riders", "all")
    if riders != "all":
        if not isinstance(riders, list) or len(riders) > MAX_RIDERS or \
                not all(isinstance(r, str) and 0 < len(r) <= 20 for r in riders):
            raise Refused(f'riders is "all" or a list of at most {MAX_RIDERS} names')
        riders = sorted({r.lower() for r in riders})
    replays, guests = req.get("replays") is True, req.get("guests") is True
    db.execute("INSERT INTO push_devices(person, platform, app, token, riders, started, ended, updated, replays,"
               " messages, help, guests, arriving, going) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
               " ON CONFLICT(person) DO UPDATE SET"
               " platform = excluded.platform, app = excluded.app, token = excluded.token, riders = excluded.riders,"
               " started = excluded.started, ended = excluded.ended, updated = excluded.updated,"
               " replays = excluded.replays, messages = excluded.messages, help = excluded.help, guests = excluded.guests,"
               " arriving = excluded.arriving, going = excluded.going",
               (person, platform, app, token, None if riders == "all" else json.dumps(riders),
                int(started), int(ended), now, int(replays), int(messages), int(help_), int(guests), 0,
                int(going)))
    db.execute("DELETE FROM push_arrivals WHERE person = ? AND rider NOT IN (%s)" % ",".join("?" * len(asks)),
               (person, *[a["rider"] for a in asks]))
    for a in asks:  # a changed request can fire again; the same one sent again keeps what it used
        db.execute("INSERT INTO push_arrivals(person, rider, minutes, day) VALUES (?, ?, ?, ?)"
                   " ON CONFLICT(person, rider) DO UPDATE SET minutes = excluded.minutes, day = excluded.day,"
                   " fired = CASE WHEN minutes = excluded.minutes AND day IS excluded.day THEN fired END",
                   (person, a["rider"], a["minutes"], a["day"]))
    return {"ok": True, "riders": riders, "started": started, "ended": ended, "messages": messages, "help": help_,
            "replays": replays, "guests": guests, "arriving": asks, "going": going}


def _asks(v):
    """A registration's arriving requests: [{rider, minutes, day}], day
    null for every run. Raises Refused."""
    if v is None or (isinstance(v, int) and not isinstance(v, bool)):
        return []  # the old app's one setting for everyone: dropped (dwp #75)
    if not isinstance(v, list) or len(v) > MAX_ASKS:
        raise Refused(f"arriving is a list of at most {MAX_ASKS} {{rider, minutes, every}}")
    out = {}
    for a in v:
        r, m = a.get("rider") if isinstance(a, dict) else None, a.get("minutes") if isinstance(a, dict) else None
        if not isinstance(r, str) or not 0 < len(r) <= 40 or not isinstance(m, int) or isinstance(m, bool) \
                or not 0 < m <= MAX_ARRIVING:
            raise Refused(f"each arriving is {{rider, minutes (1 to {MAX_ARRIVING}), every}}")
        day = None if a.get("every") is True else a.get("day")
        if day is not None:
            try:
                day = datetime.strptime(day, "%Y-%m-%d").date().isoformat()
            except (TypeError, ValueError) as e:
                raise Refused("a today-only arriving has its day, YYYY-MM-DD") from e
        out[r.lower()] = {"rider": r.lower(), "minutes": m, "day": day}
    return sorted(out.values(), key=lambda a: a["rider"])


def _chain_start(db, s):
    """When the run that session s carries on began: walk back through the
    rider's sessions that each started within RESTART of the last ending."""
    start, seen = s["started"], {s["id"]}
    if s["replay_of"] is not None:
        return start
    while True:
        prev = db.execute("SELECT id, started FROM live_sessions WHERE rider = ? AND replay_of IS NULL AND id NOT IN (%s)"
                          " AND started < ? AND coalesce(ended, last, started) >= ? ORDER BY started DESC LIMIT 1"
                          % ",".join("?" * len(seen)), (s["rider"], *seen, start, start - RESTART)).fetchone()
        if not prev:
            return start
        seen.add(prev["id"])
        start = prev["started"]


def due(db, now=None):
    """The notifications to send now: [{session, kind, rider, ...}], each
    with `at` (when it happened) and `skip` (mark it handled, send
    nothing). Doesn't mark anything."""
    now = now if now is not None else time.time()
    out = []
    rows = db.execute("SELECT s.* FROM live_sessions s WHERE s.last IS NOT NULL AND s.escort IS NULL AND"
                      " (NOT EXISTS (SELECT 1 FROM push_sent p WHERE p.session = s.id AND p.kind = 'started')"
                      "  OR NOT EXISTS (SELECT 1 FROM push_sent p WHERE p.session = s.id AND p.kind = 'ended'))"
                      " ORDER BY s.started").fetchall()
    for s in rows:
        handled = {r[0] for r in db.execute("SELECT kind FROM push_sent WHERE session = ?", (s["id"],))}
        replay = s["replay_of"] is not None
        if "started" not in handled:
            carries_on = not replay and db.execute(
                "SELECT 1 FROM live_sessions WHERE rider = ? AND id != ? AND replay_of IS NULL AND started < ?"
                " AND coalesce(ended, last, started) >= ?",
                (s["rider"], s["id"], s["started"], s["started"] - RESTART)).fetchone()
            at = s["started"]
            out.append({"kind": "started", "s": s, "at": at, "skip": bool(carries_on) or at < now - LATE})
        if "ended" not in handled:
            end = s["ended"] if s["ended"] is not None else (s["last"] if s["last"] < now - ACTIVE else None)
            if end is None or now < end + (0 if replay else RESTART):
                continue  # still going, or wait to see whether it carries on
            later = not replay and db.execute(
                "SELECT 1 FROM live_sessions WHERE rider = ? AND id != ? AND replay_of IS NULL AND started > ?"
                " AND started <= ?", (s["rider"], s["id"], s["started"], end + RESTART)).fetchone()
            out.append({"kind": "ended", "s": s, "at": end, "skip": bool(later) or end < now - LATE})
    for m in db.execute("SELECT * FROM live_messages m WHERE NOT EXISTS (SELECT 1 FROM push_sent p"
                        " WHERE p.session = m.session AND p.kind = 'message:' || m.id) ORDER BY received, t").fetchall():
        sess = db.execute("SELECT * FROM live_sessions WHERE id = ?", (m["session"],)).fetchone()
        msg = {"id": m["id"], "t": m["t"], "text": m["text"], "urgent": bool(m["urgent"]),
               "after_urgent": after_urgent(db, m["session"], m["t"], m["id"])}
        out.append({"kind": "message", "s": sess, "m": msg, "at": m["received"],
                    "skip": sess["replay_of"] is not None or m["received"] < now - LATE})
    for sess in db.execute("SELECT * FROM live_sessions s WHERE dest_seq IS NOT NULL AND dest IS NOT NULL"
                           " AND NOT EXISTS (SELECT 1 FROM push_sent p WHERE p.session = s.id"
                           " AND p.kind = 'destination:' || s.dest_seq)").fetchall():
        out.append({"kind": "destination", "s": sess, "at": sess["dest_at"],
                    "skip": sess["ended"] is not None or sess["dest_at"] < now - LATE})
    today = datetime.fromtimestamp(now, HST).date().isoformat()
    for sess in db.execute("SELECT * FROM live_sessions WHERE ended IS NULL AND dest IS NOT NULL AND last >= ?",
                           (now - ACTIVE,)).fetchall():
        asked = [r[0] for r in db.execute(
            "SELECT DISTINCT minutes FROM push_arrivals WHERE rider = ? AND (day IS NULL OR"
            " (day = ? AND fired IS NULL)) ORDER BY 1", (sess["rider"], today))]
        if not asked:
            continue
        dest = {"name": sess["dest"], "lat": sess["dest_lat"], "lon": sess["dest_lon"]}
        quick, steady = eta(db, sess["id"], dest), eta(db, sess["id"], dest, window=ARRIVE_STEADY)
        if not quick or quick["minutes"] is None or steady["minutes"] is None:
            continue
        mins = max(quick["minutes"], steady["minutes"])
        for n in asked:
            kind = f"arriving:{sess['dest_seq'] or 0}:{n}"
            if mins <= n and not db.execute("SELECT 1 FROM push_sent WHERE session = ? AND kind = ?",
                                            (sess["id"], kind)).fetchone():
                out.append({"kind": "arriving", "s": sess, "n": n, "eta": quick | {"minutes": mins},
                            "at": now, "skip": False, "day": today})
    out.extend(_plans(db, now))
    return out


def _start(run, at):
    """When a run's plan starts (epoch seconds), from its HST day and HH:MM."""
    day = RUN.match(run).group(1)
    return datetime.fromisoformat(f"{day}T{at}:00").replace(tzinfo=HST).timestamp()


def _plans(db, now):
    """Due going / not-going notifications: each rider's (or unlinked
    device's) latest plan per run, once it has stood for SETTLE."""
    since = datetime.fromtimestamp(now, HST) - timedelta(days=PLAN_DAYS)
    rows = db.execute("SELECT e.*, p.rider, p.vouched_by FROM events e LEFT JOIN people p USING (person)"
                      " WHERE e.cmd IN ('going', 'not-going') AND e.received >= ? AND NOT coalesce(p.hidden, 0)"
                      " ORDER BY e.person, e.seq", (since.isoformat(timespec="seconds"),)).fetchall()
    latest = {}
    for r in rows:  # as run_events.current: within a device the highest seq, between devices the latest ts
        k = (r["rider"] or r["vouched_by"] or r["person"], r["run"])
        old = latest.get(k)
        if old is None or old["person"] == r["person"] or \
                datetime.fromisoformat(r["ts"]) >= datetime.fromisoformat(old["ts"]):
            latest[k] = r
    out = []
    for (who, run), e in latest.items():
        received = datetime.fromisoformat(e["received"]).timestamp()
        if received > now - SETTLE or not RUN.match(run):
            continue
        sid, kind = f"plan:{run}:{who}", f"plan:{e['id']}"
        if db.execute("SELECT 1 FROM push_sent WHERE session = ? AND kind = ?", (sid, kind)).fetchone():
            continue
        prev = db.execute("SELECT e.cmd, e.at FROM push_sent s JOIN events e ON s.kind = 'plan:' || e.id"
                          " WHERE s.session = ? ORDER BY s.at DESC, e.id DESC LIMIT 1", (sid,)).fetchone()
        was = prev["at"] if prev and prev["cmd"] == "going" else None
        if e["cmd"] == "going":
            at, moved, quiet = e["at"], was, e["at"] == was  # the same plan again from another device
        else:
            at, moved, quiet = was, None, was is None  # nothing was said, so nothing to take back
        rider = e["rider"] or guest_name(e["person"])
        s = {"id": sid, "rider": rider, "person": e["person"], "replay_of": None,
             "spot": RUN.match(run).group(2), "run": run}
        out.append({"kind": e["cmd"], "s": s, "plan": kind, "at_clock": at, "moved": moved, "at": received,
                    "skip": quiet or received < now - LATE or _start(run, at) < now})
    return out


def _going_too(db, s):
    """Who else is going to a run, for the body: "Dustin, Walter and 2 more"."""
    known, others = [], 0
    for st in current(db, s["run"], public=True):
        if st["cmd"] != "going" or st["person"] in (s["rider"], s["person"]):
            continue
        if st["known"]:
            known.append(st["person"].title())
        else:
            others += 1
    names = sorted(known) + ([f"{others} more"] if others else [])
    if not names:
        return None
    return names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1]


def _kind(n):
    """push_sent's kind for a due notification."""
    if n["kind"] == "message":
        return f"message:{n['m']['id']}"
    if n["kind"] == "destination":
        return f"destination:{n['s']['dest_seq']}"
    if n["kind"] == "arriving":
        return f"arriving:{n['s']['dest_seq'] or 0}:{n['n']}"
    if n["kind"] in ("going", "not-going"):
        return n["plan"]
    return n["kind"]


def message(db, n):
    """The alert for a due notification: {title, body, data}."""
    s = n["s"]
    who = s["rider"].title()
    where = f" at {SPOTS[s['spot']]}" if s["spot"] in SPOTS else ""
    replay = s["replay_of"] is not None
    data = {"kind": n["kind"], "rider": s["rider"], "session": s["id"], "replay": replay,
            "url": f"{FOLLOW}?riders={s['rider']}"}
    if n["kind"] in ("going", "not-going"):
        run, at = s["run"], n["at_clock"]
        spot = SPOTS.get(s["spot"], s["spot"])
        day = RUN.match(run).group(1)
        today = datetime.fromtimestamp(n["at"], HST).date()
        when = f"at {at}" if day == today.isoformat() else \
            f"tomorrow at {at}" if day == (today + timedelta(days=1)).isoformat() else f"on {day} at {at}"
        data |= {"spot": s["spot"], "run": run, "at": n["at_clock"], "url": f"https://downwind.pro/{s['spot']}.html"}
        if n["kind"] == "not-going":
            return {"title": f"{who} isn't going to {spot} {when} anymore", "body": "Tap to see who's going.",
                    "data": data}
        too = _going_too(db, s)
        title = f"{who} is going to {spot} {'now ' if n['moved'] else ''}{when}"
        return {"title": title, "body": f"Also going: {too}." if too else "Tap to see who's going.", "data": data}
    if n["kind"] == "message":
        m = n["m"]
        data |= {"text": m["text"], "urgent": m["urgent"]}
        when = datetime.fromtimestamp(m["t"], HST).strftime("%H:%M")
        p = position(db, s["id"], m["t"])
        body = f"{when}{where}."
        if m["urgent"] and p["lat"] is not None:
            body += f" Last position {p['lat']:.5f}, {p['lon']:.5f}."
        elif m["after_urgent"]:
            body += " After asking for help."
        return {"title": f"{who}: {m['text']}", "body": body + " Tap for the map.", "data": data,
                "urgent": m["urgent"]}
    if n["kind"] == "destination":
        dest = {"name": s["dest"], "lat": s["dest_lat"], "lon": s["dest_lon"]}
        data |= {"destination": s["dest"]}
        e = eta(db, s["id"], dest)
        body = datetime.fromtimestamp(s["dest_at"], HST).strftime("%H:%M") + f"{where}."
        if e and e.get("minutes") is not None:
            body += f" {e['km']:.1f} km, about {round(e['minutes'])} min at the current speed."
        elif e:
            body += f" {e['km']:.1f} km away."
        return {"title": f"{'Replay: ' if replay else ''}{who} is heading to {s['dest']}", "body": body + " Tap for the map.", "data": data}
    if n["kind"] == "arriving":
        e = n["eta"]
        data |= {"destination": s["dest"]}
        mins = max(1, round(e["minutes"]))
        return {"title": f"{'Replay: ' if replay else ''}{who} is about {mins} min from {s['dest']}",
                "body": f"{e['km']:.1f} km to go at {e['kmh']:.1f} km/h. Tap for the map.", "data": data}
    if n["kind"] == "started":
        if replay:
            return {"title": f"Replay: {who}'s run{where}", "body": "Playing again now. Tap to watch.", "data": data}
        return {"title": f"{who} started a run{where}", "body": "Tap to follow live.", "data": data}
    start = _chain_start(db, s)
    end = min(s["ended"] or s["last"], s["last"])
    mins = max(0, round((end - start) / 60))
    took = f"{mins // 60} h {mins % 60:02d} min" if mins >= 60 else f"{mins} min"
    dist = km(db, s["id"])
    how = f"{took}, {dist:.1f} km" if dist else took
    if replay:
        return {"title": f"Replay of {who}'s run{where} ended", "body": how, "data": data}
    if s["ended"] is not None:
        return {"title": f"{who} finished a run{where}", "body": how, "data": data}
    return {"title": f"{who}'s run{where} went quiet", "body": f"No signal for 15 min ({how}).", "data": data}


def recipients(db, n):
    """The devices that asked for this notification, never the rider's own."""
    s, kind = n["s"], n["kind"]
    m = n.get("m")
    out = []
    for d in db.execute("SELECT d.*, p.rider AS own FROM push_devices d LEFT JOIN people p USING (person)"):
        if d["own"] == s["rider"] or d["person"] == s["person"]:  # a guest has no rider, only its device
            continue
        if m and d["help"] and (m["urgent"] or m["after_urgent"]):
            out.append(dict(d))  # help requests (and their answer) reach everyone, whatever they follow
            continue
        if kind == "arriving":
            if not db.execute("SELECT 1 FROM push_arrivals WHERE person = ? AND rider = ? AND minutes = ? AND"
                              " (day IS NULL OR (day = ? AND fired IS NULL))",
                              (d["person"], s["rider"], n["n"], n["day"])).fetchone():
                continue
            if s["replay_of"] is not None and not d["replays"]:
                continue
            out.append(dict(d))  # asked about this rider by name: riders and guests don't matter
            continue
        if not d["messages" if kind in ("message", "destination") else "going" if kind in ("going", "not-going")
                   else kind] or (m and m["urgent"]):
            continue
        if s["replay_of"] is not None and not d["replays"]:
            continue
        if s["replay_of"] is None and s["rider"] == guest_name(s["person"]):  # an unknown rider: only if asked for, whatever riders says
            if not d["guests"]:
                continue
        elif d["riders"] is not None and s["rider"] not in json.loads(d["riders"]):
            continue
        out.append(dict(d))
    return out


def tick(db, send, now=None):
    """Send what's due. send(device, message) -> "ok", "gone" (drop the
    device) or "failed". Returns [(session, kind, devices sent)]."""
    now = now if now is not None else time.time()
    done = []
    for n in due(db, now):
        sent = 0
        if not n["skip"]:
            msg = message(db, n)
            for d in recipients(db, n):
                r = send(d, msg)
                if r == "ok":
                    sent += 1
                elif r == "gone":
                    db.execute("DELETE FROM push_devices WHERE person = ? AND token = ?", (d["person"], d["token"]))
                if n["kind"] == "arriving":  # a today-only request is used, whatever the send did
                    db.execute("UPDATE push_arrivals SET fired = ? WHERE person = ? AND rider = ? AND day = ?",
                               (n["day"], d["person"], n["s"]["rider"], n["day"]))
        db.execute("INSERT OR IGNORE INTO push_sent(session, kind, at, sent) VALUES (?, ?, ?, ?)",
                   (n["s"]["id"], _kind(n), now, sent))
        done.append((n["s"]["id"], _kind(n), sent))
    db.execute("DELETE FROM push_sent WHERE at < ?", (now - 7 * 86400,))
    return done


class APNs:
    """Sends alerts with token-based auth (a .p8 key) over HTTP/2."""

    HOSTS = {"apns": "https://api.push.apple.com", "apns-sandbox": "https://api.sandbox.push.apple.com"}
    JWT_AGE = 40 * 60  # Apple: refresh at most every 20 min, at least every 60

    def __init__(self, key_file, key_id, team_id, log=print):
        from cryptography.hazmat.primitives.serialization import load_pem_private_key
        import httpx
        with open(key_file, "rb") as f:
            self.key = load_pem_private_key(f.read(), password=None)
        self.key_id, self.team_id, self.log = key_id, team_id, log
        self.client = httpx.Client(http2=True, timeout=10)
        self.jwt, self.jwt_at = None, 0

    def token(self):
        import base64
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import ec
        from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
        now = time.time()
        if self.jwt and now - self.jwt_at < self.JWT_AGE:
            return self.jwt

        def b64(b):
            return base64.urlsafe_b64encode(b).rstrip(b"=").decode()
        head = b64(json.dumps({"alg": "ES256", "kid": self.key_id}).encode())
        claims = b64(json.dumps({"iss": self.team_id, "iat": int(now)}).encode())
        der = self.key.sign(f"{head}.{claims}".encode(), ec.ECDSA(hashes.SHA256()))
        r, s = decode_dss_signature(der)
        self.jwt, self.jwt_at = f"{head}.{claims}.{b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}", now
        return self.jwt

    def __call__(self, device, msg):
        body = {"aps": {"alert": {"title": msg["title"], "body": msg["body"]}, "sound": "default",
                        "thread-id": msg["data"]["session"]}, **msg["data"]}
        if msg.get("urgent"):  # needs the Time Sensitive Notifications capability in the app
            body["aps"]["interruption-level"] = "time-sensitive"
        try:
            r = self.client.post(f"{self.HOSTS[device['platform']]}/3/device/{device['token']}",
                                 json=body, headers={
                                     "authorization": f"bearer {self.token()}", "apns-topic": device["app"],
                                     "apns-push-type": "alert", "apns-priority": "10",
                                     "apns-collapse-id": f"{msg['data']['session'][:40]}-{msg['data']['kind']}"})
        except Exception as e:  # network trouble: this one is lost, the next tick goes on
            self.log(f"push to {device['person'][:8]} failed: {e}")
            return "failed"
        if r.status_code == 200:
            return "ok"
        why = ""
        try:
            why = r.json().get("reason", "")
        except ValueError:
            pass
        self.log(f"push to {device['person'][:8]}: {r.status_code} {why}")
        if r.status_code == 410 or why in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"):
            return "gone"
        return "failed"


class FCM:
    """Sends to Android over FCM HTTP v1 with a Firebase service account key
    (the JSON file): an OAuth token from Google, kept until near its end."""

    SCOPE = "https://www.googleapis.com/auth/firebase.messaging"

    def __init__(self, key_file, log=print):
        from cryptography.hazmat.primitives.serialization import load_pem_private_key
        import httpx
        with open(key_file) as f:
            sa = json.load(f)
        self.email, self.project = sa["client_email"], sa["project_id"]
        self.token_uri = sa.get("token_uri", "https://oauth2.googleapis.com/token")
        self.key = load_pem_private_key(sa["private_key"].encode(), password=None)
        self.log = log
        self.client = httpx.Client(timeout=10)
        self.access, self.access_until = None, 0

    def assertion(self, now):
        """The signed JWT (RS256) traded for an access token."""
        import base64
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import padding

        def b64(b):
            return base64.urlsafe_b64encode(b).rstrip(b"=").decode()
        head = b64(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
        claims = b64(json.dumps({"iss": self.email, "scope": self.SCOPE, "aud": self.token_uri,
                                 "iat": int(now), "exp": int(now) + 3600}).encode())
        sig = self.key.sign(f"{head}.{claims}".encode(), padding.PKCS1v15(), hashes.SHA256())
        return f"{head}.{claims}.{b64(sig)}"

    def token(self):
        now = time.time()
        if self.access and now < self.access_until:
            return self.access
        r = self.client.post(self.token_uri, data={
            "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion": self.assertion(now)})
        r.raise_for_status()
        j = r.json()
        self.access, self.access_until = j["access_token"], now + int(j.get("expires_in", 3600)) - 300
        return self.access

    @staticmethod
    def body(device, msg):
        """The v1 message: data only (strings), high priority, gone once it's old news."""
        d = msg["data"]
        data = {"title": msg["title"], "body": msg["body"],
                **{k: (("1" if v else "0") if isinstance(v, bool) else str(v)) for k, v in d.items()}}
        return {"message": {"token": device["token"], "data": data, "android": {
            "priority": "high", "ttl": f"{LATE}s", "collapse_key": f"{d['session'][:40]}-{d['kind']}"}}}

    def __call__(self, device, msg):
        try:
            r = self.client.post(f"https://fcm.googleapis.com/v1/projects/{self.project}/messages:send",
                                 json=self.body(device, msg), headers={"authorization": f"Bearer {self.token()}"})
        except Exception as e:  # network trouble (or the token): this one is lost, the next tick goes on
            self.log(f"push to {device['person'][:8]} failed: {e}")
            return "failed"
        if r.status_code == 200:
            return "ok"
        if r.status_code == 401:
            self.access = None  # take a new access token next time
        why, text = "", ""
        try:
            err = r.json().get("error", {})
            text = err.get("message", "")
            why = next((x.get("errorCode", "") for x in err.get("details", []) if "errorCode" in x), err.get("status", ""))
        except (ValueError, AttributeError):
            pass
        self.log(f"push to {device['person'][:8]}: {r.status_code} {why} {text}".rstrip())
        if why in ("UNREGISTERED", "SENDER_ID_MISMATCH") or \
                (why == "INVALID_ARGUMENT" and "registration token" in text.lower()):
            return "gone"
        return "failed"


class Senders:
    """Sends each device's alert with its platform's sender; a platform with
    no sender set up fails (the device stays registered)."""

    def __init__(self, apns=None, fcm=None):
        self.by = {k: v for k, v in (("apns", apns), ("apns-sandbox", apns), ("fcm", fcm)) if v}

    def __bool__(self):
        return bool(self.by)

    def __call__(self, device, msg):
        send = self.by.get(device["platform"])
        return send(device, msg) if send else "failed"


class Waker:
    """What wakes the sender: dwp-api pokes it when something it might send
    about changes (a live batch written, a plan, a device registering, an
    export finished), and it sleeps until then, or until next_due's next
    deadline. Nothing to send means no reads at all."""

    def __init__(self):
        self.event = threading.Event()

    def poke(self):
        self.event.set()

    def wait(self, timeout):
        """True if poked; timeout None waits for a poke alone."""
        got = self.event.wait(timeout)
        self.event.clear()
        return got


def _epoch(iso):
    return datetime.fromisoformat(iso).timestamp()


def next_due(db, now=None):
    """When something already in the log comes due by the clock alone,
    with no new batch to poke: a run's end (or quiet end) once RESTART has
    passed, and a plan once it has stood for SETTLE. None when nothing is
    waiting on the clock. Arrivals are found on the batches that move
    riders closer, so they need no deadline."""
    now = now if now is not None else time.time()
    times = []
    for s in db.execute("SELECT s.ended, s.last, s.replay_of FROM live_sessions s"
                        " WHERE s.last IS NOT NULL AND s.escort IS NULL AND NOT EXISTS"
                        " (SELECT 1 FROM push_sent p WHERE p.session = s.id AND p.kind = 'ended')"):
        if s["ended"] is not None:  # due() waits RESTART to see whether it carries on
            at = s["ended"] + (0 if s["replay_of"] is not None else RESTART)
        else:  # a quiet end; RESTART has long passed by then
            at = s["last"] + ACTIVE
        if at >= now - LATE:  # older is skipped on the next tick anyway
            times.append(at)
    since = datetime.fromtimestamp(now - SETTLE - 60, HST).isoformat(timespec="seconds")
    for e in db.execute("SELECT received FROM events WHERE cmd IN ('going', 'not-going') AND received >= ?",
                        (since,)):
        times.append(_epoch(e["received"]) + SETTLE)
    later = [t for t in times if t > now]
    return min(later) + 1 if later else None  # a tick just ran: what was due then is handled


GAP = 2  # at least this long between ticks, however often it's poked


def run(db_path, send, log=print, waker=None):
    """The sender loop dwp-api runs in a thread when it has an APNs or FCM
    key. With a Waker it runs when poked or when next_due says; without
    one, every TICK."""
    import app_exports
    import run_events
    db = run_events.connect(db_path)
    while True:
        began = time.time()
        try:
            for sid, kind, n in tick(db, send):
                if n:
                    log(f"push {kind} {sid[:8]} to {n} devices")
        except Exception as e:  # keep going; a bad tick must not stop notifications for good
            log(f"push tick failed: {e}")
        try:
            if app_exports.notify(db, send):
                log("push export done")
        except Exception as e:
            log(f"export push failed: {e}")
        if waker is None:
            time.sleep(TICK)
            continue
        try:
            nxt = next_due(db)
        except Exception as e:
            log(f"push next_due failed: {e}")
            nxt = time.time() + TICK
        waker.wait(None if nxt is None else max(0.0, nxt - time.time()))
        time.sleep(max(0.0, began + GAP - time.time()))  # coalesce a burst of pokes
