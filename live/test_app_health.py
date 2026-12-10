"""Tests for app_health.py:  python3 -m unittest live/test_app_health.py"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_health as hl  # noqa: E402
import run_events as rv  # noqa: E402
from test_app_uploads import link, signed  # noqa: E402
from test_run_events import NOW, Device  # noqa: E402

W = {"id": "8C1F0A6E-1111-4222-8333-944455556666", "start": "2026-12-09T16:00:00-10:00",
     "end": "2026-12-09T17:03:00-10:00", "source": "Workout",
     "extras": {"resting_hr": 52, "hr_recovery": 31, "active_kcal": 640.5, "effort": 7,
                "zones": [{"lower": None, "upper": 128, "seconds": 300},
                          {"lower": 128, "upper": 140, "seconds": 600},
                          {"lower": 140, "upper": None, "seconds": 2880}]}}


class HealthTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = rv.connect(os.path.join(self.dir.name, "events.sqlite"))
        self.a = Device()

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def send(self, *ws, dev=None):
        return hl.accept(self.db, *signed(dev or self.a, {"workouts": list(ws)}), now=NOW)

    def test_unlinked_refused(self):
        with self.assertRaisesRegex(rv.Refused, "linked"):
            self.send(W)

    def test_store_resend_and_change(self):
        link(self.db, self.a, "dustin")
        self.assertEqual(self.send(W), {"stored": [W["id"]]})
        got = hl.after(self.db, 0)
        self.assertEqual(len(got), 1)
        self.assertEqual(got[0]["rider"], "dustin")
        self.assertEqual(got[0]["extras"]["zones"][2]["seconds"], 2880)
        self.assertNotIn("water_temp_c", got[0]["extras"])
        seq = got[0]["seq"]
        self.send(W)  # the same again: no new change
        self.assertEqual(hl.after(self.db, seq), [])
        self.send({**W, "extras": {**W["extras"], "effort": 8}})
        got = hl.after(self.db, seq)
        self.assertEqual((len(got), got[0]["extras"]["effort"]), (1, 8))
        self.assertEqual(len(hl.after(self.db, 0)), 1)  # replaced, not added

    def test_refuses_bad(self):
        link(self.db, self.a, "dustin")
        for bad in ({**W, "id": "x"}, {**W, "end": W["start"]}, {**W, "start": "2026-12-09T16:00:00"},
                    {**W, "extras": {"resting_hr": 400}}, {**W, "extras": {"zones": ["z"]}},
                    {**W, "extras": {"effort": True}}):
            with self.assertRaises(rv.Refused):
                self.send(bad)
        self.assertEqual(hl.after(self.db, 0), [])


if __name__ == "__main__":
    unittest.main()
