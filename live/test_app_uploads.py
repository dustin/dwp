"""Tests for app_uploads.py and its dwp-api routes:  python3 -m unittest live/test_app_uploads.py"""

import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
from datetime import timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_uploads as up  # noqa: E402
import run_events as rv  # noqa: E402
from test_run_events import NOW, Device  # noqa: E402

GPX = b'<?xml version="1.0"?><gpx version="1.1"><trk><trkseg></trkseg></trk></gpx>'
UID = "0F6C2A4E-1111-4222-8333-944455556666"


def link(db, dev, rider, now=NOW):
    """dev claims rider and a room admin links it (the bot's !link)."""
    body = json.dumps({"key": dev.key, "events": [], "claim": rider}).encode()
    rv.accept(db, body, base64.b64encode(dev.priv.sign(body)).decode(), now=now)
    rv.change(db, rv.person_of(dev.key)[0], "link", rider, now=now)


def signed(dev, obj):
    body = json.dumps({"key": dev.key, **obj}).encode()
    return body, base64.b64encode(dev.priv.sign(body)).decode()


def upload(dev, uid=UID, gpx=GPX, **kw):
    return signed(dev, {"id": uid, "name": "run.gpx", "foil": "F4 Hammerhead 585",
                        "board": "Kalama Gator 95L", "gpx": base64.b64encode(gpx).decode(), **kw})


class UploadsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = rv.connect(os.path.join(self.dir.name, "events.sqlite"))
        self.a = Device()
        link(self.db, self.a, "dustin")

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def test_queued_imported_done(self):
        got = up.accept(self.db, *upload(self.a), now=NOW)
        self.assertEqual((got["id"], got["state"], got["report"]), (UID, "queued", None))
        self.assertEqual(up.accept(self.db, *upload(self.a), now=NOW)["state"], "queued")  # a resend
        w = up.waiting(self.db, now=NOW)
        self.assertEqual([(u["id"], u["rider"], u["foil"], u["board"]) for u in w],
                         [(UID, "dustin", "F4 Hammerhead 585", "Kalama Gator 95L")])
        self.assertEqual(up.gpx(self.db, UID), GPX)
        up.move(self.db, UID, "importing", now=NOW)
        self.assertEqual(up.waiting(self.db, now=NOW), [])
        report = {"text": "Maliko → Kanaha", "url": "https://dustin.downwind.pro/run.html?id=x", "run": "x"}
        done = up.move(self.db, UID, "done", report, now=NOW)
        self.assertEqual((done["state"], done["report"]), ("done", report))
        self.assertIsNone(up.gpx(self.db, UID))  # in the dwp database now
        st = up.status(self.db, *signed(self.a, {"ids": [UID, "nope-nope-nope"]}))
        self.assertEqual([(u["id"], u["state"]) for u in st["uploads"]], [(UID, "done")])
        with self.assertRaises(rv.Refused):
            up.move(self.db, UID, "importing")

    def test_only_linked_devices_and_their_own(self):
        b = Device()
        with self.assertRaisesRegex(rv.Refused, "linked"):
            up.accept(self.db, *upload(b), now=NOW)
        up.accept(self.db, *upload(self.a), now=NOW)
        self.assertEqual(up.status(self.db, *signed(b, {"ids": [UID]})), {"uploads": []})
        link(self.db, b, "walter")
        with self.assertRaisesRegex(rv.Refused, "taken"):
            up.accept(self.db, *upload(b), now=NOW)

    def test_same_rider_other_device_and_trials(self):
        watch = Device()
        link(self.db, watch, "dustin")
        got = up.accept(self.db, *upload(watch, source="watch/1.0", trial=True), now=NOW)
        self.assertEqual(got["state"], "trial")
        self.assertEqual(up.accept(self.db, *upload(self.a, source="watch/1.0", trial=True), now=NOW)["id"], UID)
        self.assertEqual([u["id"] for u in up.status(self.db, *signed(self.a, {"ids": [UID]}))["uploads"]], [UID])
        self.assertEqual(up.waiting(self.db, now=NOW), [])  # never imported
        self.assertEqual([(t["id"], t["source"]) for t in up.trials(self.db, "dustin")], [(UID, "watch/1.0")])
        self.assertEqual(up.trials(self.db, "walter"), [])
        with self.assertRaisesRegex(rv.Refused, "trial"):
            up.accept(self.db, *upload(self.a, uid="0F6C2A4E-2222-4222-8333-944455556666", trial="yes"), now=NOW)

    def test_refusals(self):
        body, sig = upload(self.a)
        with self.assertRaisesRegex(rv.Refused, "signature"):
            up.accept(self.db, body, base64.b64encode(b"x" * 64).decode(), now=NOW)
        with self.assertRaisesRegex(rv.Refused, "GPX"):
            up.accept(self.db, *upload(self.a, gpx=b"PK\x03\x04 a zip"), now=NOW)
        with self.assertRaisesRegex(rv.Refused, "id"):
            up.accept(self.db, *upload(self.a, uid="../x"), now=NOW)
        with self.assertRaisesRegex(rv.Refused, "foil"):
            up.accept(self.db, *upload(self.a, foil=" "), now=NOW)
        up.accept(self.db, *upload(self.a, board=None), now=NOW)  # board: the latest run's

    def test_stale_import_listed_again(self):
        up.accept(self.db, *upload(self.a), now=NOW)
        up.move(self.db, UID, "importing", now=NOW)
        later = NOW + up.STALE + timedelta(minutes=1)
        self.assertEqual([(u["id"], u["state"]) for u in up.waiting(self.db, now=later)], [(UID, "importing")])
        self.assertEqual(up.move(self.db, UID, "failed", {"why": "interrupted"}, now=later)["state"], "failed")
        self.assertIsNotNone(up.gpx(self.db, UID))  # kept for a look


    def test_gear_before_taken(self):
        up.accept(self.db, *upload(self.a, foil="unspecified", board="unspecified"), now=NOW)
        self.assertEqual([(u["foil"], u["board"]) for u in up.waiting(self.db, now=NOW)],
                         [("unspecified", "unspecified")])
        got = up.gear(self.db, *signed(self.a, {"id": UID, "foil": "new Axis 1180", "board": "Gator"}))
        self.assertEqual((got["foil"], got["board"], got["gearPending"]), ("new Axis 1180", "Gator", False))
        # The bot imports with the gear as it is when it takes it, even if
        # it listed the upload before the change.
        took = up.move(self.db, UID, "importing", now=NOW)
        self.assertEqual((took["foil"], took["board"], took["gearPending"]), ("new Axis 1180", "Gator", False))
        up.move(self.db, UID, "done", {"run": "r1"}, now=NOW)
        self.assertEqual(up.regear(self.db), [])

    def test_gear_during_and_after_import(self):
        up.accept(self.db, *upload(self.a), now=NOW)
        up.move(self.db, UID, "importing", now=NOW)
        got = up.gear(self.db, *signed(self.a, {"id": UID, "foil": "unspecified", "board": None}))
        self.assertTrue(got["gearPending"])
        self.assertEqual(up.regear(self.db), [])  # not until it's imported
        up.move(self.db, UID, "done", {"run": "r1"}, now=NOW)
        self.assertEqual(up.regear(self.db), [{"id": UID, "rider": "dustin", "foil": "unspecified",
                                               "board": None, "seq": 1, "run": "r1"}])
        # Another change before the bot gets to the first: the first's
        # report leaves the second waiting.
        up.gear(self.db, *signed(self.a, {"id": UID, "foil": "585", "board": "Gator"}))
        got = up.geared(self.db, UID, 1)
        self.assertTrue(got["gearPending"])
        self.assertEqual([(g["seq"], g["foil"]) for g in up.regear(self.db)], [(2, "585")])
        got = up.geared(self.db, UID, 2, "no foil matches '585'")
        self.assertEqual((got["gearPending"], got["gearError"]), (False, "no foil matches '585'"))
        self.assertEqual(up.geared(self.db, UID, 2)["gearError"], "no foil matches '585'")  # a resend
        self.assertEqual(up.regear(self.db), [])
        got = up.gear(self.db, *signed(self.a, {"id": UID, "foil": "F4", "board": "Gator"}))
        self.assertEqual((got["gearPending"], got["gearError"]), (True, None))

    def test_gear_failed_and_who(self):
        up.accept(self.db, *upload(self.a), now=NOW)
        up.move(self.db, UID, "failed", {"why": "x"}, now=NOW)
        got = up.gear(self.db, *signed(self.a, {"id": UID, "foil": "F4", "board": None}))
        self.assertEqual((got["foil"], got["gearPending"]), ("F4", False))
        self.assertEqual(up.regear(self.db), [])
        watch, other = Device(), Device()
        link(self.db, watch, "dustin")
        link(self.db, other, "walter")
        self.assertEqual(up.gear(self.db, *signed(watch, {"id": UID, "foil": "585"}))["foil"], "585")
        for dev, req in ((other, {"id": UID, "foil": "585"}), (self.a, {"id": "nope-nope-nope", "foil": "585"}),
                         (self.a, {"id": UID, "foil": ""}), (self.a, {"id": UID})):
            with self.assertRaises(rv.Refused):
                up.gear(self.db, *signed(dev, req))
        with self.assertRaises(rv.Refused):
            up.geared(self.db, UID, "1")


class ServerTest(unittest.TestCase):
    def test_http(self):
        with tempfile.TemporaryDirectory() as d:
            tok = os.path.join(d, "token")
            open(tok, "w").write("sekrit\n")
            port = 19000 + os.getpid() % 1000
            dbp = os.path.join(d, "e.sqlite")
            db = rv.connect(dbp)
            a = Device()
            link(db, a, "dustin", now=None)
            db.close()
            p = subprocess.Popen([sys.executable, os.path.join(os.path.dirname(__file__), "dwp-api"),
                                  "--db", dbp, "--listen", f"127.0.0.1:{port}",
                                  "--token-file", tok, "--reads-listen", f"127.0.0.1:{port + 1}"],
                                 stderr=subprocess.DEVNULL)
            try:
                base, reads = f"http://127.0.0.1:{port}/v1", f"http://127.0.0.1:{port + 1}/v1"
                for _ in range(50):
                    try:
                        urllib.request.urlopen(base + "/health")
                        break
                    except OSError:
                        time.sleep(0.1)

                def post(url, body, headers):
                    return json.load(urllib.request.urlopen(urllib.request.Request(url, body, headers,
                                                                                   method="POST")))
                body, sig = upload(a)
                self.assertEqual(post(base + "/uploads", body, {"X-Signature": sig})["state"], "queued")
                with self.assertRaises(urllib.error.HTTPError) as e:
                    urllib.request.urlopen(base + "/uploads")
                self.assertEqual(e.exception.code, 401)
                self.assertEqual([u["id"] for u in json.load(urllib.request.urlopen(reads + "/uploads"))["uploads"]],
                                 [UID])
                self.assertEqual(urllib.request.urlopen(reads + f"/uploads/{UID}/gpx").read(), GPX)
                move = json.dumps({"state": "importing"}).encode()
                with self.assertRaises(urllib.error.HTTPError) as e:
                    post(reads + f"/uploads/{UID}", move, {})
                self.assertEqual(e.exception.code, 401)
                auth = {"Authorization": "Bearer sekrit"}
                self.assertEqual(post(reads + f"/uploads/{UID}", move, auth)["state"], "importing")
                done = json.dumps({"state": "done", "report": {"text": "ok"}}).encode()
                post(reads + f"/uploads/{UID}", done, auth)
                st, sig = signed(a, {"ids": [UID]})
                got = post(base + "/uploads/status", st, {"X-Signature": sig})["uploads"]
                self.assertEqual([(u["state"], u["report"]) for u in got], [("done", {"text": "ok"})])
                gb, gsig = signed(a, {"id": UID, "foil": "unspecified", "board": None})
                self.assertTrue(post(base + "/uploads/gear", gb, {"X-Signature": gsig})["gearPending"])
                listed = json.load(urllib.request.urlopen(reads + "/uploads"))
                self.assertEqual((listed["uploads"], [g["seq"] for g in listed["regear"]]), ([], [1]))
                ack = json.dumps({"gear": 1}).encode()
                self.assertFalse(post(reads + f"/uploads/{UID}", ack, auth)["gearPending"])
                with self.assertRaises(urllib.error.HTTPError) as e:
                    post(reads + "/uploads", body, {"X-Signature": sig})
                self.assertEqual(e.exception.code, 405)
            finally:
                p.terminate()
                p.wait()


if __name__ == "__main__":
    unittest.main()
