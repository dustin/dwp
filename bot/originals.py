"""Every GPX file the bot imports, kept as it came, for good (dwp #123,
Dustin: keep users' data to the best of our abilities).

The bot copies each file it imports -- sent to the room, in a zip, or an
app upload fetched from dwp-api -- to a private S3 archive
(DWP_ORIGINALS, e.g. s3:backup.west.spy.net/dwp-originals), with a
sidecar saying whose it is and the run it made:

    <archive>/<source>/<rider>/<key>.gpx
    <archive>/<source>/<rider>/<key>.json   {rider, source, name, foil, board, activity, run, imported}

source is "app" (key: the upload's id), "matrix" (key: the file's
sha256), or "failed" (key: the sha256 of a room file whose import failed,
sidecar "error" saying why; never imported again on its own). Copying never fails an import: a copy that can't be made is
logged and said once in the room.

The dwp database can lose a run after its import (moving between pitrick
and the standby, or an older copy taking over). App uploads come back from
dwp-api (phone_uploads.find_lost); room imports come back from here: each
is recorded in the database's matrix_imports, and when the bot starts it
imports again every archived room file with no record and no run
(find_lost). A run deleted, split or replaced since keeps its record, so it
isn't brought back. A file archived before the table's first record (the
bot ran before migrate-matrix-imports.sql, so it couldn't record) is only
recorded: whether its run went on purpose can't be told.

Only the standard library and rclone (RCLONE_CONFIG has the archive's remote).
"""

import hashlib
import json
import os
import subprocess
import tempfile
from datetime import datetime, timezone

from common import DWP_DB_DIR, latest, log, query, run, runs, sql_str, tail


def archive():
    """The archive's rclone path, or None when there's none."""
    return (os.environ.get("DWP_ORIGINALS") or "").rstrip("/") or None


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def _rclone(*args, data=None):
    r = subprocess.run(["rclone", *args], input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    return r.returncode == 0, r.stdout, r.stderr.decode("utf-8", "replace")


def sidecar(rider, source, name, run_row, activity=""):
    """What the archive says of a file: whose, and what it became (the run's
    own foil and board, so an import again needs no caption)."""
    return {"rider": rider, "source": source, "name": name,
            "foil": (run_row or {}).get("foil"), "board": (run_row or {}).get("board"),
            "activity": (run_row or {}).get("activity") or activity or "",
            "run": (run_row or {}).get("id"),
            "imported": datetime.now(timezone.utc).isoformat(timespec="seconds")}


def keep(path, source, key, meta, say=None):
    """Copy the file at path to the archive with its sidecar. True when it's
    there (or there's no archive to keep it in)."""
    where = archive()
    if not where:
        return True
    base = f"{where}/{source}/{meta['rider']}/{key}"
    ok, _, err = _rclone("copyto", path, base + ".gpx")
    if ok:
        ok, _, err = _rclone("rcat", base + ".json", data=json.dumps(meta).encode())
    if not ok:
        log(f"originals: couldn't keep {source} {key}: {tail(err, 3)}")
        if say:
            say(f"⚠️ Couldn't keep a copy of {meta['rider']}'s {meta.get('name') or 'GPX'} "
                f"in the archive: {tail(err, 1)}")
    return ok


def record_sql(rows):
    """SQL recording room imports in matrix_imports: rows of (sha256, rider, dwid or None)."""
    vals = ", ".join(f"({sql_str(s)}, {sql_str(r)}, {sql_str(d) + '::uuid' if d else 'null'}, now())"
                     for s, r, d in rows)
    return f"insert or ignore into matrix_imports(sha256, rider, dwid, imported_at) values {vals};"


def record(rows):
    """Note in the database that these room files imported. A failure is
    only logged: at worst the run is imported again."""
    if not rows:
        return True
    ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c", f"use dwp; {record_sql(rows)}"],
                  cwd=DWP_DB_DIR)
    if not ok:
        log(f"originals: couldn't record {len(rows)} room import(s): {tail(out, 3)}")
    return ok


def keep_room_file(path, name, rider, dwid, activity="", say=None):
    """A file from the room, imported as run dwid (None: couldn't tell):
    recorded, and kept."""
    digest = sha256(path)
    row = latest(rider, dwid) if dwid else None
    record([(digest, rider, dwid)])
    keep(path, "matrix", digest, sidecar(rider, "matrix", name, row, activity), say)


def keep_failed(path, name, rider, why, activity="", say=None):
    """A file from the room whose import failed: kept anyway (Dustin: keep
    users' data), under "failed", with why. Not recorded, and never imported
    again on its own; a later !retry that works keeps it under "matrix"."""
    meta = sidecar(rider, "failed", name, None, activity)
    meta["error"] = (why or "")[-500:]
    keep(path, "failed", sha256(path), meta, say)


def archived(source):
    """{(rider, key)} of the archive's files for source."""
    ok, out, err = _rclone("lsjson", "-R", "--files-only", "--include", "*.json", f"{archive()}/{source}/")
    if not ok:
        raise RuntimeError(f"can't list the archive: {tail(err, 3)}")
    found = set()
    for o in json.loads(out or b"[]"):
        rider, _, file = o["Path"].partition("/")
        if file.endswith(".json") and "/" not in file:
            found.add((rider, file[:-5]))
    return found


def imported_at(meta):
    """The sidecar's import time, epoch seconds, or None."""
    try:
        return datetime.fromisoformat(meta["imported"]).timestamp()
    except (KeyError, TypeError, ValueError):
        return None


def lost(files, recorded, present, metas, since=None):
    """Of the archived room files [(rider, sha)] with no record: those whose
    run is in the database (or unknown) to record, and those to import
    again. metas: sha -> sidecar. since: the first record's time (epoch
    seconds), None for none; a file archived before it, or with no record
    at all yet, was imported while there was nowhere to record it, so it's
    recorded, not imported again."""
    to_record, again = [], []
    for rider, s in files:
        if s in recorded:
            continue
        m = metas.get(s) or {}
        t = imported_at(m)
        if since is None or t is None or t < since or m.get("run") is None or m["run"] in present:
            to_record.append((s, rider, m.get("run")))
        else:
            again.append((rider, s, m))
    return to_record, again


def find_lost(add_run_cmd, publish, lock, say=None):
    """Once, as the bot starts: import again the room files the database
    lost. Only with a database we can write to (a read-only one is the
    standby's, and behind), and nothing on any doubt."""
    if not archive():
        return
    try:
        ok, out = run(["duckdb", "-bail", "--init", "quack-init.sql", "-c",
                       "use dwp; delete from matrix_imports where false;"], cwd=DWP_DB_DIR)
        if not ok:
            log("originals: not looking for lost room runs: the database isn't writable, or has no "
                f"matrix_imports (db/migrate-matrix-imports.sql): {tail(out, 3)}")
            return
        files = sorted(archived("matrix"))
        if not files:
            return
        shas = ", ".join(sql_str(s) for _, s in files)
        recorded = {r["sha256"] for r in query(f"select sha256 from matrix_imports where sha256 in ({shas})",
                                               check=True)}
        metas = {}
        for rider, s in files:
            if s not in recorded:
                ok, body, err = _rclone("cat", f"{archive()}/matrix/{rider}/{s}.json")
                if not ok:
                    raise RuntimeError(f"can't read {s}.json: {tail(err, 1)}")
                metas[s] = json.loads(body)
        since = (query("select epoch(min(imported_at)) as t from matrix_imports", check=True)
                 or [{}])[0].get("t")
        ids = [m["run"] for m in metas.values() if m.get("run")]
        present = {r["id"] for r in query(
            "select id::varchar as id from dwlist where id::varchar in ("
            + ", ".join(sql_str(d) for d in ids) + ")", check=True)} if ids else set()
    except Exception as e:
        log(f"originals: couldn't look for lost room runs: {e!r}")
        return
    to_record, again = lost(files, recorded, present, metas, since)
    record(to_record)
    if not again:
        return
    back, failed = [], []
    with tempfile.TemporaryDirectory(prefix="dwp-originals-") as tmp, lock:
        for rider, s, m in again:
            path = os.path.join(tmp, f"{s}.gpx")
            ok, _, err = _rclone("copyto", f"{archive()}/matrix/{rider}/{s}.gpx", path)
            if ok:
                before = runs(rider)
                ok, err = run(add_run_cmd(path, m.get("foil") or "unspecified", m.get("board") or "unspecified",
                                          rider, publish=False, activity=m.get("activity") or ""))
                new = runs(rider) - before if ok else set()
            if not ok:
                failed.append((rider, m.get("name") or s, tail(err, 1)))
                continue
            dwid = new.pop() if len(new) == 1 else None
            record([(s, rider, dwid)])
            back.append((rider, m.get("name") or s))
    if back:
        publish()
    log(f"originals: imported again {len(back)} room file(s) the database lost, {len(failed)} failed")
    if say and (back or failed):
        say("💾 The database lost " + (f"{len(again)} runs" if len(again) > 1 else "a run")
            + " sent to the room; imported again from the archive: "
            + (", ".join(f"{r.title()} {n}" for r, n in back) or "none")
            + "".join(f"\n❌ {r.title()} {n}: {why}" for r, n, why in failed))
