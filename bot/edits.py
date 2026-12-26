"""Edits queued on the apps and the rider's site (dwp #175, live/API.md
"Edits"): dwp-api's dwp/api/edit {edit: {id, rider, run, field, from, to,
...}}. Each says what a field was when the rider asked (from) and what it's
to be (to). The field is read as it is now:

- already `to`: same, nothing to do (two devices asking for the same
  thing don't conflict);
- `from`: the edit is applied;
- anything else: a conflict, and what it is goes back as `current`.

An object value is compared key by key, only the keys `to` has; text
without regard to case, times to within half a second. The answer goes
back as dwp/bot/edit {edit, state, current?, why?}; the change is
published shortly after, once for a burst of edits.

Only the Python standard library, like db/.
"""

import threading
import time

import run_edits
from run_edits import RUN_ID, GEAR_KIND, GEAR_NAME_MAX, kept_span, raw_span, split_change, split_off, unsplit_change
from common import DWP_DB_DIR, rider_name_sql, rider_name_value, sql_str, tail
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
    "glitch": ("run", True), "split": ("run", False), "join": ("run", False),
    "gear-item": ("gear", True),
    "name": ("rider", False),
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


def compare_apply(e, current, apply):
    """The rule: already to, same; from, apply; else conflict. An edit with
    no from at all (a device that can't know the field) applies whatever it is."""
    frm, to = e.get("from"), e.get("to")
    if matches(current, to, to):
        return {"state": "same"}
    if "from" in e and not matches(current, frm, to):
        return {"state": "conflict", "current": current}
    apply(to)
    return {"state": "applied"}


# Reading and changing the database.

CONFLICT_TRIES = 3  # a write conflict with an import or another edit is tried again


def change(sql, dwids=(), auto_trim=False):
    """Run sql in one transaction, recomputing runs dwids' stats in it (and,
    with auto_trim, trimming those with no trim at their ends on land).
    A write conflict (the import that made the run, often) is tried again,
    as the importer does: failed is the edit's last word. Publishing is
    left to the caller."""
    stats = dwp_publish.run_stats_sql(list(dwids), auto_trim) if dwids else ""
    for i in range(CONFLICT_TRIES):
        ok, out = run_edits.run(["duckdb", "-bail", "--init", "quack-init.sql", "-c",
                                 f"use dwp; begin; {sql}{stats}\ncommit;"], cwd=DWP_DB_DIR)
        if ok:
            return
        if "onflict" not in out or i == CONFLICT_TRIES - 1:
            raise Failed(tail(out))
        time.sleep(2 + 3 * i)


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
    to a phone's run not imported yet waits here, tried again every
    RETRY seconds (dwp-api sends it again when the bot starts)."""

    QUIET = 3  # seconds without an edit before publishing
    RETRY = 60  # seconds between tries of waiting edits

    def __init__(self, report, say, publish=None):
        self.report, self.say = report, say
        self.publish = publish or dwp_publish.run
        self.lock = threading.Lock()
        self.timer = None
        self.settling = threading.Lock()  # one at a time, from a message or a retry
        self.waiting = {}  # edit id: the edit, in the order they came
        self.retry_timer = None

    def on(self, msg):
        e = msg.get("edit") or {}
        if e.get("state") != "queued" or not e.get("id"):
            self.waiting.pop(e.get("id"), None)
            return  # settled: dwp-api telling us what we said
        self.try_edit(e)

    def try_edit(self, e):
        with self.settling:
            try:
                out = settle(e)
            except Waiting:
                self.waiting[e["id"]] = e
                self.retry_soon()
                return
            except Exception as err:  # a bug: say so, rather than leave it queued for ever
                out = {"state": "failed", "why": f"{err!r}"[:500]}
            self.waiting.pop(e["id"], None)
        self.report(e["id"], out)
        if out["state"] == "applied":
            self.publish_soon()
        elif out["state"] in ("refused", "failed"):
            self.say(f"✏️ {e.get('rider')}'s {e.get('field')} edit {out['state']}: {out.get('why')}")

    def retry_soon(self):
        with self.lock:
            if self.retry_timer:
                return
            self.retry_timer = threading.Timer(self.RETRY, self.retry_now)
            self.retry_timer.daemon = True
            self.retry_timer.start()

    def retry_now(self):
        """Each waiting edit again, in the order they came: one to a run
        just imported settles, the rest wait on."""
        with self.lock:
            self.retry_timer = None
        for e in list(self.waiting.values()):
            self.try_edit(e)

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
