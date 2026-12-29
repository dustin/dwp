"""!diag: everything known about how a run was recorded, to explain its
gaps. The track's GPS gaps over 10 s (dws), the workouts Apple Health
had around it from any app (run_health, from the phone's health extras:
another workout app taking over shows here), and the recording app's own
log (run_recorder, from the GPX's dwp:recorder) if it wrote one."""

import json
from html import escape

from common import query

HST = "'Pacific/Honolulu'"


def clock(col):
    return f"strftime({col} AT TIME ZONE {HST}, '%H:%M:%S')"


def span(secs):
    secs = int(round(secs or 0))
    return f"{secs // 60}m{secs % 60:02d}s" if secs >= 60 else f"{secs}s"


def hst(t):
    """Epoch seconds as HH:MM:SS in Hawaii (no daylight saving: UTC-10)."""
    s = int(t - 10 * 3600) % 86400
    return f"{s // 3600:02d}:{s // 60 % 60:02d}:{s % 60:02d}"


def workout(h):
    """One Health workout: when, which app, what kind, its events and heart rate gaps."""
    line = f"{h['a']}–{h['b']} {h['source'] or '?'}" + (f" ({h['activity']})" if h.get("activity") else "")
    d = h.get("diag") or {}
    if isinstance(d, str):  # JSON text (from a database made before diag was JSON)
        try:
            d = json.loads(d)
        except ValueError:
            d = {}
    extra = [f"{hst(e['t'])} {e['type']}" for e in d.get("events", [])]
    extra += [f"no heart rate {hst(a)}–{hst(b)}" for a, b in d.get("hr_gaps", [])]
    return line + (": " + "; ".join(extra) if extra else "")


def diag(dwid):
    """(text, html) for run dwid, or None if there's no such run."""
    runs = query(f"select rider, strftime(to_timestamp(ts) AT TIME ZONE {HST}, '%Y-%m-%d %H:%M') as start, "
                 f"{clock('to_timestamp(ts + duration_sec)')} as finish from dwlist where id = '{dwid}'")
    if not runs:
        return None
    run = runs[0]
    gaps = query(f"select {clock('ts')} as a, {clock('nxt')} as b, epoch(nxt) - epoch(ts) as secs from "
                 f"(select ts, lead(ts) over (order by ts) as nxt from dws where dwid = '{dwid}') "
                 f"where epoch(nxt) - epoch(ts) > 10 "
                 # A gap from before Start is a stale cached fix, not a gap in the run.
                 f"and ts >= coalesce((select min(ts) from run_recorder where dwid = '{dwid}' "
                 f"and kind = 'start'), ts) order by ts")
    beats = {(r["a"], r["b"]): r["beats"] for r in query(
        f"select {clock('ts')} as a, {clock('until_ts')} as b, beats from run_recorder "
        f"where dwid = '{dwid}' and kind = 'gap'")}
    health = query(f"select {clock('h.start_ts')} as a, {clock('h.end_ts')} as b, h.source, h.activity, h.diag "
                   f"from run_health h "
                   f"join dwlist l on l.id = '{dwid}' and h.rider = l.rider "
                   f"where h.start_ts < to_timestamp(l.ts + l.duration_sec + 300) "
                   f"and h.end_ts > to_timestamp(l.ts - 300) order by h.start_ts")
    log = query(f"select {clock('ts')} as at, kind, detail from run_recorder "
                f"where dwid = '{dwid}' and kind <> 'gap' order by ts")

    sections = []
    if gaps:
        def gap(g):
            b = beats.get((g["a"], g["b"]))
            why = ("" if b is None else ", app running (heart rate kept coming)" if b
                   else ", no heart rate: app not running")
            return f"{g['a']}–{g['b']} ({span(g['secs'])}){why}"
        sections.append(("GPS gaps over 10 s", [gap(g) for g in gaps]))
    else:
        sections.append(("GPS gaps over 10 s", ["none"]))
    sections.append(("Workouts in Apple Health around it",
                     [workout(h) for h in health] or ["none sent from the phone"]))
    sections.append(("What the recording app saw",
                     [f"{e['at']} {e['kind']}" + (f": {e['detail']}" if e["detail"] else "") for e in log]
                     or ["nothing (not recorded with a Downwind Pro app that logs it)"]))

    head = f"{run['rider']}'s run {run['start']}–{run['finish']}"
    text = head + "\n" + "\n".join(f"{t}:\n" + "\n".join(f"  {line}" for line in lines) for t, lines in sections)
    html = (f"<b>{escape(head)}</b>" + "".join(
        f"<br><b>{escape(t)}</b><ul>" + "".join(f"<li>{escape(line)}</li>" for line in lines) + "</ul>"
        for t, lines in sections))
    return text, html
