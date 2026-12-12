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

Needs DWP_API_TOKEN_FILE for the GPX fetch, like app_people.py.
"""

import json
import os
import tempfile
import urllib.error
import urllib.request

from app_people import API, Trouble
from common import DWP_DB_DIR, achievements, escape, latest, log, run, runs, sql_str, summary, tail
from importing import SYNC_LOCK, add_run_cmd, foil_lookup_failed, publish_timed, unspecified
from run_edits import resolve_gear

INTERRUPTED = ("The import was interrupted before it finished. If the run isn't on the "
               "site, send the file again.")


def enabled():
    return bool(os.environ.get("DWP_API_TOKEN_FILE"))


def _gpx(uid):
    token = open(os.environ["DWP_API_TOKEN_FILE"]).read().strip()
    req = urllib.request.Request(f"{API}/backend/uploads/{uid}/gpx", headers={"Authorization": f"Bearer {token}"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.read()
    except (urllib.error.URLError, OSError) as e:
        raise Trouble(f"can't fetch the GPX: {e}") from e


def import_upload(u, tmp):
    """Import one upload; (state, report, (text, html) for the rooms or None)."""
    rider, foil, board = u["rider"], u["foil"], u["board"]
    if board and not unspecified(board):
        board, why = resolve_gear(rider, "board", board)
        if why:
            return "failed", {"why": why}, None
    path = os.path.join(tmp, "upload.gpx")
    with open(path, "wb") as f:
        f.write(_gpx(u["id"]))
    with SYNC_LOCK:
        before = runs(rider)
        ok, out = run(add_run_cmd(path, foil, board, rider, publish=False))
        new = runs(rider) - before
    if not ok:
        why = foil_lookup_failed(out)
        return "failed", {"why": why.split("Error: ")[-1].strip() if why else tail(out, 3)}, None
    r = latest(rider, new.pop()) if len(new) == 1 else None
    if not r:
        return "done", {"text": "Imported, but I couldn't tell which run it is."}, None
    text, html = summary(r, rider)
    lines = text.split("\n")
    url = lines.pop() if lines[-1].startswith("https://") else None
    recs = achievements(rider, r["id"])
    pub_time, failed = publish_timed()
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
    uploads this bot took, and which it finished, is kept in a state file,
    so a restart neither imports twice nor leaves one hanging: an importing
    upload the bot didn't take (or took before a restart) is reported
    interrupted."""

    KEEP = 200  # finished ids remembered, against a late resend

    def __init__(self, path, command, broadcast):
        self.path, self.command, self.broadcast = path, command, broadcast
        try:
            with open(path) as f:
                st = json.load(f)
        except (OSError, ValueError):
            st = {}
        self.taking = set(st.get("taking", []))  # asked for importing, not yet started
        self.finished = st.get("finished", [])
        self.started = set()  # importing in this process

    def save(self):
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"taking": sorted(self.taking), "finished": self.finished[-self.KEEP:]}, f)
        os.replace(tmp, self.path)

    def on(self, msg):
        u = msg["upload"]
        uid, state = u["id"], u["state"]
        if uid in self.finished and state in ("queued", "importing"):
            return  # a resend from before we reported it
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
                self.finish(uid, "failed", {"why": INTERRUPTED})
        elif state == "done" and u["seq"] > u["done"]:
            regear([u], self.command)

    def run(self, u):
        uid = u["id"]
        log(f"phone upload {uid}: {u['rider']} {u['name']} foil {u['foil']!r} board {u['board']!r}")
        try:
            with tempfile.TemporaryDirectory(prefix="dwp-upload-") as tmp:
                state, report, said = import_upload(u, tmp)
        except Exception as e:  # the app hears about it rather than waiting forever
            log(f"phone upload {uid} failed: {e!r}")
            state, report, said = "failed", {"why": f"the import broke: {e}"}, None
        self.finish(uid, state, report)
        if said:
            self.broadcast({"msgtype": "m.notice", "body": said[0],
                            "format": "org.matrix.custom.html", "formatted_body": said[1]})

    def finish(self, uid, state, report):
        self.started.discard(uid)
        self.finished.append(uid)
        self.save()
        self.command("upload", {"upload": uid, "state": state, "report": report})


def _gear_sql(u):
    """(The update putting upload u's foil and board on its run, None),
    or (None, why not)."""
    sets = []
    for kind in ("foil", "board"):
        if u[kind] is None:  # no board picked: keep the run's
            continue
        value, why = resolve_gear(u["rider"], kind, u[kind])
        if why:
            return None, why
        sets.append(f"{kind} = {sql_str(value) if value else 'null'}")
    return (f"update dwlist set {', '.join(sets)} where id = {sql_str(u['run'])} "
            f"and rider = {sql_str(u['rider'])};"), None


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
