"""GPX files shared to the phone app, imported the way a GPX sent to the
room is (importing.py): the app sends the file with its foil and board to
dwp-api (live/app_uploads.py), and every half minute or so the bot takes
what's waiting, runs add-run, publishes, writes the report back for the
app, and tells the rooms with "runs" on, like a synced run.

Needs DWP_API_TOKEN_FILE, like app_people.py.
"""

import os
import tempfile
import urllib.error
import urllib.request

from app_people import API, Trouble, _call
from common import achievements, escape, latest, log, run, runs, summary, tail
from importing import SYNC_LOCK, add_run_cmd, foil_lookup_failed, publish_timed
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
    if board:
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
            _move(uid, "importing")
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
