"""Health extras from the phone apps: what Apple Health (or Health Connect)
knows about a workout that a GPX doesn't carry, some of it only known
after the run (heart rate recovery, the effort score, the day's resting
heart rate). The phone looks at the rider's recent workouts, whatever
recorded them, and sends each one's extras; it sends a workout again when
they change, the last send winning.

    POST /v1/health/extras {key, workouts: [{id, start, end, source, extras}]}

id is the workout's own id (HealthKit's UUID), start and end ISO times
with an offset, source what recorded it ("Workout", "Downwind Pro",
"HealthFit"), extras an object of:

    resting_hr      bpm, that day's resting heart rate
    hr_recovery     bpm dropped in the minute after the workout
    active_kcal     active energy
    water_temp_c    water temperature (Apple Watch Ultra)
    effort          the workout's effort score, 1-10
    zones           heart rate zones the workout was recorded with, as
                    [{lower, upper, seconds}] in bpm (Apple's zones for
                    the person; lower or upper null at the ends)

Any of them may be missing. Nothing here knows the dwp runs: the database
matches a workout to the rider's run it overlaps most (run_health_match,
db/schema.sql), so it can come before the run is imported, and works for
runs the app didn't record. db/run-events-sync copies them out after a
seq (GET /v1/health/extras?after=N), like the events.

Only a device linked to a rider sends them; an unlinked one is refused
like an upload, and the app keeps them until it's linked.
"""

import json
import re
from datetime import datetime, timedelta

from run_events import Refused, person_of, verify, HST

MAX_BODY = 64 * 1024
MAX_WORKOUTS = 50
MAX_AGE = timedelta(days=400)
ID = re.compile(r"^[0-9A-Za-z._:-]{8,80}$")
NUMBERS = {"resting_hr": (20, 150), "hr_recovery": (-50, 150), "active_kcal": (0, 20000),
           "water_temp_c": (-5, 45), "effort": (0, 10)}

SCHEMA = """
CREATE TABLE IF NOT EXISTS workout_health(  -- health extras per workout (app_health.py)
  rider TEXT NOT NULL,
  workout TEXT NOT NULL,                 -- the workout's id on the phone
  person TEXT NOT NULL,                  -- the device that sent it last
  start TEXT NOT NULL,
  "end" TEXT NOT NULL,
  source TEXT,
  extras TEXT NOT NULL,                  -- JSON, as checked by _extras
  received TEXT NOT NULL,
  seq INTEGER NOT NULL,                  -- bumped on every change; the sync reads after it
  PRIMARY KEY (rider, workout)
);
CREATE INDEX IF NOT EXISTS workout_health_seq ON workout_health(seq);
"""


def _time(v, what):
    try:
        t = datetime.fromisoformat(v)
    except (TypeError, ValueError) as e:
        raise Refused(f"{what} is an ISO time") from e
    if t.tzinfo is None:
        raise Refused(f"{what} needs an offset")
    return t


def _num(v, lo, hi, what):
    if v is None:
        return None
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not lo <= v <= hi:
        raise Refused(f"{what} is a number from {lo} to {hi}")
    return v


def _extras(x):
    if not isinstance(x, dict):
        raise Refused("extras is an object")
    out = {k: _num(x.get(k), lo, hi, k) for k, (lo, hi) in NUMBERS.items()}
    zones = x.get("zones")
    if zones is not None:
        if not isinstance(zones, list) or not 1 <= len(zones) <= 10:
            raise Refused("zones is a list of up to 10 zones")
        out["zones"] = [{"lower": _num(z.get("lower"), 20, 250, "a zone's lower"),
                         "upper": _num(z.get("upper"), 20, 250, "a zone's upper"),
                         "seconds": _num(z.get("seconds"), 0, 7 * 86400, "a zone's seconds")}
                        if isinstance(z, dict) else Refused("a zone is an object") for z in zones]
        if any(isinstance(z, Refused) for z in out["zones"]):
            raise Refused("a zone is an object")
    return {k: v for k, v in out.items() if v is not None}


def accept(db, body, sig_b64, now=None):
    """Store a signed {key, workouts}. Returns {stored: [ids]}: every id
    sent, so the app can forget them, changed or not. Raises Refused."""
    if len(body) > MAX_BODY:
        raise Refused("too big")
    try:
        req = json.loads(body)
        person, raw = person_of(req["key"])
    except (ValueError, KeyError, TypeError) as e:
        raise Refused("body must be a JSON object with the device's key") from e
    verify(raw, body, sig_b64 or "")
    p = db.execute("SELECT rider FROM people WHERE person = ?", (person,)).fetchone()
    if not p or not p["rider"]:
        raise Refused("this device isn't linked to a rider yet")
    workouts = req.get("workouts")
    if not isinstance(workouts, list) or len(workouts) > MAX_WORKOUTS:
        raise Refused(f"workouts is a list of at most {MAX_WORKOUTS}")
    now = now or datetime.now(HST)
    rows = []
    for w in workouts:
        if not isinstance(w, dict) or not isinstance(w.get("id"), str) or not ID.match(w["id"]):
            raise Refused("each workout has an id")
        start, end = _time(w.get("start"), "start"), _time(w.get("end"), "end")
        if not start < end <= start + timedelta(hours=12) or start < now - MAX_AGE:
            raise Refused("start and end are out of range")
        source = w.get("source")
        if source is not None and (not isinstance(source, str) or len(source) > 60):
            raise Refused("source is a name")
        rows.append((w["id"], start.isoformat(), end.isoformat(), source,
                     json.dumps(_extras(w.get("extras")), sort_keys=True)))
    received = now.astimezone(HST).isoformat(timespec="seconds")
    with db:
        db.execute("BEGIN IMMEDIATE")
        for wid, start, end, source, extras in rows:
            old = db.execute("SELECT start, \"end\", source, extras FROM workout_health WHERE rider = ? AND workout = ?",
                             (p["rider"], wid)).fetchone()
            if old and tuple(old) == (start, end, source, extras):
                continue
            seq = db.execute("SELECT coalesce(max(seq), 0) + 1 FROM workout_health").fetchone()[0]
            db.execute("INSERT OR REPLACE INTO workout_health(rider, workout, person, start, \"end\", source, extras,"
                       " received, seq) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                       (p["rider"], wid, person, start, end, source, extras, received, seq))
    return {"stored": [r[0] for r in rows]}


def after(db, seq, limit=1000):
    """For the sync: workouts changed after seq, oldest change first."""
    return [{"rider": r["rider"], "workout": r["workout"], "start": r["start"], "end": r["end"],
             "source": r["source"], "extras": json.loads(r["extras"]), "received": r["received"],
             "seq": r["seq"]}
            for r in db.execute("SELECT * FROM workout_health WHERE seq > ? ORDER BY seq LIMIT ?", (seq, limit))]
