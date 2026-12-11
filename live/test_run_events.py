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
        self.assertEqual(rv.accept(self.db, *a.batch(a.ev("going", run, at="10:30")), now=NOW),
                         {"acked": 1, "account": {}, "mine": [{"run": run, "cmd": "going", "at": "10:30", "score": None}]})
        rv.accept(self.db, *b.batch(b.ev("going", run, at="10:30")), now=NOW)
        rv.accept(self.db, *a.batch(a.ev("going", run, at="11:00"), a.ev("rate", run, score=8)), now=NOW)
        c = rv.counts(rv.current(self.db, "2026-12-01/%"), "maliko")["runs"]
        self.assertEqual(len(c), 1)
        self.assertEqual((c[0]["going"], c[0]["went"]), ([], 0))  # nobody's linked: all unknown
        u = c[0]["unknown"]
        self.assertEqual(u["going"], [{"at": "10:30", "n": 1}, {"at": "11:00", "n": 1}])
        self.assertEqual((u["went"], u["rated"]), (0, {"n": 1, "avg": 8.0}))
        self.assertEqual(rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei"), {"runs": []})

    def test_resend_and_out_of_order(self):
        a = Device()
        run = "2026-12-01/kihei/13"
        e1, e2 = a.ev("going", run, at="13:00"), a.ev("not-going", run)
        rv.accept(self.db, *a.batch(e2), now=NOW)  # the later one arrives first
        self.assertEqual(rv.accept(self.db, *a.batch(e1, e2), now=NOW)["acked"], 2)  # and both again
        self.assertEqual(self.db.execute("SELECT count(*) FROM events").fetchone()[0], 2)
        c = rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei")["runs"]
        self.assertEqual(c[0]["unknown"]["going"], [])

    def test_device_outcomes_drain_unkept(self):
        # Old builds still send went, didnt-go and clear-outcome: acked, not kept
        a = Device()
        run = "2026-12-01/kihei/13"
        got = rv.accept(self.db, *a.batch(a.ev("going", run, at="13:00"), a.ev("didnt-go", run),
                                          a.ev("went", run), a.ev("clear-outcome", run)), now=NOW)
        self.assertEqual(got["acked"], 4)
        self.assertEqual([r[0] for r in self.db.execute("SELECT cmd FROM events")], ["going"])
        c = rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei")["runs"][0]["unknown"]
        self.assertEqual((c["going"], c["didntGo"], c["went"]), ([{"at": "13:00", "n": 1}], 0, 0))

    def test_undo(self):
        a = Device()
        run = "2026-12-01/kihei/13"
        rv.accept(self.db, *a.batch(a.ev("rate", run, score=7), a.ev("clear-rate", run)), now=NOW)
        c = rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei")["runs"][0]["unknown"]
        self.assertEqual(c["rated"], None)
        rv.accept(self.db, *a.batch(a.ev("rate", run, score=6)), now=NOW)  # and say something again
        c = rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei")["runs"][0]["unknown"]
        self.assertEqual(c["rated"], {"n": 1, "avg": 6.0})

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
        rv.accept(self.db, *a.batch(*[a.ev("rate", f"2026-12-01/kihei/{h:02}", score=5) for h in range(8, 12)]),
                  now=NOW)
        self.assertEqual([e["id"] for e in rv.after(self.db, 2)], [3, 4])

    def send(self, dev, *events, claim=None, devices=None):
        body = json.dumps({"key": dev.key, "events": list(events),
                           **({"claim": claim} if claim is not None else {}),
                           **({"devices": devices} if devices is not None else {})}).encode()
        return rv.accept(self.db, body, base64.b64encode(dev.priv.sign(body)).decode(), now=NOW)

    def public(self, spot="kihei"):
        return rv.counts(rv.current(self.db, "2026-12-01/%", public=True), spot)["runs"]

    def test_hidden(self):
        a, b = Device(), Device()
        self.send(a, a.ev("going", "2026-12-01/kihei/10", at="10:30"))
        self.send(b, b.ev("going", "2026-12-01/kihei/10", at="10:30"))
        pb = rv.person_of(b.key)[0]
        rv.change(self.db, pb[:6], "hide", note="app review", now=NOW)
        self.assertEqual(self.public()[0]["unknown"]["going"], [{"at": "10:30", "n": 1}])
        everyone = rv.counts(rv.current(self.db, "2026-12-01/%"), "kihei")["runs"]
        self.assertEqual(everyone[0]["unknown"]["going"], [{"at": "10:30", "n": 2}])
        listed = {p["person"]: p for p in rv.people(self.db, "2026-11-30")}
        self.assertEqual((listed[pb]["hidden"], listed[pb]["note"]), (1, "app review"))
        rv.change(self.db, pb, "unhide", now=NOW)  # keeps the note
        listed = {p["person"]: p for p in rv.people(self.db)}
        self.assertEqual((listed[pb]["hidden"], listed[pb]["note"]), (0, "app review"))
        self.assertEqual(self.public()[0]["unknown"]["going"], [{"at": "10:30", "n": 2}])
        with self.assertRaises(rv.Refused):
            rv.change(self.db, "", "hide")  # too short
        with self.assertRaises(rv.Refused):
            rv.change(self.db, pb, "explode")

    def test_claim_and_link(self):
        a = Device()
        self.assertEqual(self.send(a, a.ev("going", "2026-12-01/kihei/10", at="10:30"))["account"], {})
        ack = self.send(a, claim="Dustin ")
        self.assertEqual((ack["acked"], ack["account"]), (1, {"name": "dustin", "status": "pending"}))
        pa = rv.person_of(a.key)[0]
        rv.change(self.db, pa[:8], "link", rider="dustin", now=NOW)
        self.assertEqual(self.send(a, claim="dustin")["account"], {"name": "dustin", "status": "linked"})
        # a new claim while linked waits for approval; refusing it keeps the link
        self.assertEqual(self.send(a, claim="dustin2")["account"]["status"], "pending")
        rv.change(self.db, pa, "refuse")
        self.assertEqual(self.send(a)["account"], {"name": "dustin2", "status": "refused", "why": "not approved"})
        self.assertEqual(self.send(a, claim="dustin2")["account"]["status"], "refused")  # no re-ask
        self.assertEqual(self.send(a, claim="dustin")["account"], {"name": "dustin", "status": "linked"})

    def test_claims_expire(self):
        a = Device()
        self.send(a, claim="walter")
        rv.expire(self.db, NOW + timedelta(hours=23))
        self.assertEqual(rv.account(self.db, rv.person_of(a.key)[0])["status"], "pending")
        rv.expire(self.db, NOW + timedelta(hours=25))
        self.assertEqual(rv.account(self.db, rv.person_of(a.key)[0]),
                         {"name": "walter", "status": "expired", "why": "nobody answered; ask again"})
        self.assertEqual(self.send(a, claim="walter")["account"]["status"], "pending")  # asks again
        listed = rv.people(self.db)[0]
        self.assertEqual((listed["claim"], listed["why"]), ("walter", None))
        self.assertTrue(listed["claimed"])

    def test_bad_claims_keep_the_events(self):
        a = Device()
        for name, why in (("api", "that name is reserved"), ("x", "2-20 letters, digits or -, starting with a letter")):
            ack = self.send(a, a.ev("going", "2026-12-01/kihei/10", at="10:30"), claim=name)
            self.assertEqual(ack["account"], {"name": name, "status": "refused", "why": why})
        self.assertEqual(ack["acked"], 2)
        with self.assertRaises(rv.Refused):
            self.send(a, claim=7)
        with self.assertRaises(rv.Refused):
            rv.change(self.db, rv.person_of(a.key)[0], "link", rider="www")

    def test_phone_vouches_for_watch(self):
        phone, watch, other = Device(), Device(), Device()
        pw = rv.person_of(watch.key)[0]
        self.send(watch, watch.ev("going", "2026-12-01/kihei/10", at="10:30"), claim="dustin")
        self.send(phone, claim="dustin", devices=[pw])
        self.assertEqual(self.send(watch)["account"]["status"], "pending")  # nobody linked yet
        rv.change(self.db, rv.person_of(phone.key)[0], "link", rider="dustin")
        self.assertEqual(self.send(watch)["account"], {"name": "dustin", "status": "linked"})
        # vouching again after the link is a no-op; a stranger can't take it over
        self.send(phone, devices=[pw])
        self.send(other, devices=[pw])
        self.assertEqual({p["person"]: p for p in rv.people(self.db)}[pw]["rider"], "dustin")
        rv.change(self.db, rv.person_of(phone.key)[0], "unlink")
        self.assertEqual(self.send(watch)["account"], {})
        # a watch vouched for by an already-linked phone is linked at once
        watch2 = Device()
        rv.change(self.db, rv.person_of(phone.key)[0], "link", rider="dustin")
        self.send(phone, devices=[rv.person_of(watch2.key)[0]])
        self.assertEqual(self.send(watch2)["account"], {"name": "dustin", "status": "linked"})
        with self.assertRaises(rv.Refused):
            self.send(phone, devices=["nope"])

    def test_rider_devices_count_once(self):
        phone, watch, other = Device(), Device(), Device()
        self.send(phone, phone.ev("going", "2026-12-01/kihei/10", at="10:30"))
        later = {**watch.ev("going", "2026-12-01/kihei/10", at="10:45"), "ts": NOW.isoformat()}
        self.send(watch, later)
        self.send(other, other.ev("going", "2026-12-01/kihei/10", at="10:30"))
        self.assertEqual(self.public()[0]["unknown"]["going"], [{"at": "10:30", "n": 2}, {"at": "10:45", "n": 1}])
        self.assertEqual(self.public()[0]["going"], [])
        for d in (phone, watch):
            rv.change(self.db, rv.person_of(d.key)[0], "link", rider="dustin")
        r = self.public()[0]
        self.assertEqual((r["going"], r["unknown"]["going"]), ([{"at": "10:45", "n": 1}], [{"at": "10:30", "n": 1}]))
        # the phone saying it later wins, though the watch's seq is higher
        self.send(phone, {**phone.ev("not-going", "2026-12-01/kihei/10"),
                         "ts": (NOW + timedelta(seconds=1)).isoformat()})
        watch.seq = 50
        r = self.public()[0]
        self.assertEqual((r["going"], r["unknown"]["going"]), ([], [{"at": "10:30", "n": 1}]))
        rv.change(self.db, rv.person_of(other.key)[0], "link", rider="walter")
        self.assertEqual((self.public()[0]["going"], self.public()[0]["unknown"]), ([{"at": "10:30", "n": 1}], None))

    def test_mine_follows_the_rider_across_devices(self):
        # #70: going on the phone, then went on the watch: both show both
        phone, watch, other = Device(), Device(), Device()
        run = "2026-12-01/kihei/10"
        self.send(phone, phone.ev("going", run, at="10:30"), devices=[rv.person_of(watch.key)[0]])
        got = self.send(watch, {**watch.ev("rate", run, score=8), "ts": NOW.isoformat()})["mine"]
        self.assertEqual([(m["cmd"], m["at"], m["score"]) for m in got], [("going", "10:30", None), ("rate", None, 8)])
        self.assertEqual(self.send(phone)["mine"], got)
        self.assertEqual(self.send(other)["mine"], [])
        # an unlinked phone and its watch count once
        self.assertEqual(self.public()[0]["unknown"]["going"], [{"at": "10:30", "n": 1}])
        rv.change(self.db, rv.person_of(phone.key)[0], "link", rider="dustin")
        self.assertEqual(self.send(watch)["mine"], got)
        self.assertEqual(self.public()[0]["going"], [{"at": "10:30", "n": 1}])

    def test_went_from_a_recorded_run(self):
        # #71: a recorded run marks the run they said they'd go to, once
        phone, watch = Device(), Device()
        pw = rv.person_of(watch.key)[0]
        self.send(phone, phone.ev("going", "2026-12-01/kihei/07", at="07:00"),
                  phone.ev("going", "2026-12-01/kihei/14", at="14:00"), devices=[pw])
        start = datetime(2026, 12, 1, 7, 20, tzinfo=rv.HST).timestamp()
        with self.db:
            self.assertIsNotNone(rv.went(self.db, pw, "kihei", start, NOW))
            self.assertIsNone(rv.went(self.db, pw, "kihei", start + 600, NOW))  # same run again
            rv.went(self.db, pw, "maliko", start, NOW)  # no plan there: the hour it started
        mine = self.send(phone)["mine"]
        self.assertIn({"run": "2026-12-01/kihei/07", "cmd": "went", "at": None, "score": None}, mine)
        self.assertIn({"run": "2026-12-01/maliko/07", "cmd": "went", "at": None, "score": None}, mine)
        self.assertEqual(self.public()[0]["unknown"]["went"], 1)
        # the watch's own counter is untouched, and its own didnt-go no longer overrides the server
        self.assertEqual(self.send(watch)["acked"], 0)
        self.send(watch, {**watch.ev("didnt-go", "2026-12-01/kihei/07"), "ts": (NOW + timedelta(minutes=5)).isoformat()})
        self.assertEqual(self.public()[0]["unknown"]["went"], 1)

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
                self.assertEqual(json.load(urllib.request.urlopen(req)), {"acked": 1, "account": {}, "mine": []})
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
                pa = rv.person_of(a.key)[0]
                change = json.dumps({"person": pa[:6], "action": "link", "rider": "dustin"}).encode()
                for url, headers, code in ((reads, {}, 401), (base, {"Authorization": "Bearer nope"}, 401)):
                    with self.assertRaises(urllib.error.HTTPError) as e:
                        urllib.request.urlopen(urllib.request.Request(url + "/people", change, headers, method="POST"))
                    self.assertEqual(e.exception.code, code)
                got = json.load(urllib.request.urlopen(urllib.request.Request(
                    reads + "/people", change, {"Authorization": "Bearer sekrit"}, method="POST")))
                self.assertEqual((got["person"], got["rider"]), (pa, "dustin"))
                listed = json.load(urllib.request.urlopen(reads + "/people?days=1"))["people"]
                self.assertEqual([(p["person"], p["rider"], p["n"]) for p in listed], [(pa, "dustin", 1)])
                with self.assertRaises(urllib.error.HTTPError) as e:
                    urllib.request.urlopen(base + "/people")
                self.assertEqual(e.exception.code, 401)
            finally:
                p.terminate()
                p.wait()


if __name__ == "__main__":
    unittest.main()
