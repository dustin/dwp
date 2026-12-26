"""Tests for live_runs.py:  cd bot && python3 -m unittest test_live_runs.py"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import live_runs  # noqa: E402

T0 = 1_780_000_000.0


def run(**kw):
    return {"id": "x", "event": "started", "session": "A", "rider": "dustin", "spot": "maliko",
            "started": T0, "last": T0 + 10, "ended": None, "km": 0.1, "replay": None, **kw}


class StartsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "live-starts.json")
        self.posts = []

    def tearDown(self):
        self.dir.cleanup()

    def on(self, fact, now):
        starts = live_runs.Starts(self.path)  # a fresh one each time: state survives restarts
        if not os.path.exists(self.path):
            starts.msg_since = T0 - 60  # T0 is synthetic; a fresh Starts looks back from now
        starts.on(fact, lambda c: self.posts.append(c["body"]), now=now)

    def test_start_then_end_each_once(self):
        self.on(run(), T0 + 20)
        self.on(run(), T0 + 30)  # QoS 1: it can come twice
        self.on(run(event="ended", ended=T0 + 4510, last=T0 + 4500, km=12.34), T0 + 4520)
        self.on(run(event="ended", ended=T0 + 4510, last=T0 + 4500, km=12.34), T0 + 4530)
        # A rider with no name of their own is shown by their username as it
        # is, never capitalized (dwp #213).
        self.assertEqual(self.posts, [
            f"🟢 dustin started a run at Maliko. Follow live: {live_runs.FOLLOW}?riders=dustin",
            "🏁 dustin finished a run at Maliko (1 h 15 min, 12.3 km)."])

    def test_quiet_ends_it(self):
        r = run(session="B", rider="walter", spot=None, last=T0 + 600, km=4.0)
        self.on(r, T0 + 610)
        self.on(dict(r, event="quiet"), T0 + 600 + live_runs.QUIET)
        self.assertEqual(self.posts[1], "🏁 walter's run went quiet, no signal for 15 min (10 min, 4.0 km).")

    def test_message_posted_once(self):
        fact = run(event="message", session="B", rider="walter", spot="kihei", last=T0 + 7300, km=1.0,
                   message={"rider": "walter", "session": "B", "spot": "kihei", "id": "m2", "t": T0 + 7300,
                            "text": "Need help", "urgent": True, "received": T0 + 7301, "replay": None,
                            "lat": 20.71234, "lon": -156.45678})
        self.on(fact, T0 + 7400)
        self.on(fact, T0 + 7500)
        self.assertEqual(self.posts, [
            "🆘 walter: Need help (12:28). Last position 20.71234, -156.45678. "
            f"Map: {live_runs.FOLLOW}?riders=walter"])

    def test_off_course_once_until_back(self):
        route = {"id": "pailolo", "name": "Pailolo Channel", "state": "off", "side": "left", "edge_m": 230.4}
        self.on(run(), T0 + 20)
        self.on(run(event="off-route", route=route), T0 + 30)
        self.on(run(event="off-route", route=route), T0 + 31)  # QoS 1
        self.on(run(event="on-route", route=dict(route, state="on", side=None, edge_m=0)), T0 + 60)
        self.on(run(event="destination"), T0 + 70)  # not an end
        self.on(run(event="off-route", route=dict(route, edge_m=1520)), T0 + 90)
        self.assertEqual(self.posts[1:], [
            f"⚠️ dustin is off course (Pailolo Channel), 230 m left of it. Map: {live_runs.FOLLOW}?riders=dustin",
            "✅ dustin is back on course (Pailolo Channel).",
            f"⚠️ dustin is off course (Pailolo Channel), 1.5 km left of it. Map: {live_runs.FOLLOW}?riders=dustin"])

    def test_off_course_of_an_unannounced_run_is_quiet(self):
        self.on(run(event="off-route", session="Z"), T0 + 30)
        self.assertEqual(self.posts, [])

    def test_replay_says_so(self):
        r = run(session="D", spot="kihei", km=2.0, replay={"of": "gpx:run.gpx", "started": 1_764_712_800.0})
        self.on(r, T0 + 20)
        self.on(dict(r, event="ended", ended=T0 + 600, last=T0 + 600), T0 + 610)
        self.assertTrue(self.posts[0].startswith("▶️ Replay: dustin's run at Kīhei from 2025-12-02 12:00 is playing again."))
        self.assertEqual(self.posts[1], "⏹️ Replay of dustin's run at Kīhei from 2025-12-02 12:00 ended (10 min, 2.0 km).")

    def test_old_ended_run_not_announced(self):
        self.on(run(session="C", spot=None, last=T0 + 60, ended=T0 + 60, km=1.0), T0 + 120)
        self.assertEqual(self.posts, [])

    def test_an_unheard_end_is_forgotten(self):
        self.on(run(), T0 + 20)
        self.on(run(session="Z", rider="walter", started=T0 + 90000, last=T0 + 90010), T0 + 90020)
        self.assertNotIn("A", live_runs.Starts(self.path).open)



class HeldTest(unittest.TestCase):
    def test_lists_what_push_off_kept(self):
        m = live_runs.held({"held": [{"title": "Walter: Need help", "body": "09:01 at Maliko.", "urgent": True},
                                     {"title": "Jeff started a run", "body": "Tap to follow live.", "urgent": False}]})
        self.assertEqual(m["body"], "🔇 Push is off: 2 notifications not sent.\n"
                                    "• 🆘 Walter: Need help: 09:01 at Maliko.\n• Jeff started a run: Tap to follow live.")

    def test_says_how_many_and_why(self):
        m = live_runs.held({"held": [{"title": "Walter: I'm OK", "body": "09:01.", "urgent": False, "why": "held", "devices": 12},
                                     {"title": "Walter: Need help", "body": "09:02.", "urgent": True, "why": "held", "devices": 1}]})
        self.assertEqual(m["body"], "🔇 Held back (repeat or over the limit): 2 notifications not sent.\n"
                                    "• Walter: I'm OK: 09:01. - would have gone out to 12 devices\n"
                                    "• 🆘 Walter: Need help: 09:02. - would have gone out to 1 device")
        off = live_runs.held({"held": [{"title": "Jeff started a run", "body": "Tap.", "why": "off", "devices": 0}]})
        self.assertEqual(off["body"], "🔇 Push is off: 1 notification not sent.\n• Jeff started a run: Tap. - would have gone out to no one")

    def test_skips_test_runs(self):
        with tempfile.TemporaryDirectory() as d:
            out = []
            starts = live_runs.Starts(os.path.join(d, "s.json"))
            starts.on({"event": "message", "session": "s1", "test": True,
                       "message": {"rider": "dustin", "text": "Need help", "urgent": True, "t": 1, "received": 1, "test": True}},
                      out.append, now=2)
            self.assertEqual(out, [])

if __name__ == "__main__":
    unittest.main()
