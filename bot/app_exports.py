"""Data exports (dwp #42): db/export builds a rider's zip, which goes to
copyparty's /export on bee2 (gone after LIFETIME), and the link comes back.
!export in the rooms uses build(); the apps' You page asks dwp-api
(live/app_exports.py), and process() takes those every half minute or so,
like phone_uploads.py, and reports each link back for the app.

Needs --export-upload and --export-link (where to PUT, and the public
address of the same place); the app's exports also need DWP_API_TOKEN_FILE.
"""

import http.client
import os
import secrets
import shutil
import tempfile
import time
import urllib.parse
from datetime import datetime

from app_people import Trouble, _call
from common import DB_DIR, HST, last_line, log, run

LIFETIME = 7 * 86400  # copyparty's lifetime flag on /export (nixos-configs hosts/bee2)


def put(url, path):
    """PUT a file. A server that refuses mid-upload (copyparty's 401/403)
    hangs up on the body; read its answer anyway so the error says why."""
    u = urllib.parse.urlsplit(url)
    conn = (http.client.HTTPSConnection if u.scheme == "https" else http.client.HTTPConnection)(
        u.netloc, timeout=600)
    try:
        with open(path, "rb") as fh:
            try:
                conn.request("PUT", u.path, body=fh, headers={"Content-Length": str(os.path.getsize(path))})
            except (BrokenPipeError, ConnectionResetError):
                pass  # the answer, if any, says why
        r = conn.getresponse()
        text = r.read(500).decode("utf-8", "replace").strip()
        if r.status >= 300:
            raise RuntimeError(f"upload refused: HTTP {r.status} {r.reason}: {text.splitlines()[0] if text else ''}")
    finally:
        conn.close()


def build(rider, upload, link, tmp_dir=None):
    """Export rider and upload it: {url, expires, runs, size, made} (made:
    db/export's "N runs, N GPX files, N MB"). Raises RuntimeError."""
    tmp = tempfile.mkdtemp(prefix="dwp-export-", dir=tmp_dir)
    try:
        name = f"{rider}-{datetime.now(HST):%Y-%m-%d}-{secrets.token_urlsafe(9)}.zip"
        path = os.path.join(tmp, name)
        ok, out = run([os.path.join(DB_DIR, "export"), rider, "--out", path])
        if not ok:
            raise RuntimeError(last_line(out).removeprefix("export: "))
        put(upload.rstrip("/") + "/" + name, path)
        made = last_line(out).removeprefix("export: ").split(": ", 1)[-1]
        try:
            runs = int(made.split(" runs")[0])
        except ValueError:
            runs = None
        return {"url": link.rstrip("/") + "/" + name, "expires": time.time() + LIFETIME,
                "runs": runs, "size": os.path.getsize(path), "made": made}
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def process(upload, link, tmp_dir=None):
    """Build every export the apps are waiting for."""
    try:
        waiting = _call("/v1/exports")["exports"]
    except Trouble as e:
        log(f"app exports: {e}")
        return
    for x in waiting:
        eid = x["id"]
        try:
            if x["state"] == "building":  # taken long ago and never finished
                _call(f"/v1/exports/{eid}", {"state": "failed", "why": "It was interrupted. Try again."})
                continue
            _call(f"/v1/exports/{eid}", {"state": "building"})
        except Trouble as e:
            log(f"app export {eid}: {e}")
            continue
        log(f"app export {eid}: {x['rider']}")
        try:
            r = build(x["rider"], upload, link, tmp_dir)
            report = {"state": "done", **{k: r[k] for k in ("url", "expires", "runs", "size")}}
        except Exception as e:  # the app hears about it rather than waiting forever
            log(f"app export {eid} failed: {e!r}")
            report = {"state": "failed", "why": f"The export didn't work: {e}"}
        try:
            _call(f"/v1/exports/{eid}", report)
        except Trouble as e:  # it stays building, and comes back as interrupted
            log(f"app export {eid}: couldn't report: {e}")
