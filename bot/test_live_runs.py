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
        self.assertEqual(self.posts, [
            f"🟢 Dustin started a run at Maliko. Follow live: {live_runs.FOLLOW}?riders=dustin",
            "🏁 Dustin finished a run at Maliko (1 h 15 min, 12.3 km)."])

    def test_quiet_ends_it(self):
        r = run(session="B", rider="walter", spot=None, last=T0 + 600, km=4.0)
        self.on(r, T0 + 610)
        self.on(dict(r, event="quiet"), T0 + 600 + live_runs.QUIET)
        self.assertEqual(self.posts[1], "🏁 Walter's run went quiet, no signal for 15 min (10 min, 4.0 km).")

    def test_message_posted_once(self):
        fact = run(event="message", session="B", rider="walter", spot="kihei", last=T0 + 7300, km=1.0,
                   message={"rider": "walter", "session": "B", "spot": "kihei", "id": "m2", "t": T0 + 7300,
                            "text": "Need help", "urgent": True, "received": T0 + 7301, "replay": None,
                            "lat": 20.71234, "lon": -156.45678})
        self.on(fact, T0 + 7400)
        self.on(fact, T0 + 7500)
        self.assertEqual(self.posts, [
            "🆘 Walter: Need help (12:28). Last position 20.71234, -156.45678. "
            f"Map: {live_runs.FOLLOW}?riders=walter"])

    def test_escort_message_posted_once(self):
        fact = {"event": "escort-message", "session": "E", "rider": "mariegrace", "started": T0, "last": T0,
                "escort": {"label": None, "icon": "⛵", "for": ["dustin"]},
                "hint": {"id": "h1", "t": T0 + 5, "kind": "message", "text": "STOP", "emoji": "✋", "ack": True}}
        self.on(fact, T0 + 6)
        self.on(fact, T0 + 7)  # QoS 1: it can come twice
        self.on({**fact, "escort": {"label": "Ka'a boat", "icon": "🛥️", "for": []},
                 "hint": {"id": "h2", "t": T0 + 9, "kind": "hazard", "lat": 21.0, "lon": -156.5}}, T0 + 10)
        when = live_runs.datetime.fromtimestamp(T0 + 5, live_runs.HST).strftime("%H:%M")
        when2 = live_runs.datetime.fromtimestamp(T0 + 9, live_runs.HST).strftime("%H:%M")
        self.assertEqual(self.posts, [
            f"⛵ Escort · mariegrace → Dustin: ✋ STOP ({when}), asks for an acknowledgement. Map: {live_runs.FOLLOW}?riders=dustin",
            f"🛥️ Ka'a boat → everyone: Hazard ({when2}), at 21.00000, -156.50000. Map: {live_runs.FOLLOW}",
        ])

    def test_off_course_once_until_back(self):
        route = {"id": "pailolo", "name": "Pailolo Channel", "state": "off", "side": "left", "edge_m": 230.4}
        self.on(run(), T0 + 20)
        self.on(run(event="off-route", route=route), T0 + 30)
        self.on(run(event="off-route", route=route), T0 + 31)  # QoS 1
        self.on(run(event="on-route", route=dict(route, state="on", side=None, edge_m=0)), T0 + 60)
        self.on(run(event="destination"), T0 + 70)  # not an end
        self.on(run(event="off-route", route=dict(route, edge_m=1520)), T0 + 90)
        self.assertEqual(self.posts[1:], [
            f"⚠️ Dustin is off course (Pailolo Channel), 230 m left of it. Map: {live_runs.FOLLOW}?riders=dustin",
            "✅ Dustin is back on course (Pailolo Channel).",
            f"⚠️ Dustin is off course (Pailolo Channel), 1.5 km left of it. Map: {live_runs.FOLLOW}?riders=dustin"])

    def test_off_course_of_an_unannounced_run_is_quiet(self):
        self.on(run(event="off-route", session="Z"), T0 + 30)
        self.assertEqual(self.posts, [])

    def test_replay_says_so(self):
        r = run(session="D", spot="kihei", km=2.0, replay={"of": "gpx:run.gpx", "started": 1_764_712_800.0})
        self.on(r, T0 + 20)
        self.on(dict(r, event="ended", ended=T0 + 600, last=T0 + 600), T0 + 610)
        self.assertTrue(self.posts[0].startswith("▶️ Replay: Dustin's run at Kīhei from 2025-12-02 12:00 is playing again."))
        self.assertEqual(self.posts[1], "⏹️ Replay of Dustin's run at Kīhei from 2025-12-02 12:00 ended (10 min, 2.0 km).")

    def test_old_ended_run_not_announced(self):
        self.on(run(session="C", spot=None, last=T0 + 60, ended=T0 + 60, km=1.0), T0 + 120)
        self.assertEqual(self.posts, [])

    def test_an_unheard_end_is_forgotten(self):
        self.on(run(), T0 + 20)
        self.on(run(session="Z", rider="walter", started=T0 + 90000, last=T0 + 90010), T0 + 90020)
        self.assertNotIn("A", live_runs.Starts(self.path).open)


if __name__ == "__main__":
    unittest.main()
