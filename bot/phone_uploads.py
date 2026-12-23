"""GPX files shared to the phone app, imported the way a GPX sent to the
room is (importing.py): the app sends the file with its foil and board to
dwp-api (api/src/API/Uploads.hs), which tells the bot over MQTT (api_link.py,
live/API.md); the bot takes it, fetches the GPX, runs add-run, publishes,
reports back for the app, and tells the rooms with "runs" on, like a
synced run.

The app can change an upload's foil and board at any time. The bot
imports with the gear the upload has when it takes it; a change made
while it's importing or after comes as a done upload with newer gear,
and the bot puts it on the run, the way !foil and !board do.

A failure isn't the end of an upload (dwp #84): dwp-api queues a failed
one again on a schedule, so an import that broke on our side is tried
again once it's fixed. A file that can't be imported at all is said to be
(dwp-api stops trying it), and one that's run out of tries is announced
once, for a person to look at.

The dwp database can lose a run after its import (dwp #123): it moves
between pitrick and the standby, or a copy older than the import takes
over. dwp-api keeps an imported upload's GPX, and each import
is recorded in the database's app_uploads; when the bot starts it imports
again every kept upload the database has no record of and no run for
(find_lost).

A rider can record a run on a watch and a phone at once (dwp #149): each
device sends its copy, and whichever comes second finds the first's run
(same rider, overlapping times, as import.sql matches a re-import) and is
merged with it (track_merge.py) before add-run, so the run is replaced by
one made of both. Every copy's import is recorded against the run it's
now part of.

Needs DWP_API_TOKEN_FILE for the GPX fetch, like app_people.py.
"""

import json
import os
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

from app_people import API, Trouble
import originals
import track_merge
from common import DWP_DB_DIR, achievements, escape, latest, log, query, run, runs, sql_str, summary, tail
from importing import SYNC_LOCK, add_run_cmd, foil_lookup_failed, publish_timed, unspecified
from run_edits import gear_sql, resolve_gear

INTERRUPTED = ("The import was interrupted before it finished. If the run isn't on the "
               "site, send the file again.")

# add-run's line for a file it can't use at all (db/add-run): trying again
# can't do anything about it, so dwp-api is told not to (dwp #84).
BROKEN_FILE = "the file can't be imported"


def hopeless(out):
    """Whether add-run's failure is one another try can do anything about:
    the file has nothing to import in it, or the foil names none or several.
    Anything else (a duckdb that isn't there, a table not made yet) may well
    work next time."""
    return BROKEN_FILE in out or foil_lookup_failed(out) is not None


def enabled():
    return bool(os.environ.get("DWP_API_TOKEN_FILE"))


def _backend(path, method="GET"):
    token = open(os.environ["DWP_API_TOKEN_FILE"]).read().strip()
    req = urllib.request.Request(f"{API}/backend/{path}", method=method,
                                 headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def _gpx(uid):
    try:
        return _backend(f"uploads/{uid}/gpx")
    except (urllib.error.URLError, OSError) as e:
        raise Trouble(f"can't fetch the GPX: {e}") from e


def _record_sql(rows):
    """SQL recording imports in app_uploads: rows of (upload, rider, dwid or None)."""
    vals = ", ".join(f"({sql_str(u)}, {sql_str(r)}, {sql_str(d) + '::uuid' if d else 'null'}, now())"
                     for u, r, d in rows)
    # or replace: a copy merged into a later import is now part of that run (dwp #149)
    return f"insert or replace into app_uploads(upload, rider, dwid, imported_at) values {vals};"


def record(rows):
    """Note in the database that these uploads imported (dwp #123), so a
    run deleted or replaced later isn't taken for one the database lost.
    A failure is only logged: at worst the run is imported again."""
    if not rows:
        return True
    ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c", f"use dwp; {_record_sql(rows)}"],
                  cwd=DWP_DB_DIR)
    if not ok:
        log(f"phone uploads: couldn't record {len(rows)} import(s) in app_uploads: {tail(out, 3)}")
    return ok


def lost(kept, recorded, present):
    """Of the kept uploads (dwp-api's, imported, GPX still there): those to
    record, since their run is in the database but no record of them is
    (imported before app_uploads, or the record failed), and those the
    database lost, to import again. An upload whose import couldn't tell
    its run is recorded: there's no telling it's gone."""
    to_record, again = [], []
    for u in kept:
        if u["id"] in recorded:
            continue
        if u.get("run") is None or u["run"] in present:
            to_record.append((u["id"], u["rider"], u.get("run")))
        else:
            again.append(u)
    return to_record, again


def find_lost(say=None):
    """Once, as the bot starts: import again the app uploads the database
    lost (dwp #123). Only with a database we can write to: a read-only one
    (the standby holds it) is behind, and would take every run since for
    lost. Any doubt -- a query that fails, dwp-api away -- and nothing is
    queued."""
    try:
        ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c",
                       "use dwp; delete from app_uploads where false;"], cwd=DWP_DB_DIR)
        if not ok:
            log(f"phone uploads: not looking for lost runs, the database isn't writable: {tail(out, 3)}")
            return
        kept = json.loads(_backend("uploads/kept"))["uploads"]
        if not kept:
            return
        ids = ", ".join(sql_str(u["id"]) for u in kept)
        recorded = {r["upload"] for r in query(f"select upload from app_uploads where upload in ({ids})", check=True)}
        runs_ = [u["run"] for u in kept if u.get("run")]
        present = {r["id"] for r in query(
            "select id::varchar as id from dwlist where id::varchar in ("
            + ", ".join(sql_str(d) for d in runs_) + ")", check=True)} if runs_ else set()
    except Exception as e:  # dwp-api away, a query failed: look again next start
        log(f"phone uploads: couldn't look for lost runs: {e!r}")
        return
    to_record, again = lost(kept, recorded, present)
    record(to_record)
    queued = []
    for u in again:
        try:
            _backend(f"uploads/reimport?id={urllib.parse.quote(u['id'])}", method="POST")
            queued.append(u)
        except (urllib.error.URLError, OSError) as e:
            log(f"phone upload {u['id']}: couldn't queue it again: {e}")
    if queued:
        log(f"phone uploads: importing again {len(queued)} the database lost: " + ", ".join(u["id"] for u in queued))
        if say:
            say("📱 The database lost " + (f"{len(queued)} imported runs" if len(queued) > 1 else "an imported run")
                + "; importing again: " + ", ".join(f"{u['rider'].title()} {u['name']}" for u in queued))


def partners_sql(rider, start, end, uid):
    """The other app uploads already in a run of rider's that overlaps
    start..end (epoch seconds), with import.sql's 5 minutes either side."""
    r = sql_str(rider)
    return (f"select a.upload, a.dwid::varchar as dwid from app_uploads a where a.rider = {r} "
            f"and a.upload <> {sql_str(uid)} and a.dwid in ("
            f"select dwid from dws where dwid in (select id from dwlist where rider = {r}) group by dwid "
            f"having min(ts) - interval 5 minute <= to_timestamp({end}) "
            f"and max(ts) + interval 5 minute >= to_timestamp({start})) order by a.upload")


def track_source(rider):
    """Which device's positions the rider wants when there are two
    (riders.track_source): 'watch' unless they've said 'phone'."""
    rows = query(f"select track_source from riders where rider = {sql_str(rider)}", check=True)
    return (rows[0].get("track_source") if rows else None) or "watch"


def merged(u, data):
    """(GPX to import, note, [other upload ids], old run id or None) for
    upload u whose GPX is data: merged with the other devices' copies of
    the same run already imported, or data alone. A copy that can't be
    fetched fails the import (it's tried again later) rather than
    importing this one alone over the merged run."""
    try:
        me = track_merge.Track(data)
    except ET.ParseError:
        return data, None, [], None
    if not me.kind or not me.points:
        return data, None, [], None
    rows = query(partners_sql(u["rider"], me.start, me.end, u["id"]), check=True)
    if not rows:
        return data, None, [], None
    tracks = [me]
    for p in rows:
        t = track_merge.Track(_gpx(p["upload"]), p["upload"])
        if t.kind:
            tracks.append(t)
    if len(tracks) == 1:
        return data, None, [], None
    out, note = track_merge.merge(tracks, track_source(u["rider"]))
    if out is None:
        return data, None, [], None
    return out, note, [t.name for t in tracks[1:]], rows[0]["dwid"]


def import_upload(u, tmp):
    """Import one upload; (state, report, (text, html) for the rooms or None).

    A failed report says whether the file is at fault ("final"), and dwp-api
    takes that as no more tries (dwp #84)."""
    rider, foil, board = u["rider"], u["foil"], u["board"]
    if board and not unspecified(board):
        board, why = resolve_gear(rider, "board", board)
        if why:
            return "failed", {"why": why, "final": True}, None
    path = os.path.join(tmp, "upload.gpx")
    data = _gpx(u["id"])
    with open(path, "wb") as f:
        f.write(data)
    with SYNC_LOCK:
        both, note, others, old = merged(u, data)
        src = path
        if note:
            src = os.path.join(tmp, "merged.gpx")
            with open(src, "wb") as f:
                f.write(both)
            log(f"phone upload {u['id']}: merged with {', '.join(others)}: {note}")
            # the run being replaced keeps its gear when this copy has none
            prev = latest(rider, old) or {}
            if unspecified(foil) and prev.get("foil"):
                foil = prev["foil"]
            if (board is None or unspecified(board)) and prev.get("board"):
                board = prev["board"]
        before = runs(rider)
        ok, out = run(add_run_cmd(src, foil, board, rider, publish=False))
        new = runs(rider) - before
    if not ok:
        why = foil_lookup_failed(out)
        return "failed", {"why": why.split("Error: ")[-1].strip() if why else tail(out, 3),
                          "final": hopeless(out)}, None
    r = latest(rider, new.pop()) if len(new) == 1 else None
    record([(i, rider, r["id"] if r else None) for i in [u["id"]] + others])
    originals.keep(path, "app", u["id"], originals.sidecar(rider, "app", u["name"], r))
    if not r:
        return "done", {"text": "Imported, but I couldn't tell which run it is."}, None
    text, html = summary(r, rider)
    lines = text.split("\n")
    url = lines.pop() if lines[-1].startswith("https://") else None
    recs = achievements(rider, r["id"])
    pub_time, failed = publish_timed()
    if note:
        lines.append("⌚📱 One run from your watch and phone recordings.")
    report = {"text": "\n".join(lines + recs), "url": url, "run": r["id"],
              "published": failed is None}
    if failed:
        report["publishError"] = failed
    room_text = f"📱 {rider.title()}: {text}" + ("\n" + "\n".join(recs) if recs else "")
    room_html = f"📱 {escape(rider.title())}: {html}" + ("<br>" + "<br>".join(map(escape, recs)) if recs else "")
    return "done", report, (room_text, room_html)


class Uploads:
    """The bot's half of an upload's state machine, driven by dwp-api's
    upload messages (api_link.py): a queued one is taken, an importing one
    the bot took is imported, a done one with newer gear gets it. Which
    uploads this bot took, and which it finished and on which try, is kept
    in a state file, so a restart neither imports twice nor leaves one
    hanging: an importing upload the bot didn't take (or took before a
    restart) is reported interrupted.

    A failure isn't the last word (dwp #84): dwp-api queues a failed upload
    again on a schedule, and the bot takes one whose try is newer than the
    one it reported and ignores an older one, which would import the run
    twice. One that's run out of tries is said aloud once."""

    KEEP = 200  # finished ids remembered, against a late resend

    def __init__(self, path, command, broadcast, handoff=None):
        self.path, self.command, self.broadcast = path, command, broadcast
        self.handoff = handoff
        try:
            with open(path) as f:
                st = json.load(f)
        except (OSError, ValueError):
            st = {}
        self.taking = set(st.get("taking", []))  # asked for importing, not yet started
        finished = st.get("finished", [])
        # an older state file kept the ids alone: they were on the first try
        self.finished = {u: 1 for u in finished} if isinstance(finished, list) else dict(finished)
        # in the order they were given up on, so trimming drops the oldest
        # (a set, sorted, dropped by uuid and could tell one again: dwp #88)
        self.given_up = dict.fromkeys(st.get("given_up", []))
        self.started = set()  # importing in this process

    def save(self):
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"taking": sorted(self.taking),
                       "finished": dict(list(self.finished.items())[-self.KEEP:]),
                       "given_up": list(self.given_up)[-self.KEEP:]}, f)
        os.replace(tmp, self.path)

    def on(self, msg):
        u = msg["upload"]
        uid, state, tries = u["id"], u["state"], u.get("tries") or 1
        if state in ("queued", "importing") and self.finished.get(uid, 0) >= tries:
            return  # a resend from before we reported it, not a try again
        if state == "queued":
            if uid not in self.taking:
                self.taking.add(uid)
                self.save()
                self.command("upload", {"upload": uid, "state": "importing"})
        elif state == "importing":
            if uid in self.taking:
                self.taking.discard(uid)
                self.started.add(uid)
                self.save()
                self.run(u)
            elif uid not in self.started:  # taken before a restart, never finished
                self.finish(u, "failed", {"why": INTERRUPTED})
        elif state == "done" and u["seq"] > u["done"]:
            regear([u], self.command)
        elif state == "failed" and u.get("stuck") and uid not in self.given_up:
            self.give_up(u)

    def give_up(self, u):
        """An upload that's out of tries isn't going to import on its own:
        say so once, where it'll be seen (dwp #84)."""
        self.given_up[u["id"]] = None
        self.save()
        if self.handoff:
            why = ((u.get("report") or {}).get("why") or "").strip().split("\n")[0]
            self.handoff(f"📱 {u['rider'].title()} {u['name']} did not import and I have stopped "
                         f"trying it: {why or 'no reason given'}. Send the file again, or have a "
                         f"look at why it did not work.")

    def run(self, u):
        uid = u["id"]
        log(f"phone upload {uid}: {u['rider']} {u['name']} foil {u['foil']!r} board {u['board']!r}")
        try:
            with tempfile.TemporaryDirectory(prefix="dwp-upload-") as tmp:
                state, report, said = import_upload(u, tmp)
        except Exception as e:  # the app hears about it rather than waiting forever
            log(f"phone upload {uid} failed: {e!r}")
            state, report, said = "failed", {"why": f"the import broke: {e}"}, None
        self.finish(u, state, report)
        if said:
            self.broadcast({"msgtype": "m.notice", "body": said[0],
                            "format": "org.matrix.custom.html", "formatted_body": said[1]})

    def finish(self, u, state, report):
        """Report how the try of this upload went: dwp-api reads the try it
        was on when it decides whether to try again."""
        self.started.discard(u["id"])
        self.finished[u["id"]] = u.get("tries") or 1
        self.save()
        self.command("upload", {"upload": u["id"], "state": state, "report": report})


def _gear_sql(u):
    """(The SQL putting upload u's foil and board on its run, None), or
    (None, why not). Gear lives in the gear table (dwp #99): each kind is
    resolved to the rider's gear row -- created when they have none -- and the run
    links to it (run_gear); an absent kind keeps the run's."""
    parts = []
    for kind in ("foil", "board"):
        if u[kind] is None:  # no board picked: keep the run's
            continue
        value, why = resolve_gear(u["rider"], kind, u[kind])
        if why:
            return None, why
        parts.append(gear_sql(u["run"], kind, value, u["rider"]))
    return ("".join(parts) or None), None


def regear(changes, command):
    """Put the app's gear changes on runs already imported, then publish
    once; each is reported back so the app stops showing it pending."""
    done = []
    for u in changes:
        sql, why = _gear_sql(u) if u.get("run") else (None, "I couldn't tell which run it is.")
        if sql:
            log(f"phone upload {u['id']}: gear foil {u['foil']!r} board {u['board']!r} on run {u['run']}")
            with SYNC_LOCK:
                ok, out = run(["duckdb", "--init", "quack-init.sql", "-c", f"use dwp; begin; {sql} commit;"],
                              cwd=DWP_DB_DIR)
            if not ok:
                why = f"couldn't change the run: {tail(out, 3)}"
        if why:
            command("upload", {"upload": u["id"], "gear": u["seq"], "why": why})
        else:
            done.append(u)
    if not done:
        return
    _, failed = publish_timed()
    if failed:  # the change is in the database; the next publish shows it
        log(f"phone uploads: publish after gear changes failed: {failed}")
    for u in done:
        command("upload", {"upload": u["id"], "gear": u["seq"]})
