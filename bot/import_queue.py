"""The import queue (dwp #150): every GPX that becomes a run is asked for
here, and the importer (bot/dwp-importer) imports it, apart from whoever
asked. The bot only asks and then says how it went.

A spool directory on the database's host (DWP_IMPORT_SPOOL, default
~/.cache/dwp-import) holds it, so nothing is lost when either side
restarts, and a GPX stays until its import is done (the upload robustness
rule):

    inbox/<id>.json, <id>.gpx   asked for; the JSON goes in last, so a
                                request is whole once it's there
    work/<id>.json, <id>.gpx    taken: one rename, so one taker
    done/<id>.json              the request with its result, kept a week
    locks/<rider>.lock          one import (or drive-sync, or gear change)
                                at a time per rider
    importer.alive              touched by the running importer

Ids sort in the order they were asked for. One rider's imports run in that
order, so re-imports and merges see the runs before them; different
riders' run side by side (dwp-importer --workers).

A request is {id, rider, source, name, foil, board, activity, ...}: source
"room" (a file sent to the room, or one of a zip with batch true), "app"
(an upload from the apps, with upload: {id, name, foil, board}) or "lost"
(a room file the database lost, from the archive). The result adds
{ok, dwids, why, foil_question, unknown_foil, parse, db, finished} and,
once the publish after it is done, published: {ok, error}.

When no importer is running (no importer.alive for ALIVE seconds), wait()
imports the request itself with the same code, so imports still work
without the service.

Only the Python standard library, like db/.
"""

import fcntl
import json
import os
import shutil
import time
import uuid
from contextlib import contextmanager

SPOOL = os.environ.get("DWP_IMPORT_SPOOL") or os.path.expanduser("~/.cache/dwp-import")
ALIVE = 30  # seconds without a heartbeat before the importer counts as gone
KEEP_DONE = 7 * 86400


def _dir(spool, name):
    d = os.path.join(spool or SPOOL, name)
    os.makedirs(d, exist_ok=True)
    return d


def _write_json(path, obj):
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f)
    os.replace(tmp, path)


def _read_json(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def new_id():
    """Sorts in the order asked for."""
    return f"{time.time_ns():020d}-{uuid.uuid4().hex[:8]}"


def submit(gpx, rider, source, spool=None, **req):
    """Ask for gpx (a path, copied) to be imported as rider's run; the id."""
    rid = new_id()
    inbox = _dir(spool, "inbox")
    tmp = os.path.join(inbox, f"{rid}.gpx.tmp")
    shutil.copyfile(gpx, tmp)
    os.replace(tmp, os.path.join(inbox, f"{rid}.gpx"))
    _write_json(os.path.join(inbox, f"{rid}.json"),
                {"id": rid, "rider": rider, "source": source, "asked": time.time(), **req})
    return rid


def pending(spool=None):
    """The requests in the inbox, oldest first: [request]."""
    inbox = _dir(spool, "inbox")
    out = []
    for n in sorted(os.listdir(inbox)):
        if n.endswith(".json"):
            r = _read_json(os.path.join(inbox, n))
            if r:
                out.append(r)
    return out


def take(rid, spool=None):
    """Move a request from the inbox to work; (request, gpx path), or None
    when someone else took it first."""
    inbox, work = _dir(spool, "inbox"), _dir(spool, "work")
    try:
        os.rename(os.path.join(inbox, f"{rid}.json"), os.path.join(work, f"{rid}.json"))
    except FileNotFoundError:
        return None
    gpx = os.path.join(work, f"{rid}.gpx")
    os.rename(os.path.join(inbox, f"{rid}.gpx"), gpx)
    req = _read_json(os.path.join(work, f"{rid}.json"))
    req["taker"] = os.getpid()
    _write_json(os.path.join(work, f"{rid}.json"), req)
    return req, gpx


def requeue_stale(spool=None):
    """Put back in the inbox what a taker that's gone (a crash, a restart)
    left in work; the ids put back."""
    work, inbox = _dir(spool, "work"), _dir(spool, "inbox")
    back = []
    for n in sorted(os.listdir(work)):
        if not n.endswith(".json"):
            continue
        rid = n[:-5]
        req = _read_json(os.path.join(work, n)) or {}
        pid = req.get("taker")
        if pid:
            try:
                os.kill(pid, 0)
                continue  # still at it
            except ProcessLookupError:
                pass
            except PermissionError:
                continue
        req.pop("taker", None)
        if os.path.exists(os.path.join(work, f"{rid}.gpx")):
            os.rename(os.path.join(work, f"{rid}.gpx"), os.path.join(inbox, f"{rid}.gpx"))
        _write_json(os.path.join(inbox, n), req)
        os.unlink(os.path.join(work, n))
        back.append(rid)
    return back


def finish(rid, req, res, spool=None):
    """Record a request's result and let its GPX go."""
    _write_json(os.path.join(_dir(spool, "done"), f"{rid}.json"),
                {**{k: v for k, v in req.items() if k != "taker"}, **res, "finished": time.time()})
    work = _dir(spool, "work")
    for ext in (".json", ".gpx"):
        try:
            os.unlink(os.path.join(work, rid + ext))
        except FileNotFoundError:
            pass


def published(rids, ok, error=None, spool=None):
    """Mark the results of rids with how the publish after them went."""
    done = _dir(spool, "done")
    for rid in rids:
        path = os.path.join(done, f"{rid}.json")
        r = _read_json(path)
        if r is not None:
            r["published"] = {"ok": ok, "error": error}
            _write_json(path, r)


def result(rid, spool=None):
    """A request's result, or None while it waits or runs."""
    return _read_json(os.path.join(_dir(spool, "done"), f"{rid}.json"))


def queued(rid, spool=None):
    """Whether rid is still in the inbox (nobody's taken it)."""
    return os.path.exists(os.path.join(_dir(spool, "inbox"), f"{rid}.json"))


def heartbeat(spool=None):
    spool = spool or SPOOL
    path = os.path.join(spool, "importer.alive")
    os.makedirs(spool, exist_ok=True)
    with open(path, "a"):
        os.utime(path)


def importer_alive(spool=None):
    try:
        return time.time() - os.path.getmtime(os.path.join(spool or SPOOL, "importer.alive")) < ALIVE
    except OSError:
        return False


@contextmanager
def rider_lock(rider, spool=None):
    """One import, drive-sync or gear change at a time for rider, across
    processes (the importer, the bot)."""
    with open(os.path.join(_dir(spool, "locks"), f"{rider}.lock"), "a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(f, fcntl.LOCK_UN)


def process(rid, do_import, spool=None):
    """Take rid and import it with do_import(request, gpx path) -> result
    dict, under the rider's lock; the result, or None if another taker got
    it first. An exception is a failed result, not a lost request."""
    got = take(rid, spool)
    if not got:
        return None
    req, gpx = got
    try:
        with rider_lock(req["rider"], spool):
            res = do_import(req, gpx)
    except Exception as e:  # noqa: BLE001 - said in the result
        res = {"ok": False, "why": f"the import broke: {e!r}"}
    finish(rid, req, res, spool)
    return result(rid, spool)


def wait(rid, do_import=None, spool=None, timeout=None, poll=0.5, publish=None):
    """The result of rid once it's imported (None after timeout seconds).
    With no importer running, imports it here with do_import, then
    publishes with publish() -> (ok, error) and marks it."""
    end = None if timeout is None else time.time() + timeout
    while True:
        r = result(rid, spool)
        if r is not None:
            return r
        if do_import and queued(rid, spool) and not importer_alive(spool):
            r = process(rid, do_import, spool)
            if r is not None:
                if r.get("ok") and publish:
                    ok, err = publish()
                    published([rid], ok, err, spool)
                    r = result(rid, spool)
                return r
        if end is not None and time.time() >= end:
            return None
        time.sleep(poll)


def wait_published(rid, spool=None, timeout=900, poll=1):
    """{ok, error} once the publish after rid is done; None after timeout."""
    end = time.time() + timeout
    while time.time() < end:
        r = result(rid, spool) or {}
        if r.get("published"):
            return r["published"]
        time.sleep(poll)
    return None


def clean(spool=None, keep=KEEP_DONE):
    """Forget results older than keep seconds."""
    done = _dir(spool, "done")
    cutoff = time.time() - keep
    for n in os.listdir(done):
        p = os.path.join(done, n)
        try:
            if os.path.getmtime(p) < cutoff:
                os.unlink(p)
        except OSError:
            pass


def notice(text, spool=None):
    """Something the importer has to say to people (a lost run brought
    back); the bot posts it to its first room (take_notices)."""
    _write_json(os.path.join(_dir(spool, "notices"), f"{new_id()}.json"), {"text": text})


def take_notices(spool=None):
    """The notices waiting, oldest first, each taken once."""
    d = _dir(spool, "notices")
    out = []
    for n in sorted(os.listdir(d)):
        if n.endswith(".json"):
            r = _read_json(os.path.join(d, n))
            try:
                os.unlink(os.path.join(d, n))
            except FileNotFoundError:
                continue  # someone else took it
            if r and r.get("text"):
                out.append(r["text"])
    return out
