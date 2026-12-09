"""Tests for feed.py, the live feed held in memory:
python3 -m unittest live/test_feed.py

test_app_live.py covers app_live's own store; these cover the one dwp-api
now serves /v1/live from, and the observers that write behind it."""

import os
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_live as lv  # noqa: E402
import feed as fd  # noqa: E402
import run_events as rv  # noqa: E402
from test_app_uploads import link, signed  # noqa: E402
from test_run_events import NOW, Device  # noqa: E402

T0 = NOW.timestamp()
SID = "6B1D2C3E-1111-4222-8333-944455556666"


def batch(dev, pts, sid=SID, **kw):
    return signed(dev, {"session": sid, "spot": "maliko", "started": NOW.isoformat(),
                        "points": [{"t": T0 + i, "lat": 20.9 + i * 1e-4, "lon": -156.3, "spd": 5.0, "hr": 120}
                                   for i in pts], **kw})


class FeedTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "events.sqlite")
        self.db = rv.connect(self.path)
        self.a = Device()
        link(self.db, self.a, "dustin")
        self.f = fd.Feed()
        self.f.load(self.db, now=T0)  # so rider_for finds the link

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def post(self, dev, pts, now, **kw):
        """What dwp-api does with a batch, minus the observers."""
        body, sig = batch(dev, pts, **kw)
        b = lv.parse(body, sig, now=now)
        ses, edges = self.f.apply(b, self.f.rider_for(b.person))
        return ses, edges

    def test_a_batch_is_answered_from_memory(self):
        ses, edges = self.post(self.a, range(10), T0 + 10)
        self.assertEqual(ses.last, T0 + 9)
        self.assertEqual([e.kind for e in edges], [fd.STARTED])
        (r,) = self.f.snapshot(now=T0 + 10)["riders"]
        self.assertEqual((r["rider"], r["spot"], r["state"], len(r["points"])),
                         ("dustin", "maliko", "live", 10))
        self.assertEqual(r["points"][0][1:], [20.9, -156.3, 5.0, 120])

    def test_a_resend_does_not_duplicate(self):
        self.post(self.a, range(0, 10), T0 + 10)
        self.post(self.a, range(5, 30), T0 + 30)  # overlapping, as the app resends
        (r,) = self.f.snapshot(now=T0 + 31)["riders"]
        self.assertEqual(len(r["points"]), 30)

    def test_a_session_belongs_to_its_device(self):
        self.post(self.a, range(3), T0 + 3)
        with self.assertRaises(rv.Refused):
            self.post(Device(), range(3), T0 + 3)

    def test_a_run_cannot_become_an_escort(self):
        self.post(self.a, range(3), T0 + 3)
        with self.assertRaises(rv.Refused):
            self.post(self.a, [3], T0 + 3, escort={"label": "Boat"})

    def test_a_message_comes_back_and_is_listed(self):
        body, sig = batch(self.a, range(3), now=T0 + 3,
                          messages=[{"id": "M" * 8, "t": T0 + 1, "text": "Need help", "urgent": True}])
        b = lv.parse(body, sig, now=T0 + 3)
        ses, edges = self.f.apply(b, "dustin")
        self.assertEqual([e.kind for e in edges], [fd.STARTED, fd.MESSAGE])
        self.assertEqual(self.f.snapshot(now=T0 + 3)["riders"][0]["message"],
                         {"id": "M" * 8, "t": T0 + 1, "text": "Need help", "urgent": True})

    def test_the_log_gets_what_the_feed_has(self):
        self.post(self.a, range(10), T0 + 10)
        fd.persist(self.path)(self.f, fd.Tick())
        got = lv.live(self.db, now=T0 + 10)
        self.assertEqual([(r["rider"], len(r["points"])) for r in got["riders"]], [("dustin", 10)])

    def test_a_restart_rebuilds_the_feed(self):
        self.post(self.a, range(10), T0 + 10)
        fd.persist(self.path)(self.f, fd.Tick())
        again = fd.Feed()
        again.load(self.db, now=T0 + 10)
        self.assertEqual(again.snapshot(now=T0 + 10), self.f.snapshot(now=T0 + 10))

    def test_a_long_enough_run_is_a_went(self):
        # #71, inferred by an observer rather than by the request
        self.post(self.a, range(0, 60), T0 + 60)
        fd.persist(self.path)(self.f, fd.Tick())
        self.assertEqual(rv.mine(self.db, rv.person_of(self.a.key)[0], NOW), [])
        self.post(self.a, [rv.WENT_AFTER, rv.WENT_AFTER + 10], T0 + rv.WENT_AFTER + 10)
        self.post(self.a, [rv.WENT_AFTER + 20], T0 + rv.WENT_AFTER + 20)
        (due,) = [e for e in self.f.due(now=T0 + rv.WENT_AFTER + 20) if e.kind == fd.WENT_DUE]
        fd.went_observer(self.path)(self.f, due)
        fd.persist(self.path)(self.f, fd.Tick())
        self.assertEqual(rv.mine(self.db, rv.person_of(self.a.key)[0], NOW),
                         [{"run": "2026-12-01/maliko/08", "cmd": "went", "at": None, "score": None}])

    def test_an_escort_is_never_a_went(self):
        e = Device()
        self.post(e, [0, rv.WENT_AFTER], T0 + rv.WENT_AFTER, sid="E" * 36, escort={"label": "Boat"})
        self.assertEqual([x for x in self.f.due(now=T0 + rv.WENT_AFTER) if x.kind == fd.WENT_DUE], [])

    def test_a_gone_quiet_run_is_found_again(self):
        # level-triggered: the condition is of the state, so it comes back
        self.post(self.a, range(3), T0 + 3)
        due = [e.kind for e in self.f.due(now=T0 + 3 + lv.ACTIVE + 1)]
        self.assertIn(fd.QUIET, due)
        self.assertNotIn(fd.WENT_DUE, due)  # only three minutes of run

    def test_the_effects_thread_writes_behind_the_request(self):
        effects = fd.Effects(self.f, every=0.05)
        effects.on(fd.PERSIST, fd.persist(self.path))
        effects.start()
        try:
            body, sig = batch(self.a, range(10))
            b = lv.parse(body, sig, now=T0 + 10)
            _, edges = self.f.apply(b, "dustin")
            effects.post(edges)
            for _ in range(200):  # the log follows, without the request waiting
                if self.db.execute("SELECT count(*) FROM live_points").fetchone()[0] == 10:
                    break
                time.sleep(0.01)
            self.assertEqual(self.db.execute("SELECT count(*) FROM live_points").fetchone()[0], 10)
        finally:
            effects.halt()


if __name__ == "__main__":
    unittest.main()