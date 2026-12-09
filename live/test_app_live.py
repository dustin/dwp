"""Tests for app_live.py and its dwp-api routes:  python3 -m unittest live/test_app_live.py"""

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_live as lv  # noqa: E402
import run_events as rv  # noqa: E402
from test_app_uploads import link, signed  # noqa: E402
from test_run_events import NOW, Device  # noqa: E402

T0 = NOW.timestamp()
SID = "6B1D2C3E-1111-4222-8333-944455556666"


def batch(dev, pts, sid=SID, **kw):
    return signed(dev, {"session": sid, "spot": "maliko", "started": NOW.isoformat(),
                        "points": [{"t": T0 + i, "lat": 20.9 + i * 1e-4, "lon": -156.3, "spd": 5.0, "hr": 120}
                                   for i in pts], **kw})


class LiveTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = rv.connect(os.path.join(self.dir.name, "events.sqlite"))
        self.a = Device()
        link(self.db, self.a, "dustin")

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def test_batches_catch_up_and_follow(self):
        self.assertEqual(lv.accept(self.db, *batch(self.a, range(0, 10)), now=T0 + 10), {"last": T0 + 9})
        lv.accept(self.db, *batch(self.a, range(5, 30)), now=T0 + 30)  # a resend overlapping
        self.assertEqual(self.db.execute("SELECT count(*) FROM live_points").fetchone()[0], 30)
        got = lv.live(self.db, now=T0 + 31)
        self.assertEqual([(r["rider"], r["spot"], len(r["points"])) for r in got["riders"]], [("dustin", "maliko", 30)])
        self.assertEqual(len(lv.live(self.db, after=T0 + 25, now=T0 + 31)["riders"][0]["points"]), 4)
        self.assertEqual(lv.live(self.db, riders={"walter"}, now=T0 + 31)["riders"], [])
        (q,) = lv.live(self.db, now=T0 + 30 + lv.ACTIVE + 1)["riders"]  # gone quiet: still listed a while
        self.assertEqual(q["state"], "quiet")
        self.assertEqual(lv.live(self.db, now=T0 + 29 + lv.FINISH_SHOWN + 1)["riders"], [])
        self.assertEqual([s["rider"] for s in lv.started(self.db, T0 - 1)], ["dustin"])
        # Started before `since` but heard from after it: still listed, for the end post.
        (s,) = lv.started(self.db, T0 + 20)
        self.assertEqual((s["last"], s["ended"], round(s["km"], 1)), (T0 + 29, None, 0.3))
        self.assertEqual(lv.started(self.db, T0 + 30), [])

    def test_a_long_enough_run_is_a_went(self):
        # #71: a recorded run that has gone on WENT_AFTER marks the rider went, once
        lv.accept(self.db, *batch(self.a, range(0, 60)), now=T0 + 60)
        self.assertEqual(rv.mine(self.db, rv.person_of(self.a.key)[0], NOW), [])
        lv.accept(self.db, *batch(self.a, [rv.WENT_AFTER, rv.WENT_AFTER + 10]), now=T0 + rv.WENT_AFTER + 10)
        lv.accept(self.db, *batch(self.a, [rv.WENT_AFTER + 20]), now=T0 + rv.WENT_AFTER + 20)
        self.assertEqual(rv.mine(self.db, rv.person_of(self.a.key)[0], NOW),
                         [{"run": "2026-12-01/maliko/08", "cmd": "went", "at": None, "score": None}])
        # an escort is never a went
        e = Device()
        lv.accept(self.db, *batch(e, [0, rv.WENT_AFTER], sid="E" * 36, escort={"label": "Boat"}), now=T0 + rv.WENT_AFTER)
        self.assertEqual(rv.mine(self.db, rv.person_of(e.key)[0], NOW), [])

    def test_near_riders_come_back_with_a_batch_that_asks(self):
        w, far, guest = Device(), Device(), Device()
        link(self.db, w, "walter")
        link(self.db, far, "jeff")
        W, F, G = (f"6B1D2C3E-1111-4222-8333-94445555{n}" for n in ("7777", "8888", "9999"))
        lv.accept(self.db, *batch(w, range(0, 10), sid=W), now=T0 + 10)  # ~100 m from dustin
        lv.accept(self.db, *signed(far, {"session": F, "spot": None, "started": NOW.isoformat(), "points": [
            {"t": T0 + 5, "lat": 21.1, "lon": -156.3, "spd": 5.0, "hr": None}]}), now=T0 + 10)  # ~22 km off
        lv.accept(self.db, *batch(guest, range(0, 3), sid=G), now=T0 + 10)
        got = lv.accept(self.db, *batch(self.a, range(0, 10)), now=T0 + 10)
        self.assertNotIn("near", got)  # only when asked
        got = lv.accept(self.db, *batch(self.a, range(10, 20), near=0), now=T0 + 20)["near"]
        self.assertEqual(sorted(("guest" if "-" in r["rider"] else r["rider"], len(r["points"]))
                                for r in got["riders"]), [("guest", 3), ("walter", 10)])
        # Asked again with what it has: nothing new from walter, so just his latest.
        got = lv.accept(self.db, *batch(self.a, [20], near=T0 + 9), now=T0 + 21)["near"]
        (wr,) = [r for r in got["riders"] if r["rider"] == "walter"]
        self.assertEqual([p[0] for p in wr["points"]], [T0 + 9])
        # Gone quiet: off the radar.
        got = lv.accept(self.db, *batch(self.a, [21], near=0), now=T0 + 10 + lv.ACTIVE + 1)["near"]
        self.assertEqual(got["riders"], [])
        with self.assertRaises(rv.Refused):
            lv.accept(self.db, *batch(self.a, [22], near="soon"), now=T0 + 30)

    def test_escorts_listed_apart(self):
        boat = Device()
        B = "6B1D2C3E-1111-4222-8333-94445555BBBB"
        esc = {"label": " Walter's boat ", "icon": "🚤", "for": ["dustin", "dustin", "walter"]}
        changes = []
        lv.accept(self.db, *batch(boat, range(0, 700), sid=B, escort=esc), now=T0 + 700, changes=changes)
        self.assertEqual(changes, [])  # no bot post
        lv.accept(self.db, *batch(self.a, range(690, 700)), now=T0 + 700)
        got = lv.live(self.db, now=T0 + 701)
        self.assertEqual([r["rider"] for r in got["riders"]], ["dustin"])
        (e,) = got["escorts"]
        self.assertEqual((e["label"], e["icon"], e["for"], len(e["points"])),
                         ("Walter's boat", "🚤", ["dustin", "walter"], lv.ESCORT_TAIL))
        self.assertEqual(len(lv.live(self.db, after=T0 + 695, now=T0 + 701)["escorts"][0]["points"]), 4)
        self.assertEqual([s["rider"] for s in lv.started(self.db, T0 - 1)], ["dustin"])
        # The rider's radar sees it, with its latest point when nothing's new.
        near = lv.accept(self.db, *batch(self.a, [700], near=T0 + 699), now=T0 + 702)["near"]
        self.assertEqual([(x["label"], len(x["points"])) for x in near["escorts"]], [("Walter's boat", 1)])
        with self.assertRaisesRegex(rv.Refused, "become"):
            lv.accept(self.db, *batch(boat, [701], sid=B), now=T0 + 702)
        with self.assertRaisesRegex(rv.Refused, "no messages"):
            lv.accept(self.db, *batch(boat, [701], sid=B, escort=esc, foil="Gen 3"), now=T0 + 702)
        with self.assertRaisesRegex(rv.Refused, "label"):
            lv.accept(self.db, *batch(boat, [701], sid=B, escort={"label": 7}), now=T0 + 702)
        with self.assertRaisesRegex(rv.Refused, "icon"):
            lv.accept(self.db, *batch(boat, [701], sid=B, escort={"icon": "boat"}), now=T0 + 702)
        lv.accept(self.db, *batch(boat, [701], sid=B, escort={"kind": "boat", "label": None}), now=T0 + 702)  # an older app
        self.assertEqual(lv.live(self.db, now=T0 + 702)["escorts"][0]["icon"], lv.ESCORT_ICON)
        self.assertEqual(lv.live(self.db, now=T0 + 702 + lv.ACTIVE)["escorts"], [])  # quiet: gone

    def test_messages_kept_once_and_latest_shown(self):
        m1 = {"id": "aaaaaaaa-1", "t": T0 + 5, "text": " Going to be a while ", "urgent": False}
        got = lv.accept(self.db, *batch(self.a, range(0, 10), messages=[m1]), now=T0 + 10)
        self.assertEqual(got, {"last": T0 + 9, "messages": ["aaaaaaaa-1"]})
        lv.accept(self.db, *batch(self.a, range(10, 20), messages=[m1]), now=T0 + 20)  # resent
        self.assertEqual(self.db.execute("SELECT count(*) FROM live_messages").fetchone()[0], 1)
        (r,) = lv.live(self.db, now=T0 + 21)["riders"]
        self.assertEqual(r["message"], {"id": "aaaaaaaa-1", "t": T0 + 5, "text": "Going to be a while",
                                        "urgent": False})
        lv.accept(self.db, *batch(self.a, range(20, 30)), now=T0 + 30)
        (r,) = lv.live(self.db, now=T0 + 6 + lv.MESSAGE_SHOWN)["riders"]
        self.assertIsNone(r["message"])  # a plain message goes after a while
        for bad in ({"id": "x", "t": T0, "text": "hi"}, {"id": "bbbbbbbb", "t": T0, "text": ""},
                    {"id": "bbbbbbbb", "t": T0, "text": "x" * 41}, {"id": "bbbbbbbb", "t": T0, "text": "a\nb"},
                    {"id": "bbbbbbbb", "t": "soon", "text": "hi"}):
            with self.assertRaises(rv.Refused):
                lv.accept(self.db, *batch(self.a, [20], messages=[bad]), now=T0 + 21)
        (m,) = lv.messages(self.db, 0)
        self.assertEqual((m["rider"], m["text"], m["lat"], m["after_urgent"]), ("dustin", "Going to be a while",
                                                                              20.9 + 5e-4, False))
        self.assertEqual(lv.messages(self.db, T0 + 10), [])

    def test_help_keeps_the_rider_on_the_map(self):
        help_ = {"id": "cccccccc-1", "t": T0 + 9, "text": "Need help", "urgent": True}
        lv.accept(self.db, *batch(self.a, range(0, 10), messages=[help_]), now=T0 + 10)
        later = T0 + 9 + lv.ACTIVE + 3600
        (r,) = lv.live(self.db, now=later)["riders"]  # quiet for an hour, still there
        self.assertTrue(r["message"]["urgent"])
        self.assertEqual(lv.live(self.db, now=T0 + 10 + lv.HELP_SHOWN)["riders"], [])
        ok = {"id": "cccccccc-2", "t": T0 + 20, "text": "I'm OK", "urgent": False}
        lv.accept(self.db, *batch(self.a, [20], messages=[ok]), now=T0 + 21)
        self.assertEqual(lv.live(self.db, now=T0 + 20 + lv.FINISH_SHOWN + 60)["riders"], [])  # answered: the usual rule
        self.assertEqual([m["after_urgent"] for m in lv.messages(self.db, 0)], [False, True])

    def test_two_riders_ended_and_thinned(self):
        b = Device()
        link(self.db, b, "walter")
        lv.accept(self.db, *batch(self.a, range(0, 900)), now=T0 + 900)
        lv.accept(self.db, *batch(self.a, range(900, 1800)), now=T0 + 1800)
        lv.accept(self.db, *batch(b, range(0, 5), sid="6B1D2C3E-2222-4222-8333-944455556666", ended=True),
                  now=T0 + 1800)
        got = {r["rider"]: r for r in lv.live(self.db, now=T0 + 1801)["riders"]}
        self.assertEqual(set(got), {"dustin", "walter"})
        self.assertLessEqual(len(got["dustin"]["points"]), lv.TRAIL + 1)
        self.assertEqual(got["dustin"]["points"][-1][0], T0 + 1799)
        self.assertIsNotNone(got["walter"]["ended"])
        self.assertEqual(got["walter"]["state"], "ended")
        self.assertNotIn("walter", {r["rider"] for r in lv.live(self.db, now=T0 + 1800 + lv.FINISH_SHOWN + 1)["riders"]})

    def test_gear_destination_and_eta(self):
        # 1e-4 degrees of latitude a second: about 11 m/s north, toward a beach 2 km north of the last point
        dest = {"name": "Kanahā", "lat": 20.9 + 119e-4 + 0.018, "lon": -156.3}
        lv.accept(self.db, *batch(self.a, range(0, 60), foil="ART 999", destination=dest), now=T0 + 60)
        lv.accept(self.db, *batch(self.a, range(60, 120)), now=T0 + 120)  # no keys: kept
        (r,) = lv.live(self.db, now=T0 + 121)["riders"]
        self.assertEqual((r["state"], r["foil"], r["board"], r["destination"]["name"]), ("live", "ART 999", None, "Kanahā"))
        self.assertAlmostEqual(r["eta"]["km"], 2.0, delta=0.05)
        self.assertAlmostEqual(r["eta"]["kmh"], 40.0, delta=1)
        self.assertEqual(r["eta"]["minutes"], 3)
        lv.accept(self.db, *batch(self.a, range(120, 125), destination=None, board="Gator"), now=T0 + 125)
        (r,) = lv.live(self.db, now=T0 + 126)["riders"]
        self.assertEqual((r["destination"], r["eta"], r["board"]), (None, None, "Gator"))
        for bad in ({"destination": "Kanahā"}, {"destination": {"name": "x", "lat": 91, "lon": 0}}, {"foil": ""}):
            with self.assertRaises(rv.Refused):
                lv.accept(self.db, *batch(self.a, [130], **bad), now=T0 + 131)

    def test_moving_away_has_no_eta(self):
        dest = {"name": "Behind", "lat": 20.8, "lon": -156.3}
        lv.accept(self.db, *batch(self.a, range(0, 120), destination=dest), now=T0 + 120)
        (r,) = lv.live(self.db, now=T0 + 121)["riders"]
        self.assertLess(r["eta"]["kmh"], 0)
        self.assertIsNone(r["eta"]["minutes"])

    def test_changes_for_nudges(self):
        seen = []
        for pts, kw, want in ((range(0, 5), {}, ["started"]), (range(5, 10), {}, []),
                              (range(10, 12), {"ended": True}, ["ended"]), (range(12, 13), {"ended": True}, [])):
            changes = []
            lv.accept(self.db, *batch(self.a, pts, **kw), now=T0 + 20, changes=changes)
            seen.append(changes == want)
        self.assertEqual(seen, [True] * 4)

    def test_refusals(self):
        b = Device()
        # Not linked: live anyway, as a made-up name that stays the same.
        guest = "6B1D2C3E-1111-4222-8333-0000000000AA"
        lv.accept(self.db, *batch(b, range(3), sid=guest), now=T0 + 3)
        (r,) = lv.live(self.db, now=T0 + 4)["riders"]
        name = lv.guest_name(rv.person_of(b.key)[0])
        self.assertEqual(r["rider"], name)
        self.assertRegex(name, r"^[a-z]+-[a-z]+$")
        link(self.db, b, "walter")
        lv.accept(self.db, *batch(self.a, range(3)), now=T0 + 3)
        with self.assertRaisesRegex(rv.Refused, "taken"):
            lv.accept(self.db, *batch(b, range(3)), now=T0 + 3)
        bad = signed(self.a, {"session": SID, "spot": None, "started": NOW.isoformat(),
                              "points": [{"t": T0, "lat": 99, "lon": 0, "spd": None, "hr": None}]})
        with self.assertRaisesRegex(rv.Refused, "lat"):
            lv.accept(self.db, *bad, now=T0)
        with self.assertRaisesRegex(rv.Refused, "points"):
            lv.accept(self.db, *batch(self.a, range(lv.MAX_POINTS + 1)), now=T0 + 1000)

    def test_old_sessions_pruned(self):
        lv.accept(self.db, *batch(self.a, range(3)), now=T0 + 3)
        other = "6B1D2C3E-3333-4222-8333-944455556666"
        later = T0 + lv.LIVE_KEEP + 100
        body = signed(self.a, {"session": other, "spot": None, "started": NOW.isoformat(),
                               "points": [{"t": later, "lat": 20.9, "lon": -156.3, "spd": None, "hr": None}]})
        lv.accept(self.db, *body, now=later)
        self.assertEqual([r[0] for r in self.db.execute("SELECT id FROM live_sessions")], [other])


class ServerTest(unittest.TestCase):
    def test_http(self):
        with tempfile.TemporaryDirectory() as d:
            db = os.path.join(d, "e.sqlite")
            a = Device()
            c = rv.connect(db)
            link(c, a, "dustin")
            c.close()
            tok = os.path.join(d, "token")
            open(tok, "w").write("sekrit\n")
            port = 19000 + os.getpid() % 1000
            p = subprocess.Popen([sys.executable, os.path.join(os.path.dirname(__file__), "dwp-api"),
                                  "--db", db, "--listen", f"127.0.0.1:{port}", "--token-file", tok],
                                 stderr=subprocess.DEVNULL)
            try:
                base = f"http://127.0.0.1:{port}/v1"
                for _ in range(50):
                    try:
                        urllib.request.urlopen(base + "/health")
                        break
                    except OSError:
                        time.sleep(0.1)
                now = time.time()
                body, sig = signed(a, {"session": SID, "spot": "kihei", "started": NOW.isoformat(),
                                       "points": [{"t": now, "lat": 20.75, "lon": -156.45, "spd": 6.1, "hr": 130}]})
                req = urllib.request.Request(base + "/live", body, {"X-Signature": sig}, method="POST")
                self.assertEqual(json.load(urllib.request.urlopen(req)), {"last": now})
                r = urllib.request.urlopen(base + "/live?riders=dustin")
                self.assertEqual(r.headers["Access-Control-Allow-Origin"], "*")
                self.assertEqual(json.load(r)["riders"][0]["points"][0][1:], [20.75, -156.45, 6.1, 130])
                with self.assertRaises(urllib.error.HTTPError):
                    urllib.request.urlopen(base + "/live/started?since=0")
                ok = urllib.request.Request(base + "/live/started?since=0", headers={"Authorization": "Bearer sekrit"})
                self.assertEqual(json.load(urllib.request.urlopen(ok))["started"][0]["rider"], "dustin")
                okm = urllib.request.Request(base + "/live/messages?since=0", headers={"Authorization": "Bearer sekrit"})
                self.assertEqual(json.load(urllib.request.urlopen(okm)), {"messages": []})
            finally:
                p.terminate()
                p.wait()


if __name__ == "__main__":
    unittest.main()
