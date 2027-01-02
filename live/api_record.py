"""Hand a record to dwp-api for the dwp database (dwp #182, #184).

The conditions services on aws1 (live/rating, live/surf-alerts,
live/swell-forecast) each keep what they made: a rating round, a change of
the surf alerts, a swell forecast. dwp-api's POST /backend/records stores
it, and the sync copies it into the dwp database.

A record waits in a spool file (one JSON line each) until dwp-api has acked
it, so a restart of dwp-api, or of the service, loses nothing (the upload
rule, 2026-12-15). Sending never blocks or fails the service: whatever
can't go now goes with the next one.

    keeper = Keeper.from_env("rating")   # DWP_RECORDS_API unset: keep nothing
    keeper.keep("rating", stamp, body)

DWP_RECORDS_API is dwp-api's /backend listener (http://127.0.0.1:8485 on
aws1), DWP_RECORDS_TOKEN_FILE its bearer token, DWP_RECORDS_SPOOL the spool
(default ~/.local/state/dwp-<name>/records.jsonl).

Only the standard library.
"""

import json
import os
import sys
import urllib.request

BATCH = 50
BATCH_BYTES = 768 * 1024  # dwp-api takes a body of up to 1 MiB; a swell record is ~150 KB


def log(msg):
    print(msg, file=sys.stderr, flush=True)


class Keeper:
    def __init__(self, api, token_file, spool):
        self.api = (api or "").rstrip("/")
        self.token_file = token_file
        self.spool = spool

    @classmethod
    def from_env(cls, name):
        state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
        return cls(os.environ.get("DWP_RECORDS_API"), os.environ.get("DWP_RECORDS_TOKEN_FILE"),
                   os.environ.get("DWP_RECORDS_SPOOL") or os.path.join(state, f"dwp-{name}", "records.jsonl"))

    def keep(self, kind, stamp, body):
        """Spool one record and send what's waiting. Never raises."""
        if not self.api:
            return
        try:
            os.makedirs(os.path.dirname(self.spool) or ".", exist_ok=True)
            with open(self.spool, "a") as f:
                f.write(json.dumps({"kind": kind, "stamp": stamp, "body": body}, ensure_ascii=False, default=str) + "\n")
                f.flush()
                os.fsync(f.fileno())
        except (OSError, TypeError, ValueError) as e:
            log(f"records: couldn't spool {kind} {stamp}: {e!r}")
        self.send()

    def waiting(self):
        try:
            with open(self.spool) as f:
                return [json.loads(line) for line in f if line.strip()]
        except FileNotFoundError:
            return []
        except (OSError, ValueError) as e:
            log(f"records: couldn't read {self.spool}: {e!r}")
            return []

    def send(self):
        """Send the spool a batch at a time; drop each batch once acked."""
        try:
            token = open(self.token_file).read().strip() if self.token_file else ""
        except OSError as e:
            log(f"records: no token: {e!r}")
            return
        records = self.waiting()
        sent = 0
        while sent < len(records):
            batch, size = [], 0
            for r in records[sent:sent + BATCH]:
                n = len(json.dumps(r, ensure_ascii=False).encode())
                if batch and size + n > BATCH_BYTES:
                    break
                batch.append(r)
                size += n
            req = urllib.request.Request(
                f"{self.api}/backend/records", method="POST",
                data=json.dumps({"records": batch}, ensure_ascii=False).encode(),
                headers={"Content-Type": "application/json", "Authorization": f"Bearer {token}"})
            try:
                with urllib.request.urlopen(req, timeout=10) as r:
                    json.load(r)
            except (OSError, ValueError) as e:
                log(f"records: dwp-api didn't take {len(records) - sent} waiting: {e!r}")
                break
            sent += len(batch)
        if sent:
            self.rewrite(records[sent:])

    def rewrite(self, left):
        tmp = self.spool + ".tmp"
        try:
            with open(tmp, "w") as f:
                for r in left:
                    f.write(json.dumps(r, ensure_ascii=False) + "\n")
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp, self.spool)
        except OSError as e:
            log(f"records: couldn't rewrite {self.spool}: {e!r}")
