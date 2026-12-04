"""GPX files shared to the phone app, imported the way a GPX sent to the
room is (importing.py): the app sends the file with its foil and board to
dwp-api (live/app_uploads.py), and every half minute or so the bot takes
what's waiting, runs add-run, publishes, writes the report back for the
app, and tells the rooms with "runs" on, like a synced run.

The app can change an upload's foil and board at any time. The bot
imports with the gear the upload has when it takes it; a change made
while it's importing or after is listed by dwp-api (regear), and the bot
puts it on the run, the way !foil and !board do.

Needs DWP_API_TOKEN_FILE, like app_people.py.
"""

import os
import tempfile
import urllib.error
import urllib.request

from app_people import API, Trouble, _call
from common import DWP_DB_DIR, achievements, escape, latest, log, run, runs, sql_str, summary, tail
from importing import SYNC_LOCK, add_run_cmd, foil_lookup_failed, publish_timed, unspecified
from run_edits import resolve_gear

INTERRUPTED = ("The import was interrupted before it finished. If the run isn't on the "
               "site, send the file again.")


def enabled():
    return bool(os.environ.get("DWP_API_TOKEN_FILE"))


def _gpx(uid):
    token = open(os.environ["DWP_API_TOKEN_FILE"]).read().strip()
    req = urllib.request.Request(f"{API}/v1/uploads/{uid}/gpx", headers={"Authorization": f"Bearer {token}"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.read()
    except (urllib.error.URLError, OSError) as e:
        raise Trouble(f"can't fetch the GPX: {e}") from e


def _move(uid, state, report=None):
    return _call(f"/v1/uploads/{uid}", {"state": state, **({"report": report} if report is not None else {})})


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


def process(broadcast):
    """Import everything waiting; broadcast(content) tells the rooms."""
    try:
        waiting = _call("/v1/uploads")["uploads"]
    except Trouble as e:
        log(f"phone uploads: {e}")
        return
    for u in waiting:
        uid = u["id"]
        try:
            if u["state"] == "importing":  # taken long ago and never finished
                _move(uid, "failed", {"why": INTERRUPTED})
                continue
            took = _move(uid, "importing")
            # The gear as it is now, in case the app changed it since the list.
            u = {**u, "foil": took.get("foil", u["foil"]), "board": took.get("board", u["board"])}
        except Trouble as e:
            log(f"phone upload {uid}: {e}")
            continue
        log(f"phone upload {uid}: {u['rider']} {u['name']} foil {u['foil']!r} board {u['board']!r}")
        try:
            with tempfile.TemporaryDirectory(prefix="dwp-upload-") as tmp:
                state, report, said = import_upload(u, tmp)
        except Exception as e:  # the app hears about it rather than waiting forever
            log(f"phone upload {uid} failed: {e!r}")
            state, report, said = "failed", {"why": f"the import broke: {e}"}, None
        try:
            _move(uid, state, report)
        except Trouble as e:  # it stays importing, and comes back as interrupted
            log(f"phone upload {uid}: couldn't report {state}: {e}")
        if said:
            broadcast({"msgtype": "m.notice", "body": said[0],
                       "format": "org.matrix.custom.html", "formatted_body": said[1]})
    # Gear the app changed on runs imported already (or just now, while
    # they were importing).
    try:
        changes = _call("/v1/uploads").get("regear") or []
    except Trouble as e:
        log(f"phone uploads: {e}")
        return
    if changes:
        regear(changes)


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


def regear(changes):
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
            _gear_reply(u, why)
        else:
            done.append(u)
    if not done:
        return
    _, failed = publish_timed()
    if failed:  # the change is in the database; the next publish shows it
        log(f"phone uploads: publish after gear changes failed: {failed}")
    for u in done:
        _gear_reply(u, None)


def _gear_reply(u, why):
    try:
        _call(f"/v1/uploads/{u['id']}", {"gear": u["seq"], "why": why})
    except Trouble as e:  # listed again next time
        log(f"phone upload {u['id']}: couldn't report its gear: {e}")
