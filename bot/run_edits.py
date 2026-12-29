"""matrix-bot's changes to a run already in the database: !gear (and its
!foil and !board shortcuts), !activity and !downwind, !gearfor (what a
piece of gear is for, not a run's), !glitch, !trim,
!split / !unsplit and !delete, and the same from the rider's site (app_*).
Each is one transaction, then a publish.

Only the Python standard library, like db/.
"""

import re
import uuid
from datetime import datetime

from common import HST, DWP_DB_DIR, escape, latest, query, run, sql_str, summary, tail, write_failed
import dwp_publish  # db/, which common puts on the path


GEAR = ("foil", "board")  # the gear kinds !foil and !board set (!gear takes any kind)


NEW_EXAMPLE = {"foil": "Axis Spitfire 1180", "board": "Kalama Gator 95"}


UNSPECIFIED = "unspecified"  # the apps' word for none yet: the run gets none


def resolve_gear(rider, kind, name):
    """(name, None) for the one known piece of gear (kind) name names, else
    (None, why).

    Matches like import.sql: a case-insensitive piece of the name, an exact
    name always winning; the rider's own first, then everyone's (a rider
    whose runs say "unknown" may share a foil with someone else).
    "new <name>" passes through as a gear nobody has yet; "unspecified" is
    (None, None): the run has none, to be set later."""
    if name.strip().lower() == UNSPECIFIED:
        return None, None
    new = re.match(r"new\s+(.+)", name, re.I)
    if new:
        return new.group(1).strip(), None
    for own in (True, False):
        cond = f"kind = {sql_str(kind)}" + (f" and rider = {sql_str(rider)}" if own else "")
        known = [row["name"] for row in query(f'select distinct "name" from gear where {cond}')]
        exact = [g for g in known if g.lower() == name.lower()]
        hits = exact or [g for g in known if name.lower() in g.lower()]
        if len(hits) == 1:
            return hits[0], None
        if len(hits) > 1:
            return None, f"'{name}' matches more than one {kind}: {', '.join(sorted(hits))}"
    return None, f"no {kind} matches '{name}'"


def gear_sql(dwid, kind, value, rider):
    """SQL (no transaction) putting gear (kind) name value on run dwid, a
    run of rider's: drop the run's links of that kind, give rider a gear
    row of that name when they have none (gear is per rider, as import.sql
    makes it, so another rider's same-named row is never shared), then link
    the run to rider's row. value None unlinks the kind (the gear row
    stays). Every statement does nothing unless dwid is rider's run, as the
    dwlist updates this replaced did with their rider check."""
    d, k, r = sql_str(dwid), sql_str(kind), sql_str(rider)
    mine = f"exists (select 1 from dwlist where id = {d} and rider = {r})"
    sql = (f"delete from run_gear where dwid = {d} and {mine} and gear_id in "
           f"(select id from gear where kind = {k}); ")
    if value:
        v = sql_str(value)
        sql += (f"insert into gear select gen_random_uuid(), {r}, {k}, {v}, false "
                f"where {mine} and not exists (select 1 from gear where rider = {r} "
                f'and kind = {k} and "name" = {v}); ')
        sql += (f"insert into run_gear select {d}, g.id from gear g "
                f'where {mine} and g.rider = {r} and g.kind = {k} and g."name" = {v}; ')
    return sql


def gear_sql_runs(dwids, kind, value, rider):
    """gear_sql for many runs at once: three statements whatever the
    number of runs (one per run made !ask's change previews too big for
    Matrix). Each only touches those of dwids that are rider's runs."""
    k, r = sql_str(kind), sql_str(rider)
    mine = (f"(select id from dwlist where rider = {r} and id::varchar in "
            f"({', '.join(sql_str(d) for d in dwids)}))")
    sql = (f"delete from run_gear where dwid in {mine} and gear_id in "
           f"(select id from gear where kind = {k}); ")
    if value:
        v = sql_str(value)
        sql += (f"insert into gear select gen_random_uuid(), {r}, {k}, {v}, false "
                f"where exists {mine} and not exists (select 1 from gear where rider = {r} "
                f'and kind = {k} and "name" = {v}); ')
        sql += (f"insert into run_gear select m.id, g.id from {mine} m, gear g "
                f'where g.rider = {r} and g.kind = {k} and g."name" = {v}; ')
    return sql


def set_gear(mx, room, event_id, rider, kind, name, dwid=None):
    """Record gear (kind) name on run dwid, else the rider's latest run,
    then re-export. The gear lives in the gear table (dwp #99): a piece with
    that name is created if nobody has one, and the run links to it."""
    r = latest(rider, dwid)
    if not r:
        mx.notice(room, f"No runs for {rider}.", reply_to=event_id)
        return
    value, why = resolve_gear(rider, kind, name)
    if why:
        example = NEW_EXAMPLE.get(kind)
        hint = (f"If it's a {kind} nobody has ridden yet, send its full name "
                f"after \"new\", e.g. !{kind} new {example}." if example else
                f"If it's a {kind} nobody has ridden yet, send its full name "
                f"after \"new\", e.g. !gear new a name.")
        mx.notice(room, f"🤔 {why}. {hint}", reply_to=event_id)
        return
    mx.react(room, event_id, "👀")
    sql = f"use dwp; begin; {gear_sql(r['id'], kind, value, rider)}commit;"
    ok, out = run(["duckdb", "--init", "quack-init.sql", "-c", sql], cwd=DWP_DB_DIR)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as e:
            ok, out = False, str(e)
    if not ok:
        mx.notice(room, f"❌ couldn't change the {kind}:\n{tail(out)}", reply_to=event_id,
                  html=f"❌ couldn't change the {kind}:<pre><code>{escape(tail(out))}</code></pre>")
        return
    text, html = summary(latest(rider, r["id"]), rider)
    was = r.get(kind) or "none"
    mx.notice(room, f"✅ {kind} was {was}\n{text}", reply_to=event_id,
              html=f"✅ {kind} was {escape(was)}<br>{html}")


def set_activity(mx, room, event_id, rider, slug, dwid=None):
    """Record the activity (an activities table slug, dwp #98) on run dwid,
    else the rider's latest run, then re-export."""
    r = latest(rider, dwid)
    if not r:
        mx.notice(room, f"No runs for {rider}.", reply_to=event_id)
        return
    slug = slug.strip().lower()
    known = [row["slug"] for row in query("select slug from activities order by slug")]
    if slug not in known:
        mx.notice(room, f"🤔 no activity '{slug}'. The activities are: {', '.join(known)}.",
                  reply_to=event_id)
        return
    _changed(mx, room, event_id, rider, r,
             f"update dwlist set activity = {sql_str(slug)} where id = {sql_str(r['id'])};",
             "activity", r.get("activity") or "none")


def set_downwind(mx, room, event_id, rider, downwind, dwid=None):
    """Say whether run dwid (else the rider's latest run) was a downwinder,
    then re-export: only downwinds count toward stats."""
    r = latest(rider, dwid)
    if not r:
        mx.notice(room, f"No runs for {rider}.", reply_to=event_id)
        return
    _changed(mx, room, event_id, rider, r,
             f"update dwlist set downwind = {'true' if downwind else 'false'}"
             f" where id = {sql_str(r['id'])};",
             "downwind", "downwind" if r.get("downwind") else "not a downwind")


def _changed(mx, room, event_id, rider, r, change, kind, was):
    """One dwlist update, then a publish and the run's new summary: the
    tail of !activity and !downwind, as set_gear is of !foil and !board."""
    mx.react(room, event_id, "👀")
    sql = f"use dwp; begin; {change} commit;"
    ok, out = run(["duckdb", "--init", "quack-init.sql", "-c", sql], cwd=DWP_DB_DIR)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as e:
            ok, out = False, str(e)
    if not ok:
        mx.notice(room, f"❌ couldn't change the {kind}:\n{tail(out)}", reply_to=event_id,
                  html=f"❌ couldn't change the {kind}:<pre><code>{escape(tail(out))}</code></pre>")
        return
    text, html = summary(latest(rider, r["id"]), rider)
    mx.notice(room, f"✅ {kind} was {was}\n{text}", reply_to=event_id,
              html=f"✅ {kind} was {escape(was)}<br>{html}")


def gear_for(mx, room, event_id, rider, kind, name, slugs):
    """Say which activities rider's gear (kind) name is for (dwp #117), in
    gear_activities, then re-export. slugs None only reports what it's for
    now; ["any"] (or no slugs) clears it: gear with none is offered for every
    activity, gear with some only for those. Only the rider's own gear:
    matched like !gear (an exact name wins, else one piece of the name)."""
    own = query(f'select id::varchar as id, "name" from gear where rider = {sql_str(rider)} '
                f'and kind = {sql_str(kind)} order by "name"')
    exact = [g for g in own if g["name"].lower() == name.strip().lower()]
    hits = exact or [g for g in own if name.strip().lower() in g["name"].lower()]
    if len(hits) != 1:
        why = (f"'{name}' matches more than one {kind}: {', '.join(g['name'] for g in hits)}"
               if hits else f"{rider} has no {kind} matching '{name}'")
        mx.notice(room, f"🤔 {why}.", reply_to=event_id)
        return
    g = hits[0]
    acts = {row["slug"]: row["name"] for row in query('select slug, "name" from activities order by slug')}
    now = [row["activity"] for row in query(
        f"select activity from gear_activities where gear_id = '{g['id']}' order by activity")]

    def said(slugs):
        return ", ".join(acts.get(a, a) for a in slugs) if slugs else "every activity"

    if slugs is None:
        mx.notice(room, f"{g['name']} is for {said(now)}.", reply_to=event_id)
        return
    slugs = [] if [a.lower() for a in slugs] in ([], ["any"]) else [a.lower() for a in slugs]
    unknown = [a for a in slugs if a not in acts]
    if unknown:
        mx.notice(room, f"🤔 no activity {', '.join(repr(a) for a in unknown)}. "
                        f"The activities are: {', '.join(acts)}.", reply_to=event_id)
        return
    mx.react(room, event_id, "👀")
    sql = (f"use dwp; begin; delete from gear_activities where gear_id = '{g['id']}'; "
           + "".join(f"insert into gear_activities values ('{g['id']}', {sql_str(a)}); "
                     for a in dict.fromkeys(slugs))
           + "commit;")
    ok, out = run(["duckdb", "--init", "quack-init.sql", "-c", sql], cwd=DWP_DB_DIR)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as e:
            ok, out = False, str(e)
    if not ok:
        mx.notice(room, f"❌ couldn't change what {g['name']} is for:\n{tail(out)}", reply_to=event_id,
                  html=f"❌ couldn't change what {escape(g['name'])} is for:"
                       f"<pre><code>{escape(tail(out))}</code></pre>")
        return
    mx.notice(room, f"✅ {g['name']} is for {said(slugs)} (was {said(now)}).", reply_to=event_id)


def top_speed(dwid):
    rows = query(f"select max_speed_kmh from run_top_speed where dwid = '{dwid}'")
    return rows[0]["max_speed_kmh"] if rows else None


def glitch(mx, room, event_id, dwid, rider, sender, undo=False):
    """Exclude run dwid's top-speed point from its top speed (or, with undo,
    put back every point excluded from it), recompute, then re-export. The
    trackpoints themselves are left alone (speed_exclusions in schema.sql)."""
    mx.react(room, event_id, "👀")
    was = top_speed(dwid)
    if was is None:
        mx.notice(room, "That run has no track to take a speed from.", reply_to=event_id)
        return
    if undo:
        change = f"delete from speed_exclusions where dwid = '{dwid}'; "
    else:
        change = ("insert into speed_exclusions "
                  f"select dwid, ts, speed, {sql_str('!glitch by ' + sender)}, now() "
                  f"from dws d where dwid = '{dwid}' and speed = "
                  f"(select max_speed_kmh from run_top_speed where dwid = '{dwid}') "
                  "and not exists (select 1 from speed_exclusions e "
                  "where e.dwid = d.dwid and e.ts = d.ts) order by ts limit 1; ")
    sql = ("use dwp; begin; "
           + change +
           "update dwlist as l set max_speed_kmh = t.max_speed_kmh from run_top_speed t "
           f"where l.id = t.dwid and l.id = '{dwid}'; commit;")
    ok, out = run(["duckdb", "--init", "quack-init.sql", "-c", sql], cwd=DWP_DB_DIR)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as e:
            ok, out = False, str(e)
    if not ok:
        mx.notice(room, f"❌ couldn't change the top speed:\n{tail(out)}", reply_to=event_id,
                  html=f"❌ couldn't change the top speed:<pre><code>{escape(tail(out))}</code></pre>")
        return
    now = top_speed(dwid)
    url = f"https://{rider}.downwind.pro/run.html?id={dwid}"
    what = "put back every dropped reading" if undo else f"dropped the {was:.1f} km/h reading"
    mx.notice(room, f"✅ {what}: top speed {was:.1f} → {now:.1f} km/h\n{url}",
              reply_to=event_id,
              html=f'✅ {escape(what)}: top speed {was:.1f} → {now:.1f} km/h '
                   f'(<a href="{url}">run</a>)')


# Where a !trim puts a run's start or end: a Hawaii time on the run's day
# (10:42), or minutes in from the track's own start or end (20m, +20m).
TRIM_AT = re.compile(r"(?:(\d{1,2}):(\d{2})|\+?(\d+)m(?:in)?)$")


def trim_at(spec, t0, t1, is_end):
    """Epoch seconds of trim point spec on a track from t0 to t1, or None
    if spec isn't one."""
    m = TRIM_AT.match(spec)
    if not m:
        return None
    if m.group(3):
        return t1 - 60 * int(m.group(3)) if is_end else t0 + 60 * int(m.group(3))
    day = datetime.fromtimestamp(t0, HST)
    return day.replace(hour=int(m.group(1)), minute=int(m.group(2)), second=0).timestamp()


def hm(t):
    return f"{datetime.fromtimestamp(t, HST):%H:%M}"


def trim(mx, room, event_id, dwid, rider, sender, start=None, end=None, undo=False, auto=False):
    """Trim run dwid to its trackpoints from start to end (trim points as
    TRIM_AT takes them; a missing one keeps the run's current trim there),
    with undo, untrim it, or with auto, drop its trim and trim its ends on
    land afresh as an import does (auto-trim.sql); then recompute its stats
    and re-export. The trackpoints themselves are left alone (run_trims in
    schema.sql)."""
    raw = query(f"select epoch(min(ts)) as t0, epoch(max(ts)) as t1 from dws where dwid = '{dwid}'")
    if not raw or raw[0]["t0"] is None:
        mx.notice(room, "That run has no track to trim.", reply_to=event_id)
        return
    t0, t1 = raw[0]["t0"], raw[0]["t1"]
    cur = query("select epoch(start_ts) as s, epoch(end_ts) as e from run_trims "
                f"where dwid = '{dwid}'")
    cur = cur[0] if cur else {"s": None, "e": None}
    if not (start or end or undo or auto):
        url = f"https://{rider}.downwind.pro/run.html?id={dwid}"
        now = (f"trimmed to {hm(cur['s'] or t0)}–{hm(cur['e'] or t1)} "
               f"of {hm(t0)}–{hm(t1)}" if cur["s"] or cur["e"] else
               f"not trimmed ({hm(t0)}–{hm(t1)})")
        mx.notice(room, f"That run is {now}. !trim start 10:42 (or start 20m) and "
                        f"!trim end 12:05 (or end 5m) trim it, !trim auto trims its ends on land, "
                        f"!trim undo puts it back.\n{url}",
                  reply_to=event_id)
        return
    s, e = None, None
    if not (undo or auto):
        s = trim_at(start, t0, t1, False) if start else cur["s"]
        e = trim_at(end, t0, t1, True) if end else cur["e"]
        if (start and s is None) or (end and e is None):
            mx.notice(room, "A trim point is a time like 10:42 or minutes like 20m.",
                      reply_to=event_id)
            return
        s = None if s is not None and s <= t0 else s
        e = None if e is not None and e >= t1 else e
        if (e or t1) - (s or t0) < 60:
            mx.notice(room, f"That leaves nothing of the run ({hm(t0)}–{hm(t1)}).",
                      reply_to=event_id)
            return
    mx.react(room, event_id, "👀")
    was = latest(rider, dwid)
    ts = lambda t: "null" if t is None else f"to_timestamp({t})"  # noqa: E731
    change = f"delete from run_trims where dwid = '{dwid}'; "
    if auto:
        pass  # db_change's auto trim makes the new one, if the run starts or ends on land
    elif s is not None or e is not None:
        change += (f"insert into run_trims values ('{dwid}', {ts(s)}, {ts(e)}, "
                   f"{sql_str('!trim by ' + sender)}, now()); ")
    elif cur["s"] is not None or cur["e"] is not None:
        # Undone: a row with neither end, so restat --auto-trim (or
        # --nearest-land) doesn't trim it again (auto-trim.sql skips a run
        # with any row). It trims nothing.
        change += (f"insert into run_trims values ('{dwid}', null, null, "
                   f"{sql_str('!trim undo by ' + sender)}, now()); ")
    ok, out = db_change("trim", dwid, change, [dwid], auto_trim=auto)
    if ok and auto:
        new = query("select epoch(start_ts) as s, epoch(end_ts) as e from run_trims "
                    f"where dwid = '{dwid}'")
        s, e = (new[0]["s"], new[0]["e"]) if new else (None, None)
    if not ok:
        mx.notice(room, f"❌ couldn't trim the run:\n{tail(out)}", reply_to=event_id,
                  html=f"❌ couldn't trim the run:<pre><code>{escape(tail(out))}</code></pre>")
        return
    what = (f"{'auto ' if auto else ''}trimmed to {hm(s or t0)}–{hm(e or t1)} of {hm(t0)}–{hm(t1)}"
            if s is not None or e is not None else
            f"nothing on land at either end, untrimmed ({hm(t0)}–{hm(t1)})" if auto else
            f"untrimmed ({hm(t0)}–{hm(t1)})")
    what += f", was {was['distance_km']:.1f} km" if was and was.get("distance_km") else ""
    text, html = summary(latest(rider, dwid), rider)
    mx.notice(room, f"✅ {what}\n{text}", reply_to=event_id,
              html=f"✅ {escape(what)}<br>{html}")


def db_change(what, dwid, change, dwids, auto_trim=False):
    """Run change on the database, recompute runs dwids' stats in the same
    transaction (with auto_trim, first trimming those with no trim where
    they start or end on land), then re-export; (ok, output)."""
    sql = ("use dwp; begin; "
           + change + dwp_publish.run_stats_sql(dwids, auto_trim) + "\ncommit;")
    ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c", sql], cwd=DWP_DB_DIR)
    if not ok:
        write_failed(what, out)  # app work: a database that's away waits (dwp #226)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as err:
            ok, out = False, str(err)
    return ok, out


def raw_span(dwid):
    """(first, last) epoch seconds of run dwid's trackpoints, untrimmed, or None."""
    rows = query(f"select epoch(min(ts)) as t0, epoch(max(ts)) as t1 from dws where dwid = '{dwid}'")
    return (rows[0]["t0"], rows[0]["t1"]) if rows and rows[0]["t0"] is not None else None


def kept_span(dwid, span):
    """(first, last) epoch seconds of the part of run dwid its trim keeps,
    given its raw span."""
    trim = query("select epoch(start_ts) as s, epoch(end_ts) as e from run_trims "
                 f"where dwid = '{dwid}'")
    return (trim and trim[0]["s"]) or span[0], (trim and trim[0]["e"]) or span[1]


def split_change(dwid, new, t):
    """SQL splitting run dwid at epoch seconds t: a copy of its dwlist row
    and gear becomes run new, its trackpoints from t on (with their speed
    exclusions and the run's end trim) move to it."""
    return (
        f"insert into dwlist select * replace ('{new}'::uuid as id) from dwlist where id = '{dwid}'; "
        f"insert into run_gear select '{new}', gear_id from run_gear where dwid = '{dwid}'; "
        f"update dws set dwid = '{new}' where dwid = '{dwid}' and ts >= to_timestamp({t}); "
        f"update speed_exclusions set dwid = '{new}' where dwid = '{dwid}' and ts >= to_timestamp({t}); "
        # Pins, their edits (dwp #192) and what the recorder saw follow their time.
        f"update run_pins set dwid = '{new}' where dwid = '{dwid}' and ts >= to_timestamp({t}); "
        f"update pin_edits set dwid = '{new}' where dwid = '{dwid}' and coalesce(\"at\", ts) >= to_timestamp({t}); "
        f"update run_recorder set dwid = '{new}' where dwid = '{dwid}' and ts >= to_timestamp({t}); "
        f"insert into run_trims select '{new}', null, end_ts, reason, added_at from run_trims "
        f"where dwid = '{dwid}' and end_ts is not null; "
        f"update run_trims set end_ts = null where dwid = '{dwid}'; "
        f"delete from run_trims where dwid = '{dwid}' and start_ts is null; ")


def split_off(dwid, rider, end):
    """The rider's run split off run dwid, whose track ends at end (epoch
    seconds): the one run whose track starts within a minute after it
    (separate runs are always further apart), or None."""
    nxt = query(f"select dwid::varchar as id from dws where dwid in "
                f"(select id from dwlist where rider = {sql_str(rider)} and id <> '{dwid}') "
                f"group by dwid having min(ts) > to_timestamp({end}) "
                f"and min(ts) <= to_timestamp({end}) + interval 60 second")
    return nxt[0]["id"] if len(nxt) == 1 else None


def unsplit_change(dwid, nxt, reason):
    """SQL joining run nxt back onto run dwid: its trackpoints move back, it
    is deleted, dwid keeps its own start trim and takes nxt's end trim."""
    return (
        f"create temp table joined as select "
        f"(select start_ts from run_trims where dwid = '{dwid}') as s, "
        f"(select end_ts from run_trims where dwid = '{nxt}') as e; "
        f"delete from run_trims where dwid in ('{dwid}', '{nxt}'); "
        f"insert into run_trims select '{dwid}', s, e, {sql_str(reason)}, now() "
        "from joined where s is not null or e is not null; drop table joined; "
        f"update dws set dwid = '{dwid}' where dwid = '{nxt}'; "
        f"update speed_exclusions set dwid = '{dwid}' where dwid = '{nxt}'; "
        f"update run_pins set dwid = '{dwid}' where dwid = '{nxt}'; "
        f"update pin_edits set dwid = '{dwid}' where dwid = '{nxt}'; "
        f"update run_recorder set dwid = '{dwid}' where dwid = '{nxt}'; "
        f"delete from run_gear where dwid = '{nxt}'; "
        f"delete from dwlist where id = '{nxt}'; ")


def split(mx, room, event_id, dwid, rider, sender, at):
    """Split run dwid at trim point at (TRIM_AT): a copy of its dwlist row
    becomes a new run, its trackpoints from there on move to it (with their
    speed exclusions and the run's end trim), and both are recomputed and
    re-exported. !unsplit puts them back together."""
    span = raw_span(dwid)
    if not span:
        mx.notice(room, "That run has no track to split.", reply_to=event_id)
        return
    t0, t1 = span
    lo, hi = kept_span(dwid, span)
    t = trim_at(at, t0, t1, False)
    if t is None:
        mx.notice(room, "!split takes a time like 12:45 or minutes in like 40m.",
                  reply_to=event_id)
        return
    if not lo + 60 <= t <= hi - 60:
        mx.notice(room, f"Split somewhere within the run ({hm(lo)}–{hm(hi)}).",
                  reply_to=event_id)
        return
    mx.react(room, event_id, "👀")
    new = str(uuid.uuid4())
    ok, out = db_change("split", dwid, split_change(dwid, new, t), [dwid, new])
    if not ok:
        mx.notice(room, f"❌ couldn't split the run:\n{tail(out)}", reply_to=event_id,
                  html=f"❌ couldn't split the run:<pre><code>{escape(tail(out))}</code></pre>")
        return
    a, ah = summary(latest(rider, dwid), rider)
    b, bh = summary(latest(rider, new), rider)
    url = f"https://{rider}.downwind.pro/run.html?id="
    mx.notice(room, f"✅ split at {hm(t)} (!unsplit {url}{dwid} puts it back)\n{a}\n\n{b}",
              reply_to=event_id,
              html=f'✅ split at {hm(t)} (<code>!unsplit</code> the <a href="{url}{dwid}">first '
                   f'half</a> puts it back)<br>{ah}<br><br>{bh}')


def unsplit(mx, room, event_id, dwid, rider, sender):
    """Join run dwid with the run split off it: the rider's run whose track
    starts within a minute of dwid's end (separate runs are always further
    apart; split_off). unsplit_change joins them, and dwid is recomputed."""
    span = raw_span(dwid)
    if not span:
        mx.notice(room, "That run has no track.", reply_to=event_id)
        return
    nxt = split_off(dwid, rider, span[1])
    if not nxt:
        mx.notice(room, "No run starts right where that one ends, so it wasn't split "
                        "(or give the first half).", reply_to=event_id)
        return
    mx.react(room, event_id, "👀")
    ok, out = db_change("unsplit", dwid, unsplit_change(dwid, nxt, "!unsplit by " + sender), [dwid])
    if not ok:
        mx.notice(room, f"❌ couldn't unsplit the run:\n{tail(out)}", reply_to=event_id,
                  html=f"❌ couldn't unsplit the run:<pre><code>{escape(tail(out))}</code></pre>")
        return
    text, html = summary(latest(rider, dwid), rider)
    mx.notice(room, f"✅ joined back up\n{text}", reply_to=event_id,
              html=f"✅ joined back up<br>{html}")


def delete_sql(dwid):
    """The statements that take run dwid out of the database: its dwlist row,
    trackpoints, trims, synthesized points, speed exclusions, gear links,
    recorder log and pins. Its import records (app_uploads, matrix_imports)
    stay, so nothing imports it again on its own, and so it can be brought
    back from its kept file (edits.py, the deleted field)."""
    return "".join(f"delete from {t} where dwid = '{dwid}'; " for t in
                   ("speed_exclusions", "run_trims", "synth_points", "run_gear", "run_recorder",
                    "run_pins", "pin_edits", "dws")) + f"delete from dwlist where id = '{dwid}'; "


def delete_run(mx, room, event_id, dwid, rider, sender):
    """Delete run dwid from the database (delete_sql) in one commit, then
    re-publish (the lists drop it; its track file in S3 is left for
    !publish orphans --delete)."""
    mx.react(room, event_id, "👀")
    sql = f"use dwp; begin; {delete_sql(dwid)}commit;"
    ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c", sql], cwd=DWP_DB_DIR)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as err:
            ok, out = False, f"deleted, but publishing failed: {err}"
    if not ok:
        mx.notice(room, f"❌ couldn't delete the run:\n{tail(out)}", reply_to=event_id,
                  html=f"❌ couldn't delete the run:<pre><code>{escape(tail(out))}</code></pre>")
        return
    mx.react(room, event_id, "🗑️")  # no reply: the question already shows the run


RUN_ID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


def app_trim(msg, say):
    """A trim asked for from the apps' run page (dwp #142) or the rider's
    site (dwp #112): dwp-api's dwp/api/trim {trim: {rider, run, action,
    start?, end?}}. Only on the rider's own run: undo keeps the whole run,
    with a row that trims nothing so auto trim doesn't come back (as !trim
    undo); auto drops the trim and trims the ends on land afresh (as !trim
    auto); set keeps the run from start to end, epoch seconds (as !trim
    start/end; an end at or past the track's own is no trim there). Then
    restat and republish, and say(text) tells the admin room what was done."""
    t = msg.get("trim") or {}
    src = where_from(t.get("device"))
    dwid, rider, action = str(t.get("run") or ""), t.get("rider"), t.get("action")
    if action not in ("undo", "auto", "set") or not RUN_ID.fullmatch(dwid) or not rider:
        return
    url = f"https://{rider}.downwind.pro/run.html?id={dwid}"
    if not query(f"select 1 from dwlist where id = '{dwid}' and rider = {sql_str(rider)}"):
        say(f"📱 {rider} asked to {action} trim a run that isn't theirs; left alone.\n{url}")
        return
    change = f"delete from run_trims where dwid = '{dwid}'; "
    if action == "undo":
        change += (f"insert into run_trims values ('{dwid}', null, null, "
                   f"{sql_str('app undo by ' + rider)}, now()); ")
    elif action == "set":
        span = raw_span(dwid)
        try:
            s, e = float(t.get("start")), float(t.get("end"))
        except (TypeError, ValueError):
            return
        if not span or e - s < 60 or e <= span[0] or s >= span[1]:
            say(f"🌐 {rider}'s trim{src} leaves too little of the run; left alone.\n{url}")
            return
        ts = lambda v, edge: "null" if edge else f"to_timestamp({v})"  # noqa: E731
        # Undone ends are a row with neither, as undo leaves (auto trim skips it).
        change += (f"insert into run_trims values ('{dwid}', {ts(s, s <= span[0])}, {ts(e, e >= span[1])}, "
                   f"{sql_str('site trim by ' + rider)}, now()); ")
    ok, out = db_change("trim", dwid, change, [dwid], auto_trim=action == "auto")
    done = {"undo": "undo trim", "auto": "auto trim", "set": "trim"}[action]
    if not ok:
        say(f"❌ {rider}'s {done} failed:\n{tail(out)}\n{url}")
        return
    if action == "set":
        say(f"🌐 {rider} trimmed a run{src} to {hm(max(s, span[0]))}–{hm(min(e, span[1]))} "
            f"of {hm(span[0])}–{hm(span[1])}.\n{url}")
        return
    say(f"📱 {rider} {'undid the trim on' if action == 'undo' else 'auto trimmed'} a run from the app.\n{url}")


def app_glitch(msg, say):
    """A top-speed glitch from the rider's site (dwp #112): dwp-api's
    dwp/api/glitch {glitch: {rider, run, action, at?}}. Only on the rider's
    own run: drop leaves the reading at time at (epoch seconds, as the site
    showed it) out of the run's top speed (as !glitch), restore puts every
    dropped reading back (as !glitch undo). Then republish, and say(text)
    tells the admin room what was done."""
    g = msg.get("glitch") or {}
    src = where_from(g.get("device"))
    dwid, rider, action = str(g.get("run") or ""), g.get("rider"), g.get("action")
    if action not in ("drop", "restore") or not RUN_ID.fullmatch(dwid) or not rider:
        return
    url = f"https://{rider}.downwind.pro/run.html?id={dwid}"
    if not query(f"select 1 from dwlist where id = '{dwid}' and rider = {sql_str(rider)}"):
        say(f"🌐 {rider} asked to change the top speed of a run that isn't theirs; left alone.\n{url}")
        return
    was = top_speed(dwid)
    if action == "restore":
        change = f"delete from speed_exclusions where dwid = '{dwid}'; "
    else:
        try:
            at = float(g.get("at"))
        except (TypeError, ValueError):
            return
        change = ("insert into speed_exclusions "
                  f"select dwid, ts, speed, {sql_str('site glitch by ' + rider)}, now() "
                  f"from dws d where dwid = '{dwid}' and abs(tsi - {at}) < 0.5 "
                  "and not exists (select 1 from speed_exclusions e "
                  "where e.dwid = d.dwid and e.ts = d.ts) order by speed desc limit 1; ")
    sql = ("use dwp; begin; " + change +
           "update dwlist as l set max_speed_kmh = t.max_speed_kmh from run_top_speed t "
           f"where l.id = t.dwid and l.id = '{dwid}'; commit;")
    ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c", sql], cwd=DWP_DB_DIR)
    if not ok:
        write_failed("glitch", out)  # app work: a database that's away waits (dwp #226)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as e:
            ok, out = False, str(e)
    if not ok:
        say(f"❌ {rider}'s top speed change{src} failed:\n{tail(out)}\n{url}")
        return
    now = top_speed(dwid)
    what = "put back every dropped reading" if action == "restore" else "dropped a top-speed reading"
    fmt = lambda v: "—" if v is None else f"{v:.1f}"  # noqa: E731
    say(f"🌐 {rider} {what}{src}: top speed {fmt(was)} → {fmt(now)} km/h.\n{url}")


def app_split(msg, say):
    """A split or join from the rider's site (dwp #148): dwp-api's
    dwp/api/split {split: {rider, run, action, at?}}. Only on the rider's
    own run: split cuts it in two at time at (epoch seconds), at least a
    minute inside the part its trim keeps (as !split); join puts back the
    run split off it, the one starting within a minute of its end (as
    !unsplit; run is the first part). Then restat and republish, and
    say(text) tells the admin room what was done."""
    m = msg.get("split") or {}
    src = where_from(m.get("device"))
    dwid, rider, action = str(m.get("run") or ""), m.get("rider"), m.get("action")
    if action not in ("split", "join") or not RUN_ID.fullmatch(dwid) or not rider:
        return
    url = f"https://{rider}.downwind.pro/run.html?id="
    if not query(f"select 1 from dwlist where id = '{dwid}' and rider = {sql_str(rider)}"):
        say(f"🌐 {rider} asked to {action} a run that isn't theirs; left alone.\n{url}{dwid}")
        return
    span = raw_span(dwid)
    if not span:
        say(f"🌐 {rider} asked to {action} a run with no track; left alone.\n{url}{dwid}")
        return
    if action == "split":
        try:
            t = float(m.get("at"))
        except (TypeError, ValueError):
            return
        lo, hi = kept_span(dwid, span)
        if not lo + 60 <= t <= hi - 60:
            say(f"🌐 {rider}'s split{src} at {hm(t)} isn't within the run "
                f"({hm(lo)}–{hm(hi)}); left alone.\n{url}{dwid}")
            return
        new = str(uuid.uuid4())
        ok, out = db_change("split", dwid, split_change(dwid, new, t), [dwid, new])
        done = f"split a run{src} at {hm(t)}.\n{url}{dwid}\n{url}{new}"
    else:
        nxt = split_off(dwid, rider, span[1])
        if not nxt:
            say(f"🌐 {rider} asked to join a run{src}, but no run of theirs starts "
                f"right where it ends; left alone.\n{url}{dwid}")
            return
        ok, out = db_change("unsplit", dwid, unsplit_change(dwid, nxt, "site join by " + rider), [dwid])
        done = f"joined a run back up{src}.\n{url}{dwid}"
    if not ok:
        say(f"❌ {rider}'s {action}{src} failed:\n{tail(out)}\n{url}{dwid}")
        return
    say(f"🌐 {rider} {done}")


GEAR_KIND = re.compile(r"[a-z_]{1,20}")


def app_gear(msg, say):
    """A run's gear changed from the rider's site or apps (dwp #97): dwp-api's
    dwp/api/run-gear {gear: {rider, run, kind, name}}. Only on the rider's
    own run and a known gear kind; the name is matched as !gear matches it
    ("new <name>" for gear nobody has, "unspecified" takes it off). kind
    may also be a run field (RUN_FIELDS: activity, downwind). Then
    publish, and say(text) tells the admin room what was done."""
    g = msg.get("gear") or {}
    dwid, rider = str(g.get("run") or ""), g.get("rider")
    src = where_from(g.get("device"))
    kind, name = str(g.get("kind") or ""), str(g.get("name") or "").strip()
    if not RUN_ID.fullmatch(dwid) or not rider or not GEAR_KIND.fullmatch(kind) or not name:
        return
    url = f"https://{rider}.downwind.pro/run.html?id={dwid}"
    field = kind in RUN_FIELDS
    if not field and not query(f"select 1 from gear_kinds where kind = {sql_str(kind)}"):
        say(f"🌐 {rider} asked to set a run's {kind}, which isn't a gear kind; left alone.\n{url}")
        return
    r = query(f"select * from dwlist where id = '{dwid}' and rider = {sql_str(rider)}")
    if not r:
        say(f"🌐 {rider} asked to change the {kind} on a run that isn't theirs; left alone.\n{url}")
        return
    if field:
        value, change, why = run_field(dwid, kind, name)
    else:
        value, why = resolve_gear(rider, kind, name)
        change = None if why else gear_sql(dwid, kind, value, rider)
    if why:
        say(f"🌐 {rider}'s {kind} change{src} didn't match: {why}.\n{url}")
        return
    ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c",
                   f"use dwp; begin; {change}commit;"], cwd=DWP_DB_DIR)
    if not ok:
        write_failed("run gear", out)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as e:
            ok, out = False, str(e)
    if not ok:
        say(f"❌ {rider}'s {kind} change{src} failed:\n{tail(out)}\n{url}")
        return
    say(f"🌐 {rider} set a run's {kind} to {value or 'none'}{src}.\n{url}")


def where_from(device):
    """" from the site", " from the app" or " from the command line" for
    the device that asked (dwp-api's /backend/devices kind), for the admin
    room's line; "" when that can't be told."""
    if not device:
        return ""
    try:
        import app_people
        for p in app_people._call("/backend/devices?days=2")["devices"]:
            if p.get("device") == device:
                return {"browser": " from the site", "cli": " from the command line"}.get(p.get("kind") or "", " from the app")
    except Exception:  # no token, no dwp-api: say less, do the edit anyway
        pass
    return ""


# What else dwp/api/run-gear can set on a run besides its gear: the
# activity (an activities slug, as !activity) and whether it was a
# downwinder ("true" or "false", as !downwind). The apps' Edit run sheet
# sends these the same way as gear, so dwp-api needs nothing new.
RUN_FIELDS = ("activity", "downwind")


def run_field(dwid, kind, name):
    """(value, sql, why) for setting run field kind (RUN_FIELDS) to name."""
    if kind == "activity":
        slug = name.strip().lower()
        known = [row["slug"] for row in query("select slug from activities order by slug")]
        if slug not in known:
            return None, None, f"no activity '{slug}'"
        return slug, f"update dwlist set activity = {sql_str(slug)} where id = '{dwid}'; ", None
    flag = name.strip().lower()
    if flag not in ("true", "false"):
        return None, None, "downwind is true or false"
    return flag, f"update dwlist set downwind = {flag} where id = '{dwid}'; ", None


GEAR_NAME_MAX = 80


def app_gear_edit(msg, say):
    """A rider's gear from the apps' Equipment page (dwp #107): dwp-api's
    dwp/api/gear {gear: {rider, kind, name, to?, retired?, activities?}}.
    The rider's own gear of that kind named name (case aside) is made if
    there's none, then renamed to `to`, retired or not, and said to be for
    those activities ([] is everything, as !gearfor any), each only where
    given. One transaction, then publish; say(text) tells the admin room."""
    g = msg.get("gear") or {}
    rider, kind = g.get("rider"), str(g.get("kind") or "")
    name = str(g.get("name") or "").strip()
    to = g.get("to")
    to = str(to).strip() if to is not None else None
    retired, acts = g.get("retired"), g.get("activities")
    if (not rider or not GEAR_KIND.fullmatch(kind) or not name or len(name) > GEAR_NAME_MAX
            or (to is not None and (not to or len(to) > GEAR_NAME_MAX))
            or (retired is not None and not isinstance(retired, bool))
            or (acts is not None and (not isinstance(acts, list) or not all(isinstance(a, str) for a in acts)))):
        return
    if not query(f"select 1 from gear_kinds where kind = {sql_str(kind)}"):
        say(f"🌐 {rider} asked to change a {kind}, which isn't a gear kind; left alone.")
        return
    sql, did, why = gear_edit_sql(rider, kind, name, to, retired, acts)
    if why:
        say(f"🌐 {rider}'s {kind} {name}: {why}; left alone.")
        return
    if not sql:
        return
    ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c",
                   f"use dwp; begin; {''.join(sql)} commit;"], cwd=DWP_DB_DIR)
    if not ok:
        write_failed("gear", out)
    if ok:
        try:
            dwp_publish.run()
        except dwp_publish.PublishError as e:
            ok, out = False, str(e)
    if not ok:
        say(f"❌ {rider}'s {kind} change from the app failed:\n{tail(out)}")
        return
    say(f"📱 {rider} {'; '.join(did)} ({kind}).")


def gear_edit_sql(rider, kind, name, to, retired, acts):
    """(sql statements, what they do, why not) for the rider's gear of kind
    named name (case aside): made if there's none, renamed to `to`, retired
    or not, and for activities acts ([] for everything), each only where not
    None. why is set, and nothing done, when it can't be."""
    if acts is not None:
        known = {r["slug"] for r in query("select slug from activities")}
        unknown = [a for a in acts if a not in known]
        if unknown:
            return [], [], f"no activity {', '.join(unknown)}"
    own = query(f'select id::varchar as id, "name", coalesce(retired, false) as retired from gear '
                f'where rider = {sql_str(rider)} and kind = {sql_str(kind)}')
    hit = next((r for r in own if r["name"].lower() == name.lower()), None)
    if to is not None and to.lower() != name.lower() and any(r["name"].lower() == to.lower() for r in own):
        return [], [], f"they already have a {kind} called {to}"
    gid = hit["id"] if hit else str(uuid.uuid4())
    sql, did = [], []
    if not hit:
        sql.append(f"insert into gear (id, rider, kind, \"name\", retired) values ('{gid}', {sql_str(rider)}, "
                   f"{sql_str(kind)}, {sql_str(to or name)}, {'true' if retired else 'false'});")
        did.append(f"added {to or name}")
    else:
        if to is not None and to != hit["name"]:
            sql.append(f"update gear set \"name\" = {sql_str(to)} where id = '{gid}';")
            did.append(f"renamed {hit['name']} to {to}")
        if retired is not None and retired != hit["retired"]:
            sql.append(f"update gear set retired = {'true' if retired else 'false'} where id = '{gid}';")
            did.append(("retired " if retired else "un-retired ") + (to or hit["name"]))
    if acts is not None:
        now = sorted(r["activity"] for r in query(
            f"select activity from gear_activities where gear_id = '{gid}'")) if hit else []
        want = sorted(dict.fromkeys(acts))
        if want != now:
            sql.append(f"delete from gear_activities where gear_id = '{gid}';"
                       + "".join(f"insert into gear_activities values ('{gid}', {sql_str(a)});" for a in want))
            did.append(f"{to or name} is for {', '.join(want) if want else 'everything'}")
    return sql, did, None
