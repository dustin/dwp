"""Tests for run_events.py and dwp-api:  python3 -m unittest live/test_run_events.py"""

import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request
from datetime import datetime, timedelta, timezone

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_events as rv  # noqa: E402

NOW = datetime(2026, 12, 1, 18, 0, tzinfo=timezone.utc)  # 08:00 HST


class Device:
    def __init__(self):
        self.priv = Ed25519PrivateKey.generate()
        self.key = base64.b64encode(self.priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)).decode()
        self.seq = 0

    def ev(self, cmd, run, **kw):
        self.seq += 1
        return {"seq": self.seq, "ts": (NOW - timedelta(minutes=1)).isoformat(), "cmd": cmd, "run": run, **kw}

    def batch(self, *events):
        body = json.dumps({"key": self.key, "events": list(events)}).encode()
        return body, base64.b64encode(self.priv.sign(body)).decode()


class EventsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = rv.connect(os.path.join(self.dir.name, "events.sqlite"))

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def test_going_then_moved_and_rated(self):
        a, b = Device(), Device()
        run = "2026-12-01/maliko/10"
        self.assertEqual(rv.accept(self.db, *a.batch(a.ev("going", run, at="10:30")), now=NOW), {"acked": 1})
        rv.accept(self.db, *b.batch(b.ev("going", run, at="10:30")), now=NOW)
        rv.accept(self.db, *a.batch(a.ev("going", run, at="11:00"), a.ev("went", run),
                                    a.ev("rate", run, score=8)), now=NOW)
        c = rv.counts(rv.current(self.db, "2026-12-01/%"), "maliko")["runs"]
        self.assertEqual(len(c), 1)
        self.assertEqual(c[0]["going"], [{"at": "10:30", "n": 1}, {"at": "11:00", "n": 1}])
        self.assertEqual((c[0]["went"], c[0]["rated"]), (1, {"n": 1, "avg": 8.0}))
        self.assertEqual(rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei"), {"runs": []})

    def test_resend_and_out_of_order(self):
        a = Device()
        run = "2026-12-01/kihei/13"
        e1, e2 = a.ev("going", run, at="13:00"), a.ev("not-going", run)
        rv.accept(self.db, *a.batch(e2), now=NOW)  # the later one arrives first
        self.assertEqual(rv.accept(self.db, *a.batch(e1, e2), now=NOW), {"acked": 2})  # and both again
        self.assertEqual(self.db.execute("SELECT count(*) FROM events").fetchone()[0], 2)
        c = rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei")["runs"]
        self.assertEqual(c[0]["going"], [])

    def test_didnt_go(self):
        a = Device()
        run = "2026-12-01/kihei/13"
        rv.accept(self.db, *a.batch(a.ev("going", run, at="13:00"), a.ev("didnt-go", run)), now=NOW)
        c = rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei")["runs"][0]
        self.assertEqual((c["going"], c["didntGo"], c["went"]), ([{"at": "13:00", "n": 1}], 1, 0))

    def test_refusals(self):
        a, b = Device(), Device()
        run = "2026-12-01/maliko/10"
        body, _ = a.batch(a.ev("going", run, at="10:30"))
        _, other = b.batch(b.ev("going", run, at="10:30"))
        with self.assertRaisesRegex(rv.Refused, "signature"):
            rv.accept(self.db, body, other, now=NOW)
        for bad in [a.ev("going", run), a.ev("going", run, at="25:00"), a.ev("rate", run, score=11),
                    a.ev("went", "2026-12-01/hookipa/10"), a.ev("jump", run),
                    {**a.ev("went", run), "ts": (NOW - timedelta(days=3)).isoformat()}]:
            with self.assertRaises(rv.Refused):
                rv.accept(self.db, *a.batch(bad), now=NOW)
        self.assertEqual(self.db.execute("SELECT count(*) FROM events").fetchone()[0], 0)

    def test_after(self):
        a = Device()
        rv.accept(self.db, *a.batch(*[a.ev("went", f"2026-12-01/kihei/{h:02}") for h in range(8, 12)]), now=NOW)
        self.assertEqual([e["id"] for e in rv.after(self.db, 2)], [3, 4])

    def test_hidden(self):
        a, b = Device(), Device()
        rv.accept(self.db, *a.batch(a.ev("going", "2026-12-01/kihei/10", at="10:30")), now=NOW)
        rv.accept(self.db, *b.batch(b.ev("going", "2026-12-01/kihei/10", at="10:30")), now=NOW)
        pb = rv.find_person(self.db, rv.person_of(b.key)[0][:6])
        rv.set_hidden(self.db, pb, True, "app review", now=NOW)
        public = rv.counts(rv.current(self.db, "2026-12-01/%", public=True), "kihei")["runs"]
        self.assertEqual(public[0]["going"], [{"at": "10:30", "n": 1}])
        everyone = rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei")["runs"]
        self.assertEqual(everyone[0]["going"], [{"at": "10:30", "n": 2}])
        listed = {p["person"]: p for p in rv.people(self.db, "2026-11-30")}
        self.assertEqual((listed[pb]["hidden"], listed[pb]["note"]), (1, "app review"))
        rv.set_hidden(self.db, pb, False, now=NOW)  # keeps the note
        listed = {p["person"]: p for p in rv.people(self.db, "2026-11-30")}
        self.assertEqual((listed[pb]["hidden"], listed[pb]["note"]), (0, "app review"))
        self.assertEqual(len(rv.current(self.db, "2026-12-01/%", public=True)), 2)
        with self.assertRaises(rv.Refused):
            rv.find_person(self.db, "")  # too short

    def test_public_without_people_table(self):
        path = os.path.join(self.dir.name, "old.sqlite")
        old = rv.sqlite3.connect(path)
        old.executescript(rv.SCHEMA.split("CREATE TABLE IF NOT EXISTS people")[0])
        old.close()
        ro = rv.connect(path, readonly=True)
        self.assertEqual(rv.current(ro, "2026-12-01/%", public=True), [])
        ro.close()


class ServerTest(unittest.TestCase):
    def test_http(self):
        with tempfile.TemporaryDirectory() as d:
            tok = os.path.join(d, "token")
            open(tok, "w").write("sekrit\n")
            port = 18000 + os.getpid() % 1000
            p = subprocess.Popen([sys.executable, os.path.join(os.path.dirname(__file__), "dwp-api"),
                                  "--db", os.path.join(d, "e.sqlite"), "--listen", f"127.0.0.1:{port}",
                                  "--token-file", tok, "--reads-listen", f"127.0.0.1:{port + 1}"],
                                 stderr=subprocess.DEVNULL)
            try:
                base = f"http://127.0.0.1:{port}/v1"
                for _ in range(50):
                    try:
                        urllib.request.urlopen(base + "/health")
                        break
                    except OSError:
                        time.sleep(0.1)
                a = Device()
                ev = {**a.ev("going", "2026-12-01/maliko/10", at="10:30"),
                      "ts": datetime.now(timezone.utc).isoformat()}
                body, sig = a.batch(ev)
                req = urllib.request.Request(base + "/events", body, {"X-Signature": sig}, method="POST")
                self.assertEqual(json.load(urllib.request.urlopen(req)), {"acked": 1})
                bad = urllib.request.Request(base + "/events?after=0")
                with self.assertRaises(urllib.error.HTTPError) as e:
                    urllib.request.urlopen(bad)
                self.assertEqual(e.exception.code, 401)
                ok = urllib.request.Request(base + "/events?after=0", headers={"Authorization": "Bearer sekrit"})
                self.assertEqual(len(json.load(urllib.request.urlopen(ok))["events"]), 1)
                reads = f"http://127.0.0.1:{port + 1}/v1"
                self.assertEqual(len(json.load(urllib.request.urlopen(reads + "/events?after=0"))["events"]), 1)
                with self.assertRaises(urllib.error.HTTPError) as e:
                    urllib.request.urlopen(urllib.request.Request(reads + "/events", body, {"X-Signature": sig},
                                                                  method="POST"))
                self.assertEqual(e.exception.code, 405)
            finally:
                p.terminate()
                p.wait()


if __name__ == "__main__":
    unittest.main()
