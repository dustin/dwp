"""Shared by matrix-bot and its modules: running db/ commands, querying
the database, and the run summaries the bot replies with.

Only the Python standard library, like db/.
"""

import contextlib
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime
from zoneinfo import ZoneInfo

BOT_DIR = os.path.dirname(os.path.realpath(__file__))
DB_DIR = os.path.join(os.path.dirname(BOT_DIR), "db")  # add-run, publish, drive-sync
sys.dont_write_bytecode = True
sys.path.insert(0, DB_DIR)  # dwp_publish, shared with publish and add-run
import dwp_publish  # noqa: E402

DWP_DB_DIR = os.environ.get("DWP_DB") or os.path.expanduser("~/.config/duckq/dwp")


def log(msg):
    print(f"{time.strftime('%F %T')} {msg}", file=sys.stderr, flush=True)


def run(cmd, env=None, cwd=DB_DIR):
    """Run cmd (in db/ by default); (ok, combined output)."""
    log("+ " + " ".join(cmd))
    r = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, text=True)
    sys.stderr.write(r.stdout)
    return r.returncode == 0, r.stdout


class Unavailable(RuntimeError):
    """The database didn't answer, or another write held what this one
    needed: nothing was decided, so the work waits and is tried again
    later (dwp #226). Never an answer to give anyone. A RuntimeError, as a
    failed checked query always was, so callers that catch that still do."""


_strict = threading.local()


@contextlib.contextmanager
def strict():
    """Within it, on this thread, every query is checked: a read that fails
    raises (Unavailable when trying again can fix it) instead of answering
    no rows, and write_failed() raises Unavailable for a write that trying
    again can fix. Work from the apps runs in it, so a database that's away
    is never taken for an answer (dwp #226)."""
    was = getattr(_strict, "on", False)
    _strict.on = True
    try:
        yield
    finally:
        _strict.on = was


def strict_on():
    return getattr(_strict, "on", False)


QUERY_TIMEOUT = 300  # seconds a checked query may take before it counts as the database being away
PROBE_TIMEOUT = 30


def reachable():
    """Whether the database answers a plain select 1 now."""
    try:
        r = subprocess.run(["duckdb", "-bail", "--init", "quack-init.sql", "-c", "use dwp; select 1;"],
                           cwd=DWP_DB_DIR, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=PROBE_TIMEOUT)
    except (subprocess.TimeoutExpired, OSError):
        return False
    return r.returncode == 0


def retryable(out):
    """Whether a failed duckdb (its output) is one trying again can fix: a
    write conflict, or a database that doesn't answer a plain select 1
    either. Anything else is a mistake in what was asked (a binder error, a
    missing column), which trying again won't fix."""
    return "onflict" in (out or "") or not reachable()


def write_failed(what, out):
    """Call when a write failed: under strict(), Unavailable when trying
    again can fix it; otherwise nothing, and the caller reports the failure."""
    if strict_on() and retryable(out):
        raise Unavailable(f"{what}: {tail(out, 3)}")


def query(sql, check=False):
    """Rows of a query against the database, as dicts. With check (always
    under strict()), a query that fails raises rather than answering no
    rows: Unavailable when trying again can fix it, else RuntimeError."""
    check = check or strict_on()
    try:
        r = subprocess.run(["duckdb", "--init", "quack-init.sql", "-json"] + (["-bail"] if check else [])
                           + ["-c", "use dwp; " + sql],
                           cwd=DWP_DB_DIR, stdout=subprocess.PIPE, stderr=subprocess.PIPE if check else subprocess.DEVNULL,
                           text=True, timeout=QUERY_TIMEOUT if check else None)
    except subprocess.TimeoutExpired:
        raise Unavailable(f"query took over {QUERY_TIMEOUT} s") from None
    if check and r.returncode != 0:
        out = r.stderr or r.stdout
        if retryable(out):
            raise Unavailable(f"query failed: {tail(out, 3)}")
        raise RuntimeError(f"query failed: {tail(out, 3)}")
    # The init file's statements print their own result sets first; the
    # query's rows are the last JSON array.
    dec, i, rows = json.JSONDecoder(), 0, []
    while (i := r.stdout.find("[", i)) >= 0:
        try:
            rows, i = dec.raw_decode(r.stdout, i)
        except json.JSONDecodeError:
            i += 1
    return rows


def runs(rider):
    """The rider's run ids."""
    return {row["id"] for row in query(
        f"select id::varchar as id from dwlist where rider = '{rider}'")}


NAME_MAX = 60  # characters in a rider's name (riders.name)


def rider_name_value(v):
    """A name as riders.name keeps it (dwp #213): stripped and as written,
    None for none (None or blank). Not a string, over NAME_MAX, or more
    than one line: ValueError, saying what a name is."""
    if v is None:
        return None
    if not isinstance(v, str) or any(c in v for c in "\n\r\t") or len(v.strip()) > NAME_MAX:
        raise ValueError(f"a name is text on one line, at most {NAME_MAX} characters (null for none)")
    return v.strip() or None


def rider_name_sql(rider, name):
    """Set a rider's name (None: none, so their username is shown)."""
    return f"update riders set name = {'null' if name is None else sql_str(name)} where rider = {sql_str(rider)};"


def name_args(arg):
    """!name's words (what follows the command) as (rider, name): rider is
    the username before a colon ("walter: Walter W") or None for the
    sender's own, lowercased to match; name is the rest as written, "" to
    show it, "none" to take it away (dwp #213). Without a colon it's all
    the name, so "Dustin Sallings" is a name even though dustin is a rider."""
    first, colon, rest = arg.strip().partition(":")
    if colon and first.strip() and " " not in first.strip():
        return first.strip().lower(), rest.strip()
    return None, arg.strip()


DRY_LIMIT = 0.97  # dryLimit in web/lib/components/data.js


HST = ZoneInfo("Pacific/Honolulu")


def latest(rider, dwid=None, downwind=False):
    """A run's summary fields: dwid's, else the rider's latest. With
    downwind, the latest downwind run (!last shows that one: a run that
    wasn't a downwinder is listed on the site but never counted); a dwid
    always wins."""
    which = f"id = '{dwid}'" if dwid else (
        f"rider = '{rider}'" + (" and downwind" if downwind else "")
        + " order by ts desc limit 1")
    rows = query(
        "select id::varchar as id, ts, start_beach, end_beach, foil, tail, board, distance_km, "
        "duration_sec, distance_on_foil, duration_on_foil, avg_foiling_hr, min_foiling_hr, "
        "max_speed_1k, longest_segment_distance, activity, downwind, "
        "(select a.\"name\" from activities a where a.slug = d.activity) as activity_name, "
        # Foiling numbers only mean something for an activity that rides a
        # foil (dwp #100): a SUP's wobbles above 11 km/h aren't flights.
        "exists (select 1 from activity_kinds k where k.activity = d.activity and k.kind = 'foil') as foils "
        f"from dwlist_resolved d where {which}")
    return rows[0] if rows else None


def dur(sec):
    h, m = divmod(round(sec / 60), 60)
    return f"{h}h {m:02d}m" if h else f"{m}m"


def pace(kmh):
    """A pace as m:ss with no unit, rounding to the nearest second the way
    web/lib/components/formatters.js's paceNoUnit does, so the bot and the
    site report the same kilometer the same way."""
    m, s = divmod(round(3600 / kmh), 60)
    return f"{m}:{s:02d}"


def summary(r, rider):
    """(text, html) describing run r."""
    when = datetime.fromtimestamp(r["ts"], HST)
    # No beach name: the run was nowhere near a known beach (db/run-stats.sql).
    head = (f"{r['start_beach'] or 'Unknown'} → {r['end_beach'] or 'Unknown'} · "
            f"{when:%a %b} {when.day} {when:%H:%M}")
    lines = []
    # What it was, when it's not the everyday SUP foil downwind.
    if r.get("activity") not in (None, "sup_foil") or r.get("downwind") is False:
        name = r.get("activity_name") or r.get("activity") or "SUP foil"
        lines.append(f"🏷️ {name}" + (" downwind" if r.get("downwind") is not False else " · not a downwind"))
    foils = r.get("foils") is not False
    foil_m, foil_s = (r.get("distance_on_foil"), r.get("duration_on_foil")) if foils else (None, None)
    if not foils and r.get("distance_km"):
        lines.append(f"📏 {r['distance_km']:.1f} km"
                     + (f" in {dur(r['duration_sec'])}" if r.get("duration_sec") else ""))
    elif foil_m and foil_s:
        lines.append(f"🏄 {foil_m / 1000:.1f} km on foil in {dur(foil_s)}")
        lines.append(f"⚡ {foil_m / foil_s * 3.6:.1f} km/h foiling"
                     + (f" · best km {pace(r['max_speed_1k'])}" if r.get("max_speed_1k") else ""))
    elif r.get("distance_km"):
        lines.append(f"📏 {r['distance_km']:.1f} km")
    if foils and r.get("avg_foiling_hr"):
        lines.append(f"❤️ {r['avg_foiling_hr']:.0f} avg · {r['min_foiling_hr']:.0f} min bpm")
    if foil_m and r.get("longest_segment_distance") is not None:
        frac = r["longest_segment_distance"] / foil_m
        lines.append("★ dry!" if frac > DRY_LIMIT
                     else f"💦 not dry: longest flight {frac:.0%} of foiling")
    gear = " · ".join(r[k] for k in ("foil", "tail", "board") if r.get(k))
    if gear:
        lines.append(f"🪽 {gear}")
    url = f"https://{rider}.downwind.pro/run.html?id={r['id']}"
    text = "\n".join([head, *lines, url])
    html = "<br>".join([f'<a href="{url}"><b>{escape(head)}</b></a>',
                        *map(escape, lines)])
    return text, html


UNCHECKED = "⚠️ couldn't check for records (the site's achievements page has them): "


def last_line(text):
    lines = [ln.strip() for ln in text.strip().splitlines() if ln.strip()]
    return (lines[-1] if lines else "unknown error")[:200]


def achievements(rider, dwid):
    """Lines for the records run dwid set, from achievements.mjs (the web's
    own achievements code) over a fresh export of the rider's runs.csv."""
    try:
        with tempfile.TemporaryDirectory(prefix="dwp-ach-") as tmp:
            dwp_publish.export_lists(rider, tmp)
            csv_path = os.path.join(tmp, "runs.csv")
            with open(csv_path) as f:
                exported = f.read()
            n = max(exported.count("\n") - 1, 0)
            log(f"achievements: {rider} export has {n} runs, {dwid} "
                + ("in it" if dwid in exported else "MISSING"))
            if dwid not in exported:
                return [UNCHECKED + "the new run isn't in the export yet"]
            r = subprocess.run(["node", os.path.join(BOT_DIR, "achievements.mjs"),
                                os.path.join(tmp, "runs.csv"), "--run", dwid],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                               timeout=120)
        if r.returncode != 0:
            log(f"achievements.mjs failed:\n{r.stderr}")
            return [UNCHECKED + last_line(r.stderr)]
        found = json.loads(r.stdout)
        log(f"achievements: {dwid}: {len(found[0]['records']) if found else 0} records")
    except (dwp_publish.PublishError, OSError, subprocess.SubprocessError, ValueError) as e:
        # Say so in the reply: a silent [] reads as "no records".
        log(f"achievements failed: {e}")
        return [UNCHECKED + last_line(str(e))]
    lines = []
    for a in found[0]["records"] if found else []:
        if a["event"]:
            lines.append(f"🎉 {a['note'] or a['label']}")
            continue
        what = a["label"] + (f" ({a['group']})" if a["group"] else "")
        prev = a["prev"]
        on = prev and datetime.fromisoformat(prev["ts"].replace("Z", "+00:00")).astimezone(HST)
        if a["matched"]:
            lines.append(f"🤝 matched {what}: {a['display']} (from {on:%Y-%m-%d})")
        elif prev:
            lines.append(f"🏆 {what}: {a['display']} (was {prev['display']}, {on:%Y-%m-%d})")
        else:
            lines.append(f"🏆 {what}: {a['display']} (first)")
    return lines


# The init file's result sets (boxes and "N rows"), which crowd the real
# error out of a reply.
RESULT_BOX = re.compile(r"\s*([┌│├└].*|\d+ rows?)$")


def tail(out, n=15):
    lines = [ln for ln in out.rstrip().splitlines() if not RESULT_BOX.match(ln)]
    return "\n".join(lines[-n:])


def sql_str(v):
    return "'" + v.replace("'", "''") + "'"


RUN_ID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


def escape(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
