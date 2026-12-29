"""Edits queued on the apps and the rider's site (dwp #175, live/API.md
"Edits"): dwp-api's dwp/api/edit {edit: {id, rider, run, field, from, to,
...}}. Each says what a field was when the rider asked (from) and what it's
to be (to). The field is read as it is now:

- already `to`: same, nothing to do (two devices asking for the same
  thing don't conflict);
- `from`: the edit is applied;
- anything else: a conflict, and what it is goes back as `current`.

An object value is compared key by key, only the keys `to` has, and a key
already at its `to` is left out of the `from` check: a second save that
carries a first one's change again (a page that hadn't seen it published
yet) applies the rest instead of conflicting over it. Text
without regard to case, times to within half a second. The answer goes
back as dwp/bot/edit {edit, state, current?, why?}; the change is
published shortly after, once for a burst of edits.

Only the Python standard library, like db/.
"""

import json
import os
import re
import tempfile
import threading
import time
import urllib.error
import urllib.parse

import import_queue
import originals
import phone_uploads
import run_edits
from run_edits import RUN_ID, GEAR_KIND, GEAR_NAME_MAX, kept_span, raw_span, split_change, split_off, unsplit_change
import common
from common import DWP_DB_DIR, Unavailable, rider_name_sql, rider_name_value, sql_str, strict, tail
import dwp_publish  # db/, which common puts on the path


class Refused(Exception):
    """The edit can't be done: refused, with why."""


class Failed(Exception):
    """The change should have worked and didn't."""


class Waiting(Exception):
    """The edit is to a run that isn't here yet: a phone's run, by its
    upload's id, before the import (dwp #176). It stays queued, unanswered,
    and is settled once the upload has made its run."""


WAIT_DAYS = 30  # an edit to a run that never comes is refused after this


def run_of(rider, run, received=None):
    """The run an edit is to (dwp #176): run itself, or the run the upload
    with that id became. Waiting until the upload has imported; refused
    if it's another rider's run, the upload didn't make one, or nothing
    has come of it in WAIT_DAYS."""
    if not isinstance(run, str) or not RUN_ID.fullmatch(run):
        raise Refused("run is a run's id")
    owner = run_edits.query(f"select rider from dwlist where id = '{run}'")
    if owner:
        if owner[0]["rider"] != rider:
            raise Refused("that run isn't theirs, or is gone")
        return run
    up = run_edits.query(f"select rider, dwid::varchar as dwid from app_uploads where upload = '{run}'")
    if up:
        dwid = up[0]["dwid"]
        if up[0]["rider"] != rider or not dwid or not run_edits.query(f"select 1 from dwlist where id = '{dwid}' and rider = {sql_str(rider)}"):
            raise Refused("that run isn't theirs, or is gone")
        return dwid
    log = run_edits.query(f"select state, stuck from app_upload_log where id = '{run}' and rider = {sql_str(rider)}")
    if log and log[0]["state"] == "failed" and log[0]["stuck"]:
        raise Refused("its upload didn't import")
    if isinstance(received, (int, float)) and time.time() - received > WAIT_DAYS * 86400:
        raise Refused("that run isn't theirs, or is gone")
    raise Waiting()


# What each field is of (its edit's subject), and whether it's
# "field:what" (gear:foil, glitch:<tsi>) or the name alone.
FIELDS = {
    "activity": ("run", False), "downwind": ("run", False), "gear": ("run", True), "trim": ("run", False),
    "glitch": ("run", True), "split": ("run", False), "join": ("run", False), "pin": ("run", True),
    "gear-item": ("gear", True),
    "name": ("rider", False), "deleted": ("run", False),
}
SUBJECTS = {"run": "a run's", "gear": "the rider's gear", "rider": "the rider's"}


def subject_of(e):
    """What edit e is of, as dwp-api says; for a row from before it said,
    as dwp-api's impliedSubject has it."""
    s = e.get("subject")
    if s:
        return s
    if e.get("run") is not None:
        return "run"
    return "gear" if str(e.get("field") or "").partition(":")[0] == "gear-item" else "rider"


def settle(e):
    """How edit e (dwp-api's row) goes, done: {state, current?, why?}."""
    field, rider, dwid = str(e.get("field") or ""), e.get("rider"), e.get("run")
    name, colon, of = field.partition(":")
    subject = subject_of(e)
    try:
        if not rider:
            raise Refused("no rider")
        if name not in FIELDS or FIELDS[name][1] != bool(colon and of):
            raise Refused(f"unknown field: {field}")
        if FIELDS[name][0] != subject:
            raise Refused(f"{name} is {SUBJECTS[FIELDS[name][0]]}, not {SUBJECTS.get(subject, subject)}")
        if subject != "run" and dwid is not None:
            raise Refused(f"a {subject} edit has no run")
        if name == "gear-item":
            kind = gear_kind(of)
            return compare_apply(e, gear_item(rider, kind, ident(e)), lambda to: set_gear_item(rider, kind, ident(e), to))
        if name == "name":
            return name_edit(e, rider)
        if name == "deleted":
            return deleted_edit(e, rider, dwid)
        dwid = run_of(rider, dwid, e.get("received"))
        if name == "activity":
            return compare_apply(e, run_value(dwid, "activity"), lambda to: set_activity(dwid, to))
        if name == "downwind":
            return compare_apply(e, run_value(dwid, "downwind"), lambda to: set_downwind(dwid, to))
        if name == "gear":
            kind = gear_kind(of)
            return compare_apply(e, run_gear(dwid, kind), lambda to: set_run_gear(dwid, rider, kind, to))
        if name == "trim":
            return trim_edit(e, dwid, rider)
        if name == "glitch":
            return compare_apply(e, glitch(dwid, seconds(of)), lambda to: set_glitch(dwid, rider, seconds(of), to))
        if name == "split":
            return split_edit(e, dwid)
        if name == "pin":
            return pin_edit(e, dwid, rider, of)
        return compare_apply(e, joined_with(dwid, rider), lambda to: join(dwid, rider, e.get("from"), to))
    except Refused as why:
        return {"state": "refused", "why": str(why)}
    except Failed as why:
        return {"state": "failed", "why": str(why)}


# Comparing values.

def same(a, b):
    """Equal as edits see it: text without regard to case, numbers to within
    half a second, lists as sets, objects key by key."""
    if isinstance(a, bool) or isinstance(b, bool):
        return a is b
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return abs(a - b) < 0.5
    if isinstance(a, str) and isinstance(b, str):
        return a.strip().lower() == b.strip().lower()
    if isinstance(a, list) and isinstance(b, list):
        return sorted(str(x).lower() for x in a) == sorted(str(x).lower() for x in b)
    if isinstance(a, dict) and isinstance(b, dict):
        return a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
    return a == b


def matches(current, value, to):
    """Whether current is value, over the keys of to when to is an object."""
    if isinstance(to, dict) and isinstance(current, dict) and isinstance(value, dict):
        return all(same(current.get(k), value.get(k)) for k in to)
    return same(current, value)


def left(current, frm, to):
    """What of to is still to do: with objects, to without the keys
    current already has as to wants them (those can't conflict), so from
    is checked over the rest only."""
    if isinstance(to, dict) and isinstance(current, dict) and isinstance(frm, dict):
        return {k: v for k, v in to.items() if not same(current.get(k), v)}
    return to


def compare_apply(e, current, apply):
    """The rule: already to, same; from, apply; else conflict. An edit with
    no from at all (a device that can't know the field) applies whatever it is."""
    frm, to = e.get("from"), e.get("to")
    if matches(current, to, to):
        return {"state": "same"}
    if "from" in e and not matches(current, frm, left(current, frm, to)):
        return {"state": "conflict", "current": current}
    apply(to)
    return {"state": "applied"}


# Reading and changing the database.

CONFLICT_TRIES = 3  # a write conflict with an import or another edit is tried again


def change(sql, dwids=(), auto_trim=False):
    """Run sql in one transaction, recomputing runs dwids' stats in it (and,
    with auto_trim, trimming those with no trim at their ends on land).
    A write conflict (the import that made the run, often) is tried again
    at once, as the importer does; one that lasts, or a database that's
    away, is Unavailable, and the edit waits to be tried later (dwp #226).
    Failed, the edit's last word, is only for what trying again won't fix.
    Publishing is left to the caller."""
    stats = dwp_publish.run_stats_sql(list(dwids), auto_trim) if dwids else ""
    for i in range(CONFLICT_TRIES):
        ok, out = run_edits.run(["duckdb", "-bail", "--init", "quack-init.sql", "-c",
                                 f"use dwp; begin; {sql}{stats}\ncommit;"], cwd=DWP_DB_DIR)
        if ok:
            return
        if "onflict" in out and i < CONFLICT_TRIES - 1:
            time.sleep(2 + 3 * i)
            continue
        if common.retryable(out):
            raise Unavailable(tail(out, 3))
        raise Failed(tail(out))


def gear_kind(kind):
    if not GEAR_KIND.fullmatch(kind or "") or not run_edits.query(f"select 1 from gear_kinds where kind = {sql_str(kind)}"):
        raise Refused(f"{kind} isn't a gear kind")
    return kind


def run_value(dwid, column):
    rows = run_edits.query(f"select {column} as v from dwlist where id = '{dwid}'")
    return rows[0]["v"] if rows else None


def set_activity(dwid, to):
    if not isinstance(to, str) or not run_edits.query(f"select 1 from activities where slug = {sql_str(to.strip().lower())}"):
        raise Refused(f"no activity {to}")
    change(f"update dwlist set activity = {sql_str(to.strip().lower())} where id = '{dwid}'; ")


def set_downwind(dwid, to):
    if not isinstance(to, bool):
        raise Refused("downwind is true or false")
    change(f"update dwlist set downwind = {'true' if to else 'false'} where id = '{dwid}'; ")


def run_gear(dwid, kind):
    """The name of the run's gear of that kind, or None."""
    rows = run_edits.query(f'select g."name" as name from run_gear r join gear g on g.id = r.gear_id '
                           f"where r.dwid = '{dwid}' and g.kind = {sql_str(kind)} order by g.\"name\"")
    return rows[0]["name"] if rows else None


def own_gear(rider, kind, name):
    """The rider's gear of that kind whose name is name (case aside):
    {id, name, retired}, or None."""
    rows = run_edits.query(f'select id::varchar as id, "name", coalesce(retired, false) as retired from gear '
                           f"where rider = {sql_str(rider)} and kind = {sql_str(kind)} "
                           f'and lower("name") = lower({sql_str(name)})')
    return rows[0] if rows else None


def set_run_gear(dwid, rider, kind, to):
    if to is not None and (not isinstance(to, str) or not to.strip() or len(to.strip()) > GEAR_NAME_MAX):
        raise Refused(f"the {kind} is a name of at most {GEAR_NAME_MAX} characters, or null for none")
    name = None
    if to is not None:
        have = own_gear(rider, kind, to.strip())
        name = have["name"] if have else to.strip()  # one they have, however it's written; else made
    change(run_edits.gear_sql(dwid, kind, name, rider))


def seconds(text):
    try:
        return float(text)
    except ValueError:
        raise Refused(f"{text} isn't a time in epoch seconds") from None


def glitch(dwid, at):
    """Whether the reading at time at is left out of the run's top speed."""
    return bool(run_edits.query(
        f"select 1 from speed_exclusions e join dws d on d.dwid = e.dwid and d.ts = e.ts "
        f"where e.dwid = '{dwid}' and abs(d.tsi - {at}) < 0.5"))


def set_glitch(dwid, rider, at, to):
    if not isinstance(to, bool):
        raise Refused("a glitch is true (left out) or false")
    if to:
        if not run_edits.query(f"select 1 from dws where dwid = '{dwid}' and abs(tsi - {at}) < 0.5"):
            raise Refused("the run has no reading at that time")
        sql = ("insert into speed_exclusions "
               f"select dwid, ts, speed, {sql_str('app edit by ' + rider)}, now() "
               f"from dws d where dwid = '{dwid}' and abs(tsi - {at}) < 0.5 "
               "and not exists (select 1 from speed_exclusions e "
               "where e.dwid = d.dwid and e.ts = d.ts) order by speed desc limit 1; ")
    else:
        sql = (f"delete from speed_exclusions where dwid = '{dwid}' and ts in "
               f"(select ts from dws where dwid = '{dwid}' and abs(tsi - {at}) < 0.5); ")
    change(sql + "update dwlist as l set max_speed_kmh = t.max_speed_kmh from run_top_speed t "
           f"where l.id = t.dwid and l.id = '{dwid}'; ")


def trim_now(dwid):
    rows = run_edits.query(f"select epoch(start_ts) as s, epoch(end_ts) as e from run_trims where dwid = '{dwid}'")
    return {"start": rows[0]["s"], "end": rows[0]["e"]} if rows else {"start": None, "end": None}


def trim_edit(e, dwid, rider):
    """A trim: {start, end} (null for an end not trimmed; null for none at
    all), or "auto": trimmed again where it starts or ends on land."""
    frm, to = e.get("from"), e.get("to")
    frm = {"start": None, "end": None} if frm is None else frm
    cur = trim_now(dwid)
    if to == "auto":
        if "from" in e and not matches(cur, frm, cur):
            return {"state": "conflict", "current": cur}
        change(f"delete from run_trims where dwid = '{dwid}'; ", [dwid], auto_trim=True)
        return {"state": "same" if same(trim_now(dwid), cur) else "applied"}
    to = {"start": None, "end": None} if to is None else to
    if not isinstance(to, dict) or set(to) != {"start", "end"} or not all(
            v is None or isinstance(v, (int, float)) and not isinstance(v, bool) for v in to.values()):
        raise Refused('a trim is {start, end} in epoch seconds (null for an end not trimmed), or "auto"')
    span = raw_span(dwid)
    if not span:
        raise Refused("the run has no track")
    s = None if to["start"] is None or to["start"] <= span[0] else to["start"]
    t = None if to["end"] is None or to["end"] >= span[1] else to["end"]
    if (t or span[1]) - (s or span[0]) < 60:
        raise Refused("that leaves less than a minute of the run")

    def apply(_):
        ts = lambda v: "null" if v is None else f"to_timestamp({v})"  # noqa: E731
        why = f"app edit by {rider}" if s is not None or t is not None else f"app undo by {rider}"
        # an untrimmed run keeps a row with neither end, so auto trim leaves it alone
        change(f"delete from run_trims where dwid = '{dwid}'; "
               f"insert into run_trims values ('{dwid}', {ts(s)}, {ts(t)}, {sql_str(why)}, now()); ", [dwid])

    return compare_apply({**({"from": frm} if "from" in e else {}), "to": {"start": s, "end": t}}, cur, apply)


def split_edit(e, dwid):
    """{at, run}: split at time at, the second part getting id run. Already
    split when that run is there."""
    to = e.get("to")
    if not isinstance(to, dict) or not isinstance(to.get("run"), str) or not RUN_ID.fullmatch(to["run"].lower()):
        raise Refused("a split is {at, run}: the time and the second part's id")
    new = to["run"].lower()
    if run_edits.query(f"select 1 from dwlist where id = '{new}'"):
        return {"state": "same"}
    try:
        at = float(to.get("at"))
    except (TypeError, ValueError):
        raise Refused("at is the time to split at, epoch seconds") from None
    span = raw_span(dwid)
    if not span:
        raise Refused("the run has no track")
    lo, hi = kept_span(dwid, span)
    if not lo + 60 <= at <= hi - 60:
        raise Refused("split somewhere within the run, a minute from either end")
    change(split_change(dwid, new, at), [dwid, new])
    return {"state": "applied"}


def joined_with(dwid, rider):
    """{with: the run split off this one}, or None when there's none."""
    span = raw_span(dwid)
    nxt = split_off(dwid, rider, span[1]) if span else None
    return {"with": nxt} if nxt else None


def join(dwid, rider, frm, to):
    if to is not None or not isinstance(frm, dict):
        raise Refused("a join is from {with} to null")
    change(unsplit_change(dwid, frm["with"], "app join by " + rider), [dwid])


PIN_NOTE_MAX = 200  # characters in a pin's note (its title)
PIN_DESCRIPTION_MAX = 1000  # characters in its description
PIN_ICON = "📍"  # a pin with no icon of its own shows this
PIN_ICON_MAX = 8  # code points in one: a family emoji's ZWJ sequence fits, a row of them doesn't


def pin_icon(v):
    """A pin's icon as stored: one emoji (a short run of non-ASCII code
    points, so flags and ZWJ sequences pass), None for the default 📍.
    testcases/pin-edits.json's icons hold every copy to this."""
    if v is None:
        return None
    if not isinstance(v, str):
        raise Refused("a pin's icon is one emoji, or null for 📍")
    v = v.strip()
    if not v or v == PIN_ICON:
        return None
    if len(v) > PIN_ICON_MAX or any(ord(c) < 128 for c in v) or any(c.isspace() for c in v):
        raise Refused("a pin's icon is one emoji")
    return v


PIN_ID = re.compile(r"[0-9]{1,16}|" + RUN_ID.pattern)  # a recorded pin's epoch ms, or an added pin's UUID


def pin_now(dwid, pin):
    """(recorded, row): run dwid's recorded pin pin ({at, lat, lon}, None
    for an added pin or none), and its pin_edits row (None for none)."""
    recorded = None
    if pin.isdigit():
        rows = run_edits.query(f"select epoch(ts) as at, lat, lon from run_pins "
                               f"where dwid = '{dwid}' and epoch_ms(ts) = {int(pin)}")
        if not rows:
            raise Refused("the run has no such pin")
        recorded = rows[0]
    rows = run_edits.query(f"select epoch(ts) as t, lat, lon, note, coalesce(deleted, false) as deleted, icon, description, "
                           f"coalesce(on_track, false) as on_track from pin_edits where dwid = '{dwid}' and pin = {sql_str(pin)}")
    return recorded, (rows[0] if rows else None)


def pin_state(recorded, row):
    """What a pin is now, as an edit says it: {t, lat, lon, note, deleted},
    or None for an added pin not there yet."""
    if recorded is None and row is None:
        return None
    row = row or {}
    return {"t": row.get("t") if row.get("t") is not None else recorded["at"],
            "lat": row.get("lat") if row.get("lat") is not None else recorded["lat"],
            "lon": row.get("lon") if row.get("lon") is not None else recorded["lon"],
            "note": row.get("note"), "deleted": bool(row.get("deleted")), "icon": row.get("icon"),
            "description": row.get("description"),
            "on_track": recorded is not None or bool(row.get("on_track"))}


def pin_same(current, value, keys):
    """Whether pin state current is value over keys: notes as written (case
    and all, like a name), times within half a second, places within
    about a meter."""
    if current is None or value is None:
        return current is value
    for k in keys:
        a, b = current.get(k), value.get(k)
        if k in ("note", "icon", "description"):
            if (a or None) != (b or None):
                return False
        elif k == "on_track":
            if bool(a) != bool(b):
                return False
        elif k in ("lat", "lon"):
            if (a is None) != (b is None) or a is not None and abs(a - b) > 1e-5:
                return False
        elif not same(a, b):
            return False
    return True


def pin_edit(e, dwid, rider, pin):
    """A pin (dwp #192), of: a recorded pin's epoch ms or an added pin's
    UUID. to has any of note (its title: text, null for none), description
    (more text, null for none), icon (one emoji, null
    for 📍), t (epoch seconds:
    moves it along the track; with lat/lon too for an added pin off the
    track, which goes anywhere), on_track (an added pin's: true keeps it
    on the trackpoint nearest t, as a recorded pin is; false lets it go
    anywhere), deleted. An added pin is made by its first edit, with t,
    lat and lon, or t and on_track true. from is the pin as the device saw it (null for a pin
    it's adding); compared over to's keys."""
    pin = pin.lower()  # a device's UUID may come in capitals
    if not PIN_ID.fullmatch(pin):
        raise Refused("a pin is its epoch milliseconds, or an added pin's id")
    to = e.get("to")
    if not isinstance(to, dict) or not to or not set(to) <= {"note", "description", "icon", "t", "lat", "lon", "deleted", "on_track"}:
        raise Refused("a pin edit is {note, description, icon, t, lat, lon, deleted, on_track}, any of them")
    recorded, row = pin_now(dwid, pin)
    current = pin_state(recorded, row)
    to = dict(to)
    if "note" in to:
        if to["note"] is not None and not isinstance(to["note"], str):
            raise Refused("a pin's note is text, or null for none")
        to["note"] = (to["note"] or "").strip() or None
        if to["note"] and len(to["note"]) > PIN_NOTE_MAX:
            raise Refused(f"a pin's note is at most {PIN_NOTE_MAX} characters")
    if "description" in to:
        if to["description"] is not None and not isinstance(to["description"], str):
            raise Refused("a pin's description is text, or null for none")
        to["description"] = (to["description"] or "").strip() or None
        if to["description"] and len(to["description"]) > PIN_DESCRIPTION_MAX:
            raise Refused(f"a pin's description is at most {PIN_DESCRIPTION_MAX} characters")
    if "icon" in to:
        to["icon"] = pin_icon(to["icon"])
    if "deleted" in to and not isinstance(to["deleted"], bool):
        raise Refused("deleted is true or false")
    for k in ("t", "lat", "lon"):
        if k in to and (isinstance(to[k], bool) or not isinstance(to[k], (int, float))):
            raise Refused(f"{k} is a number")
    if "on_track" in to and not isinstance(to["on_track"], bool):
        raise Refused("on_track is true or false")
    if recorded is not None and to.get("on_track") is False:
        raise Refused("a recorded pin stays on the track")
    if recorded is not None and ("lat" in to or "lon" in to):
        raise Refused("a recorded pin moves along the track: t, not lat/lon")
    # An added pin on the track (as it is, or as this makes it) takes its
    # place from the track: its lat/lon, if sent, are the device's guess.
    on_track = to.get("on_track", bool(current and current.get("on_track")))
    if recorded is None and on_track:
        to.pop("lat", None)
        to.pop("lon", None)
        if current is None and "t" not in to:
            raise Refused("a new pin on the track needs t")
    if ("lat" in to) != ("lon" in to) or ("lat" in to and "t" not in to):
        raise Refused("an added pin's place is t, lat and lon together")
    if "lat" in to and not (-90 <= to["lat"] <= 90 and -180 <= to["lon"] <= 180):
        raise Refused("that isn't a place")
    if current is None and "lat" not in to and not on_track:
        raise Refused("a new pin needs t, lat and lon (or t and on_track)")
    if "t" in to:
        span = raw_span(dwid)
        if not span or not span[0] - 0.5 <= to["t"] <= span[1] + 0.5:
            raise Refused("that time isn't in the run")
    keys = list(to)
    if current is not None and pin_same(current, to, keys):
        return {"state": "same"}
    if "from" in e:
        frm = e.get("from")
        # Keys already as to has them can't conflict: from is checked over the rest.
        rest = [k for k in keys if current is None or not pin_same(current, to, [k])]
        if not (frm is None and current is None) and not (isinstance(frm, dict) and pin_same(current, frm, rest)):
            return {"state": "conflict", "current": current}
    new = dict(current or {"note": None, "deleted": False, "icon": None, "description": None, "on_track": False})
    new.update(to)
    lat, lon = new.get("lat"), new.get("lon")
    snap = recorded is not None or new["on_track"]
    if snap and ("t" in to or "on_track" in to):  # snapped to the trackpoint nearest that time
            near = run_edits.query(f"select lat, lon from dws where dwid = '{dwid}' and lat is not null "
                                   f"and lon is not null order by abs(tsi - {float(new['t'])}) limit 1")
            if not near:
                raise Refused("the run has no track")
            lat, lon = near[0]["lat"], near[0]["lon"]
    moved = "t" in to or (row is not None and row.get("t") is not None)
    num = lambda v: "null" if v is None else repr(float(v))  # noqa: E731
    at = f"to_timestamp({recorded['at']})" if recorded is not None else "null"
    ts = f"to_timestamp({float(new['t'])})" if moved else "null"
    who = sql_str(f"app edit by {rider}")
    change(f"delete from pin_edits where dwid = '{dwid}' and pin = {sql_str(pin)}; "
           f"insert into pin_edits values ('{dwid}', {sql_str(pin)}, {at}, {ts}, "
           f"{num(lat) if moved else 'null'}, {num(lon) if moved else 'null'}, "
           f"{sql_str(new['note']) if new.get('note') else 'null'}, {'true' if new.get('deleted') else 'false'}, "
           f"now(), {who}, {sql_str(new['icon']) if new.get('icon') else 'null'}, "
           f"{sql_str(new['description']) if new.get('description') else 'null'}, "
           f"{'null' if recorded is not None else ('true' if new['on_track'] else 'false')}); ")
    return {"state": "applied"}


# Deleting a run, and bringing it back (the deleted field).

def kept_copies(rider, run):
    """What run (a run's id) of rider's was imported from and can be imported
    from again: ([app upload ids], [room files' sha256]). An app upload's
    GPX is kept by dwp-api; a room file is kept in the originals archive."""
    r = sql_str(rider)
    ups = [u["upload"] for u in run_edits.query(
        f"select upload from app_uploads where dwid::varchar = '{run}' and rider = {r} order by imported_at, upload")]
    shas = [m["sha256"] for m in run_edits.query(
        f"select sha256 from matrix_imports where dwid::varchar = '{run}' and rider = {r} order by imported_at, sha256")]
    return ups, shas


def restore(rider, run, ups, shas):
    """Import run's kept files again: each app upload queued again by dwp-api
    (it imports as it did, with the gear the upload has now, and the copies
    of a run recorded on two devices merge as before), each room file from
    the archive. The run comes back with a new id; trims, glitches, its
    activity and pin edits made since its import don't come back (Dustin,
    2026-12-27: redoing the upload is the undo)."""
    trouble, away = [], 0
    for u in ups:
        try:
            phone_uploads._backend(f"uploads/reimport?id={urllib.parse.quote(u)}", method="POST")
        except (urllib.error.URLError, OSError, KeyError) as err:  # dwp-api away (or no token), or the GPX isn't kept
            trouble.append(f"upload {u}: {err}")
            # no answer, or a server in trouble: trying again can fix that
            if not isinstance(err, KeyError) and not (isinstance(err, urllib.error.HTTPError) and err.code < 500):
                away += 1
    if shas and not originals.archive():
        trouble += [f"room file {s}: no archive" for s in shas]
        shas = []
    with tempfile.TemporaryDirectory(prefix="dwp-restore-") as tmp:
        for s in shas:
            base = f"{originals.archive()}/matrix/{rider}/{s}"
            path = os.path.join(tmp, f"{s}.gpx")
            ok, body, err = originals._rclone("cat", f"{base}.json")
            if ok:
                ok, _, err = originals._rclone("copyto", f"{base}.gpx", path)
            if not ok:
                trouble.append(f"room file {s}: {tail(err.decode(errors='replace') if isinstance(err, bytes) else str(err), 1)}")
                continue
            m = json.loads(body)
            # its record goes, so the import records the run it makes now
            change(f"delete from matrix_imports where sha256 = {sql_str(s)}; ")
            import_queue.submit(path, rider, "lost", sha=s, name=m.get("name") or s,
                                foil=m.get("foil") or "unspecified", board=m.get("board") or "unspecified",
                                activity=m.get("activity") or "")
    if trouble and len(trouble) == len(ups) + len(shas):
        if away == len(trouble):  # dwp-api away for every one: wait and try again
            raise Unavailable("couldn't reach dwp-api: " + "; ".join(trouble))
        raise Failed("couldn't import it again: " + "; ".join(trouble))


def deleted_edit(e, rider, run):
    """A run deleted (to true) or brought back (to false). Deleting takes the
    run out of the database as !delete does (run_edits.delete_sql), keeping
    its import records; bringing it back imports its kept files again. A
    run is deleted while it isn't in dwlist and some kept file of the
    rider's is recorded as having made it. A run by its upload's id (dwp
    #176) is the run that upload made, once it has."""
    to = e.get("to")
    if not isinstance(to, bool) or ("from" in e and not isinstance(e.get("from"), bool)):
        raise Refused("deleted is true or false")
    if not isinstance(run, str) or not RUN_ID.fullmatch(run):
        raise Refused("run is a run's id")
    up = run_edits.query(f"select dwid::varchar as dwid from app_uploads where upload = '{run}' and rider = {sql_str(rider)}")
    if up and up[0]["dwid"]:
        run = up[0]["dwid"]
    owner = run_edits.query(f"select rider from dwlist where id = '{run}'")
    if owner:
        if owner[0]["rider"] != rider:
            raise Refused("that run isn't theirs, or is gone")
        return compare_apply(e, False, lambda _: change(run_edits.delete_sql(run)))
    ups, shas = kept_copies(rider, run)
    if ups or shas:
        return compare_apply(e, True, lambda _: restore(rider, run, ups, shas))
    if to:
        run_of(rider, run, e.get("received"))  # a phone's run not imported yet waits; else refused
    raise Refused("no copy of that run's file is kept to bring it back from")


def ident(e):
    """The name of the gear a gear-item edit is about: from's, or to's for new gear."""
    for v in (e.get("from"), e.get("to")):
        if isinstance(v, dict) and isinstance(v.get("name"), str) and v["name"].strip():
            return v["name"].strip()
    raise Refused("a gear-item edit names the gear: from's name, or to's for new gear")


def gear_item(rider, kind, name):
    """{name, retired, for} of the rider's gear, or None."""
    g = own_gear(rider, kind, name)
    if not g:
        return None
    acts = run_edits.query(f"select activity from gear_activities where gear_id = '{g['id']}' order by activity")
    return {"name": g["name"], "retired": bool(g["retired"]), "for": [a["activity"] for a in acts]}


def set_gear_item(rider, kind, name, to):
    if not isinstance(to, dict) or not set(to) <= {"name", "retired", "for"}:
        raise Refused("a gear-item is {name, retired, for}")
    new_name = to.get("name")
    if new_name is not None and (not isinstance(new_name, str) or not new_name.strip() or len(new_name.strip()) > GEAR_NAME_MAX):
        raise Refused(f"name is at most {GEAR_NAME_MAX} characters")
    sql, _, why = run_edits.gear_edit_sql(rider, kind, name, new_name.strip() if new_name else None,
                                          to.get("retired"), to.get("for"))
    if why:
        raise Refused(why)
    if sql:
        change("".join(sql))


def name_edit(e, rider):
    """The rider's name (riders.name, dwp #213): text as written, or null
    for none. Unlike other text it's compared case and all: a name is how
    it's written, so "dustin s" to "Dustin S" is a change."""
    try:
        to = rider_name_value(e.get("to"))
        frm = rider_name_value(e.get("from")) if "from" in e else None
    except ValueError as why:
        raise Refused(str(why)) from None
    rows = run_edits.query(f"select name from riders where rider = {sql_str(rider)}")
    if not rows:
        raise Refused("no such rider")
    current = rows[0]["name"]
    if current == to:
        return {"state": "same"}
    if "from" in e and current != frm:
        return {"state": "conflict", "current": current}
    change(rider_name_sql(rider, to))
    return {"state": "applied"}


# The bot's side.

class Edits:
    """Settles each queued edit, answers dwp-api, and publishes once a burst
    of edits is over. report(eid, outcome) sends the edit command;
    say(text) tells the admin room about what isn't plain sailing. An edit
    to a phone's run not imported yet, and any edit while the database is
    away (a read or write that failed in a way trying again can fix, dwp
    #226), waits here unanswered, tried again every RETRY seconds (dwp-api
    sends it again when the importer starts)."""

    QUIET = 3  # seconds without an edit before publishing
    RETRY = 60  # seconds between tries of waiting edits
    SAY_AWAY = 1800  # seconds the database may be away before the admin room hears

    def __init__(self, report, say, publish=None):
        self.report, self.say = report, say
        self.publish = publish or dwp_publish.run
        self.lock = threading.Lock()
        self.timer = None
        self.settling = threading.Lock()  # one at a time, from a message or a retry
        self.waiting = {}  # edit id: the edit, in the order they came
        self.retry_timer = None
        self.away_since = None  # when the database stopped answering edits, while it hasn't since
        self.said_away = False

    def on(self, msg):
        e = msg.get("edit") or {}
        if e.get("state") != "queued" or not e.get("id"):
            self.waiting.pop(e.get("id"), None)
            return  # settled: dwp-api telling us what we said
        self.try_edit(e)

    def try_edit(self, e):
        with self.settling:
            try:
                with strict():  # a read that fails is never taken for an answer (dwp #226)
                    out = settle(e)
            except Waiting:
                self.waiting[e["id"]] = e
                self.retry_soon()
                return
            except Unavailable as err:  # nothing decided: it waits, queued, and is tried again
                self.waiting[e["id"]] = e
                self.away(err)
                self.retry_soon()
                return False
            except Exception as err:  # a bug: say so, rather than leave it queued for ever
                out = {"state": "failed", "why": f"{err!r}"[:500]}
            self.waiting.pop(e["id"], None)
            self.away_since, self.said_away = None, False
        self.report(e["id"], out)
        if out["state"] == "applied":
            self.publish_soon()
        elif out["state"] in ("refused", "failed"):
            self.say(f"✏️ {e.get('rider')}'s {e.get('field')} edit {out['state']}: {out.get('why')}")

    def away(self, err):
        """The database didn't answer an edit: logged each time, and said in
        the admin room once it has been away SAY_AWAY."""
        common.log(f"edits: database away, {len(self.waiting)} waiting: {err}")
        now = time.time()
        self.away_since = self.away_since or now
        if not self.said_away and now - self.away_since >= self.SAY_AWAY:
            self.said_away = True
            self.say(f"⏳ The database hasn't answered for {int((now - self.away_since) // 60)} min; "
                     f"{len(self.waiting)} edits wait and are tried every {self.RETRY} s.")

    def retry_soon(self):
        with self.lock:
            if self.retry_timer:
                return
            self.retry_timer = threading.Timer(self.RETRY, self.retry_now)
            self.retry_timer.daemon = True
            self.retry_timer.start()

    def retry_now(self):
        """Each waiting edit again, in the order they came: one to a run
        just imported settles, the rest wait on. While the database is away
        the pass stops at the first that finds it so."""
        with self.lock:
            self.retry_timer = None
        for e in list(self.waiting.values()):
            if self.try_edit(e) is False:
                break  # the database is still away: the rest wait for the next try

    def publish_soon(self):
        with self.lock:
            if self.timer:
                self.timer.cancel()
            self.timer = threading.Timer(self.QUIET, self.publish_now)
            self.timer.daemon = True
            self.timer.start()

    def publish_now(self):
        with self.lock:
            self.timer = None
        try:
            self.publish()
        except dwp_publish.PublishError as err:
            self.say(f"❌ publishing edits failed: {err}")
