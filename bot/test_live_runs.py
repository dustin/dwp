"""Tests for live_runs.py:  cd bot && python3 -m unittest test_live_runs.py"""

import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import live_runs  # noqa: E402

T0 = 1_780_000_000.0


class StartsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "live-starts.json")
        self.sessions = []
        self.posts = []
        self.messages = []

    def tearDown(self):
        self.dir.cleanup()

    def check(self, now):
        starts = live_runs.Starts(self.path)  # a fresh one each time: state survives restarts
        starts.since = min(starts.since, T0 - 60)
        if not os.path.exists(self.path):
            starts.msg_since = T0 - 60
        def call(path):
            if path.startswith("/v1/live/messages"):
                since = float(path.split("since=")[1])
                return {"messages": [m for m in self.messages if m["received"] > since]}
            return {"started": self.sessions}
        with mock.patch.object(live_runs, "_call", call):
            starts.check(lambda c: self.posts.append(c["body"]), now=now)

    def test_start_then_end(self):
        s = {"rider": "dustin", "session": "A", "spot": "maliko", "started": T0, "last": T0 + 10, "ended": None, "km": 0.1}
        self.sessions = [s]
        self.check(T0 + 20)
        self.check(T0 + 30)
        self.assertEqual(len(self.posts), 1)
        self.assertIn("🟢 Dustin started a run at Maliko", self.posts[0])
        s.update(last=T0 + 4500, ended=T0 + 4510, km=12.34)
        self.check(T0 + 4520)
        self.check(T0 + 4530)
        self.assertEqual(self.posts[1:], ["🏁 Dustin finished a run at Maliko (1 h 15 min, 12.3 km)."])

    def test_messages_posted_once(self):
        self.check(T0)
        self.messages = [{"rider": "walter", "session": "B", "spot": "kihei", "id": "m1", "t": T0 + 7200,
                          "text": "Going to be a while", "urgent": False, "received": T0 + 7201, "lat": 20.7,
                          "lon": -156.4, "replay": None},
                         {"rider": "walter", "session": "B", "spot": "kihei", "id": "m2", "t": T0 + 7300,
                          "text": "Need help", "urgent": True, "received": T0 + 7301, "lat": 20.71234,
                          "lon": -156.45678, "replay": None}]
        self.check(T0 + 7400)
        self.check(T0 + 7500)
        self.assertEqual(self.posts, [
            f"💬 Walter: Going to be a while (12:26). Map: {live_runs.FOLLOW}?riders=walter",
            f"🆘 Walter: Need help (12:28). Last position 20.71234, -156.45678. Map: {live_runs.FOLLOW}?riders=walter"])

    def test_quiet_ends_it(self):
        self.sessions = [{"rider": "walter", "session": "B", "spot": None, "started": T0, "last": T0 + 600,
                          "ended": None, "km": 4.0}]
        self.check(T0 + 610)
        self.check(T0 + 600 + live_runs.QUIET - 1)
        self.assertEqual(len(self.posts), 1)
        self.check(T0 + 600 + live_runs.QUIET)
        self.assertEqual(self.posts[1], "🏁 Walter's run went quiet, no signal for 15 min (10 min, 4.0 km).")

    def test_replay_says_so(self):
        s = {"rider": "dustin", "session": "D", "spot": "kihei", "started": T0, "last": T0 + 10, "ended": None,
             "km": 2.0, "replay": {"of": "gpx:run.gpx", "started": 1_764_712_800.0}}
        self.sessions = [s]
        self.check(T0 + 20)
        s.update(ended=T0 + 600, last=T0 + 600)
        self.check(T0 + 610)
        self.assertTrue(self.posts[0].startswith("▶️ Replay: Dustin's run at Kīhei from 2025-12-02 12:00 is playing again."))
        self.assertEqual(self.posts[1], "⏹️ Replay of Dustin's run at Kīhei from 2025-12-02 12:00 ended (10 min, 2.0 km).")

    def test_old_ended_run_not_announced(self):
        self.sessions = [{"rider": "dustin", "session": "C", "spot": None, "started": T0, "last": T0 + 60,
                          "ended": T0 + 60, "km": 1.0}]
        self.check(T0 + 120)
        self.assertEqual(self.posts, [])

    def no_asking(self):
        return mock.patch.object(live_runs, "_call", lambda path: self.fail("asked dwp-api"))

    def test_a_nudge_is_announced_without_asking(self):
        run = {"event": "started", "session": "A", "rider": "dustin", "spot": "maliko",
               "started": T0, "last": T0 + 10, "ended": None, "km": 0.1, "replay": None}
        starts = live_runs.Starts(self.path)
        with self.no_asking():
            starts.apply([run], lambda c: self.posts.append(c["body"]), now=T0 + 20)
            starts.apply([dict(run, event="ended", ended=T0 + 4510, last=T0 + 4500, km=12.34)],
                         lambda c: self.posts.append(c["body"]), now=T0 + 4520)
        self.assertEqual(self.posts, [
            f"🟢 Dustin started a run at Maliko. Follow live: {live_runs.FOLLOW}?riders=dustin",
            "🏁 Dustin finished a run at Maliko (1 h 15 min, 12.3 km)."])

    def test_a_quiet_nudge_ends_the_run(self):
        run = {"event": "started", "session": "B", "rider": "walter", "spot": None,
               "started": T0, "last": T0 + 600, "ended": None, "km": 4.0, "replay": None}
        starts = live_runs.Starts(self.path)
        with self.no_asking():
            starts.apply([run], lambda c: self.posts.append(c["body"]), now=T0 + 610)
            starts.apply([dict(run, event="quiet")], lambda c: self.posts.append(c["body"]),
                         now=T0 + 600 + live_runs.QUIET)
        self.assertEqual(self.posts[1],
                         "🏁 Walter's run went quiet, no signal for 15 min (10 min, 4.0 km).")

    def test_a_message_nudge_is_posted_once(self):
        """QoS 1 and a kept session: a message can arrive twice."""
        fact = {"event": "message", "session": "B", "rider": "walter", "spot": "kihei",
                "started": T0, "last": T0 + 7300, "ended": None, "km": 1.0, "replay": None,
                "message": {"rider": "walter", "session": "B", "spot": "kihei", "id": "m2",
                            "t": T0 + 7300, "text": "Need help", "urgent": True,
                            "received": T0 + 7301, "replay": None,
                            "lat": 20.71234, "lon": -156.45678}}
        starts = live_runs.Starts(self.path)
        starts.msg_since = T0 - 60  # T0 is synthetic; a fresh Starts looks back from now
        with self.no_asking():
            for _ in range(2):
                starts.apply([fact], lambda c: self.posts.append(c["body"]), now=T0 + 7400)
        self.assertEqual(self.posts, [
            "🆘 Walter: Need help (12:28). Last position 20.71234, -156.45678. "
            f"Map: {live_runs.FOLLOW}?riders=walter"])

    def test_a_nudge_with_no_facts_asks_instead(self):
        starts = live_runs.Starts(self.path)
        with mock.patch.object(live_runs, "_call", lambda path: {"started": [], "messages": []}):
            starts.apply([None], lambda c: self.posts.append(c["body"]), now=T0)
        self.assertEqual(self.posts, [])


if __name__ == "__main__":
    unittest.main()
