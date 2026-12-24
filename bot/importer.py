"""The importer (dwp #150): takes the import queue's requests
(import_queue.py) and makes runs of them with db/add-run, apart from the
bot, which only asks and then says how it went.

    Importer(workers).run_forever()     the service (bot/dwp-importer)
    do_import(request, gpx)             one request: what both the service
                                        and the bot's fallback run

One rider's requests go one at a time, oldest first; up to `workers`
riders' go at once. Each add-run is its own transaction through quack; one
that loses a write conflict to another rider's is tried again.

The importer never waits for a publish: when its queue empties after
imports, it asks publishd for one (which gathers a burst into one run) and
marks the results with how it went, for whoever's telling the rider.

Only the Python standard library, like db/.
"""

import os
import threading
import time
import xml.etree.ElementTree as ET

import import_queue
import originals
from common import log, run, runs, tail
from importing import add_run_cmd, foil_lookup_failed, import_times, publish_timed, unspecified

CONFLICT_TRIES = 3


def add_run(gpx, foil, board, rider, activity=""):
    """(ok, output) of add-run --no-publish, tried again on a write
    conflict with another import."""
    for i in range(CONFLICT_TRIES):
        ok, out = run(add_run_cmd(gpx, foil, board, rider, publish=False, activity=activity))
        if ok or "onflict" not in out or i == CONFLICT_TRIES - 1:
            return ok, out
        log(f"importer: {rider}: write conflict, trying again: {tail(out, 1)}")
        time.sleep(2 + 3 * i)
    return ok, out


def do_import(req, gpx):
    """Import one request's GPX; its result (see import_queue)."""
    if req["source"] == "app":
        result = import_app(req, gpx)
        if not result["ok"]:
            keep_failed_app(req, gpx, result.get("why"))
        return result
    rider, foil, board = req["rider"], req.get("foil") or "-", req.get("board")
    activity, name = req.get("activity") or "", req.get("name") or "file.gpx"
    notes = []
    before = runs(rider)
    ok, out = add_run(gpx, foil, board, rider, activity)
    parse, db = import_times(out)
    unknown = False
    if not ok and req.get("unknown_foil_ok") and foil == "-" and foil_lookup_failed(out):
        # nothing ridden from that beach yet (a zip): fix the foil later
        ok, out = add_run(gpx, "new unknown", board, rider, activity)
        p, d = import_times(out)
        parse, db, unknown = parse + p, db + d, ok
    dwids = sorted(runs(rider) - before) if ok else []
    dwid = dwids[0] if len(dwids) == 1 else None
    if req["source"] == "lost":
        if ok:
            originals.record([(req["sha"], rider, dwid)])
    elif ok:  # kept for good, with the run it made (dwp #123)
        originals.keep_room_file(gpx, name, rider, dwid, activity, say=notes.append)
    else:  # kept even so; a !retry that works keeps it as imported
        originals.keep_failed(gpx, name, rider, tail(out, 3), activity, say=notes.append)
    question = None if ok else foil_lookup_failed(out)
    return {"ok": ok, "dwids": dwids, "unknown_foil": unknown, "parse": parse, "db": db, "notes": notes,
            "why": None if ok else tail(out, 1), "out": "" if ok else tail(out),
            "foil_question": question.split("Error: ")[-1].strip() if question else None,
            "final": not ok and phone_hopeless(out)}


def phone_hopeless(out):
    """Whether another try can do anything about add-run's failure (see
    phone_uploads.hopeless)."""
    import phone_uploads
    return phone_uploads.hopeless(out)


def keep_failed_app(req, gpx, why):
    """An app upload whose import failed: its GPX kept in the archive anyway
    (dwp #183, Dustin: keep users' data), under "app" by its id with no run
    and why, until an import that works keeps it there again with its run.
    dwp-api drops a GPX only once it imports, but its log isn't the place
    users' data lives."""
    u = req["upload"]
    meta = originals.sidecar(req["rider"], "app", u.get("name"), None)
    meta["error"] = (why or "")[-500:]
    originals.keep(gpx, "app", u["id"], meta)


def import_app(req, gpx):
    """An app upload (phone_uploads.py): merged with the rider's other
    devices' copies of the same run first (dwp #149), recorded in
    app_uploads, and kept in the archive."""
    import phone_uploads
    u = req["upload"]
    rider, foil, board = req["rider"], u.get("foil"), u.get("board")
    with open(gpx, "rb") as f:
        data = f.read()
    try:
        both, note, others, old = phone_uploads.merged(u, data)
    except (OSError, ET.ParseError, RuntimeError) as e:
        return {"ok": False, "why": f"couldn't merge it with the other copies: {e}", "final": False}
    src = gpx
    if note:
        src = gpx + ".merged.gpx"
        with open(src, "wb") as f:
            f.write(both)
        log(f"phone upload {u['id']}: merged with {', '.join(others)}: {note}")
        # the run being replaced keeps its gear when this copy has none
        from common import latest
        prev = latest(rider, old) or {}
        if unspecified(foil) and prev.get("foil"):
            foil = prev["foil"]
        if (board is None or unspecified(board)) and prev.get("board"):
            board = prev["board"]
    before = runs(rider)
    ok, out = add_run(src, foil, board, rider)
    if src != gpx:
        os.unlink(src)
    if not ok:
        why = foil_lookup_failed(out)
        return {"ok": False, "why": why.split("Error: ")[-1].strip() if why else tail(out, 3),
                "final": phone_uploads.hopeless(out)}
    dwids = sorted(runs(rider) - before)
    dwid = dwids[0] if len(dwids) == 1 else None
    phone_uploads.record([(i, rider, dwid) for i in [u["id"]] + others])
    from common import latest
    originals.keep(gpx, "app", u["id"], originals.sidecar(rider, "app", u.get("name"), latest(rider, dwid) if dwid else None))
    parse, db = import_times(out)
    return {"ok": True, "dwids": dwids, "merged": note, "others": others, "parse": parse, "db": db}


class Importer:
    """The service: takes the queue's requests, `workers` riders at a
    time, and publishes when it runs dry."""

    HEARTBEAT = 10

    def __init__(self, workers=2, spool=None, do=do_import, publish=publish_timed, poll=1.0):
        self.workers, self.spool, self.do, self.publish, self.poll = workers, spool, do, publish, poll
        self.busy = set()  # riders importing now
        self.unpublished = []  # ids imported since the last publish
        self.lock = threading.Lock()
        self.stop = threading.Event()

    def step(self):
        """Start what can start: each idle rider's oldest request, up to
        workers at once. The threads started."""
        started = []
        for r in import_queue.pending(self.spool):
            with self.lock:
                if len(self.busy) >= self.workers:
                    break
                if r["rider"] in self.busy:
                    continue
                self.busy.add(r["rider"])
            t = threading.Thread(target=self.one, args=(r,), name=f"import-{r['rider']}", daemon=True)
            t.start()
            started.append(t)
        return started

    def one(self, r):
        try:
            res = import_queue.process(r["id"], self.do, self.spool)
            if res is not None:
                log(f"importer: {r['rider']} {r.get('name') or r['id']} ({r['source']}): "
                    + ("imported " + ", ".join(res.get("dwids") or ["?"]) if res.get("ok") else f"failed: {res.get('why')}"))
                if res.get("ok"):
                    with self.lock:
                        self.unpublished.append(r["id"])
        except Exception as e:  # noqa: BLE001 - one request never stops the service
            log(f"importer: {r['id']}: {e!r}")
        finally:
            with self.lock:
                self.busy.discard(r["rider"])

    def idle(self):
        with self.lock:
            return not self.busy and not import_queue.pending(self.spool)

    def publish_if_idle(self):
        """Publish what's been imported once nothing more is coming."""
        with self.lock:
            ids = self.unpublished if not self.busy else []
        if not ids or not self.idle():
            return
        with self.lock:
            self.unpublished = []
        took, err = self.publish()
        log(f"importer: published after {len(ids)} import(s) in {took:.0f}s" + (f": {err}" if err else ""))
        import_queue.published(ids, err is None, err, self.spool)

    def run_forever(self, find_lost=True):
        back = import_queue.requeue_stale(self.spool)
        if back:
            log(f"importer: {len(back)} interrupted import(s) back in the queue")
        if find_lost:  # room runs the database lost (dwp #123): asked for again
            import_queue.heartbeat(self.spool)
            try:
                originals.find_lost(lambda text: import_queue.notice(text, self.spool))
            except Exception as e:  # noqa: BLE001 - look again next start
                log(f"importer: looking for lost runs failed: {e!r}")
        beat = 0
        while not self.stop.is_set():
            if time.time() - beat > self.HEARTBEAT:
                import_queue.heartbeat(self.spool)
                import_queue.clean(self.spool)
                beat = time.time()
            self.step()
            self.publish_if_idle()
            self.stop.wait(self.poll)
