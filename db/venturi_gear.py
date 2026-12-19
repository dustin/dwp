"""mitmproxy add-on: fetch each Venturi session's details (sport, gear,
rating) with the phone app's own login, for the dwp Venturi import.

    mitmweb -s venturi_gear.py --set ids=venturi-ids.csv --set out=venturi-activities.jsonl

ids is a file with one Venturi session id per line (a header line is
skipped). Point the iPhone at the proxy and open Venturi: once the app
makes any API call, the add-on copies its Authorization and App Check
headers and asks activities.get for every id not already in out, one a
second. The headers last about an hour; if calls start failing, poke the
app again (pull to refresh) and it picks up fresh ones. Ids already in out
are never fetched again, so it can be stopped and restarted.
"""

import base64
import json
import os
import threading
import time
import urllib.error
import urllib.request

from mitmproxy import ctx, http

API = "https://us-central1-foilpro.cloudfunctions.net/api"
KEEP = ("authorization", "x-firebase-appcheck", "user-agent", "firebase-instance-id-token")


def uid_of(bearer):
    """The Firebase uid in the ID token (not verified: the server does)."""
    try:
        payload = bearer.split()[-1].split(".")[1]
        payload += "=" * (-len(payload) % 4)
        return json.loads(base64.urlsafe_b64decode(payload))["user_id"]
    except Exception:  # noqa: BLE001
        return None


class VenturiGear:
    def __init__(self):
        self.headers = None
        self.version = "2026-11-26"
        self.lock = threading.Lock()
        self.worker = None

    def load(self, loader):
        loader.add_option("ids", str, "venturi-ids.csv", "file of Venturi session ids")
        loader.add_option("out", str, "venturi-activities.jsonl", "where the details go")

    def request(self, flow: http.HTTPFlow):
        if not flow.request.pretty_url.startswith(API) or "authorization" not in flow.request.headers:
            return
        try:
            self.version = json.loads(flow.request.get_text())["data"].get("v", self.version)
        except Exception:  # noqa: BLE001
            pass
        with self.lock:
            self.headers = {k: flow.request.headers[k] for k in KEEP if k in flow.request.headers}
            self.headers["content-type"] = "application/json"
        if self.worker is None:
            ctx.log.info("venturi_gear: got the app's headers, fetching")
            self.worker = threading.Thread(target=self.run, daemon=True)
            self.worker.start()

    def call(self, endpoint, params):
        with self.lock:
            headers = dict(self.headers)
        body = json.dumps({"data": {"v": self.version, "endpoint": endpoint, "params": params}}).encode()
        req = urllib.request.Request(API, data=body, headers=headers, method="POST")
        with urllib.request.urlopen(req, timeout=30) as r:
            return json.load(r)

    def run(self):
        with open(ctx.options.ids) as f:
            ids = [l.strip().strip('"') for l in f if l.strip()]
        ids = [i for i in ids if len(i) == 36]  # drops a header line
        done = set()
        if os.path.exists(ctx.options.out):
            with open(ctx.options.out) as f:
                done = {json.loads(l)["id"] for l in f if l.strip()}
        todo = [i for i in ids if i not in done]
        ctx.log.info(f"venturi_gear: {len(done)} already fetched, {len(todo)} to go")
        owner = uid_of(self.headers.get("authorization", ""))
        failures = 0
        for n, sid in enumerate(todo, 1):
            waits = 0
            while True:
                try:
                    res = self.call("activities.get", {"ownerId": owner, "activityId": f"apple_{sid}",
                                                       "sourceHint": "apple"})
                    rec = {"id": sid, "activity": (res.get("result") or {}).get("activity")}
                    break
                except urllib.error.HTTPError as e:
                    msg = e.read()[:200]
                    if e.code in (401, 403) and waits < 10:
                        waits += 1
                        ctx.log.warn(f"venturi_gear: {e.code}, waiting for fresh headers (poke the app)")
                        time.sleep(30)
                        continue
                    rec = {"id": sid, "error": f"{e.code} {msg!r}"}
                    break
                except Exception as e:  # noqa: BLE001
                    failures += 1
                    if failures > 20:
                        ctx.log.error("venturi_gear: too many failures, stopping")
                        return
                    time.sleep(5)
            with open(ctx.options.out, "a") as f:
                f.write(json.dumps(rec) + "\n")
            a = rec.get("activity") or {}
            gear = ", ".join(f"{g.get('manufacturer', '')} {g.get('productName', '')} {g.get('sailSize', '')}".strip()
                             for g in a.get("attachedGear") or [])
            ctx.log.info(f"venturi_gear: [{n}/{len(todo)}] {sid} {a.get('activitySport')} {gear or rec.get('error', '')}")
            time.sleep(1)
        ctx.log.info("venturi_gear: done")


addons = [VenturiGear()]
