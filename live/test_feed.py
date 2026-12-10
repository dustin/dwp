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


class FakeNudger:
    """Stands in for api_nudge.Nudger: it takes a kind and the facts, and
    moves on."""

    def __init__(self):
        self.nudged = []  # (kind, facts)

    def nudge(self, kind, facts=None):
        self.nudged.append((kind, facts))

    @property
    def kinds(self):
        return [k for k, _ in self.nudged]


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

    def test_a_gone_quiet_run_is_told_once(self):
        self.post(self.a, range(3), T0 + 3)
        due = [e.kind for e in self.f.due(now=T0 + 3 + lv.ACTIVE + 1)]
        self.assertIn(fd.QUIET, due)
        self.assertNotIn(fd.WENT_DUE, due)  # only three minutes of run
        self.assertEqual([e.kind for e in self.f.due(now=T0 + 300)], [])  # and it is still quiet

    def test_a_run_that_speaks_again_can_go_quiet_twice(self):
        self.post(self.a, range(3), T0 + 3)
        self.f.due(now=T0 + 3 + lv.ACTIVE + 1)
        self.post(self.a, range(3, 6), T0 + 70)  # it spoke again
        self.assertEqual([e.kind for e in self.f.due(now=T0 + 5 + lv.ACTIVE - 1)], [])
        self.assertIn(fd.QUIET, [e.kind for e in self.f.due(now=T0 + 5 + lv.ACTIVE + 1)])

    def test_the_bot_can_ask_what_started(self):
        self.post(self.a, range(10), T0 + 10)
        got = self.f.started(T0 - 1)
        self.assertEqual([(s["rider"], s["session"], s["spot"], round(s["km"], 1)) for s in got],
                         [("dustin", SID, "maliko", 0.1)])
        self.assertEqual(self.f.started(T0 + 30), [])  # heard from before `since`
        e = Device()
        self.post(e, [0], T0 + 1, sid="E" * 36, escort={"label": "Boat"})
        self.assertEqual([s["rider"] for s in self.f.started(T0 - 1)], ["dustin"])  # escorts aside

    def test_the_bot_can_ask_what_was_said(self):
        body, sig = batch(self.a, range(3), messages=[
            {"id": "M" * 8, "t": T0 + 1, "text": "Need help", "urgent": True}])
        b = lv.parse(body, sig, now=T0 + 3)
        self.f.apply(b, "dustin")
        (m,) = self.f.messages(T0 - 1)
        self.assertEqual((m["rider"], m["id"], m["text"], m["urgent"], m["after_urgent"]),
                         ("dustin", "M" * 8, "Need help", True, False))
        self.assertEqual((m["lat"], m["lon"]), (20.9 + 1e-4, -156.3))  # the point before it
        self.assertEqual(self.f.messages(T0 + 99), [])

    def test_a_message_fact_carries_what_the_bot_says(self):
        """bot/live_runs.said() reads these, and nothing else ties the two
        halves together."""
        body, sig = batch(self.a, range(3), messages=[
            {"id": "M" * 8, "t": T0 + 1, "text": "Need help", "urgent": True}])
        b = lv.parse(body, sig, now=T0 + 3)
        _, edges = self.f.apply(b, "dustin")
        (edge,) = [e for e in edges if e.kind == fd.MESSAGE]
        fact = self.f.facts(edge)["message"]
        self.assertEqual((fact["rider"], fact["text"], fact["urgent"], fact["received"],
                          fact["lat"], fact["lon"], fact["replay"]),
                         ("dustin", "Need help", True, T0 + 3, 20.9 + 1e-4, -156.3, None))

    def test_the_nudge_is_an_observation(self):
        n = FakeNudger()
        effects = fd.Effects(self.f, every=0.05)
        effects.on(fd.STARTED, fd.nudge_observer(n))
        effects.start()
        try:
            body, sig = batch(self.a, range(3))
            b = lv.parse(body, sig, now=T0 + 3)
            _, edges = self.f.apply(b, "dustin")
            effects.post(edges)  # the request posts and moves on
            for _ in range(200):
                if n.kinds:
                    break
                time.sleep(0.01)
            self.assertEqual(n.kinds, ["live"])
            (_, facts), = n.nudged  # the run's facts ride along, not just a stamp
            self.assertEqual((facts["event"], facts["rider"], facts["session"]),
                             ("started", "dustin", SID))
        finally:
            effects.halt()

    def test_an_escort_carries_itself_and_does_not_nudge(self):
        n = FakeNudger()
        body, sig = batch(Device(), [0], sid="E" * 36, escort={"label": "Boat"})
        b = lv.parse(body, sig, now=T0 + 1)
        _, edges = self.f.apply(b, self.f.rider_for(b.person))
        self.assertEqual([e.kind for e in edges], [fd.STARTED])
        self.assertIsNotNone(edges[0].escort)  # carried, so the observer can tell
        fd.nudge_observer(n)(self.f, edges[0])
        self.assertEqual(n.kinds, [])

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

    def test_a_batch_during_the_write_is_not_lost(self):
        """What a write takes is handed over in one step: a batch applied
        while it runs is written by the next tick, not cleared unwritten."""
        self.post(self.a, range(10), T0 + 10)
        taken = self.f.take()
        self.post(self.a, range(10, 20), T0 + 20)  # arrives mid-write
        self.assertEqual(len(taken[0][2]["points"]), 10)
        fd.persist(self.path)(self.f, fd.Tick())
        self.assertEqual(self.db.execute("SELECT count(*) FROM live_points").fetchone()[0], 10)

    def test_a_failed_write_goes_again(self):
        self.post(self.a, range(10), T0 + 10)
        (sid, _, pend), = self.f.take()
        self.post(self.a, range(10, 12), T0 + 12)
        self.f.untake(sid, pend)
        fd.persist(self.path)(self.f, fd.Tick())
        self.assertEqual(self.db.execute("SELECT count(*) FROM live_points").fetchone()[0], 12)

    def test_an_idle_tick_writes_nothing(self):
        self.post(self.a, range(3), T0 + 3)
        fd.persist(self.path)(self.f, fd.Tick())
        again = fd.Feed()
        again.load(self.db, now=T0 + 3)
        self.assertEqual(again.take(), [])  # a restart has nothing to rewrite

    def test_old_sessions_are_pruned(self):
        self.post(self.a, range(3), T0 + 3)
        fd.persist(self.path, prune_every=0)(self.f, fd.Tick())
        self.f.prune(now=T0 + lv.LIVE_KEEP + 10)
        self.assertEqual(self.f.sessions, {})

    def test_a_new_link_names_the_next_run(self):
        b = Device()
        self.assertNotEqual(self.f.rider_for(rv.person_of(b.key)[0]), "walter")
        link(self.db, b, "walter")
        self.f.load_riders(self.db)
        self.assertEqual(self.f.rider_for(rv.person_of(b.key)[0]), "walter")

    def test_a_replay_is_never_a_went(self):
        body, sig = batch(self.a, [0, rv.WENT_AFTER])
        b = lv.parse(body, sig, now=T0 + rv.WENT_AFTER)
        self.f.apply(b._replace(person="replay"), "dustin", replay=("gpx:x.gpx", T0 - 86400))
        self.assertEqual([x for x in self.f.due(now=T0 + rv.WENT_AFTER) if x.kind == fd.WENT_DUE], [])

    def test_a_stream_gets_each_batch_by_arrival(self):
        """seq follows batches, not point times: a batch catching up on
        older points still reaches a stream that has seen later ones."""
        self.post(self.a, range(10, 20), T0 + 20)
        snap = self.f.snapshot(seq=0, now=T0 + 20)
        self.assertEqual(len(snap["riders"][0]["points"]), 10)
        self.post(self.a, range(0, 5), T0 + 21)  # the outbox catching up
        late = self.f.snapshot(seq=snap["seq"], now=T0 + 21)
        self.assertEqual([p[0] for p in late["riders"][0]["points"]], [T0 + i for i in range(5)])
        quiet = self.f.snapshot(seq=late["seq"], now=T0 + 22)
        self.assertEqual(([r["rider"] for r in quiet["riders"]], quiet["riders"][0]["points"]), (["dustin"], []))

    def test_wait_wakes_on_a_batch(self):
        import threading
        seq = self.f.seq
        got = []
        t = threading.Thread(target=lambda: got.append(self.f.wait(seq, 5)))
        t.start()
        self.post(self.a, range(3), T0 + 3)
        t.join(2)
        self.assertEqual(got, [seq + 1])
        self.assertEqual(self.f.wait(self.f.seq, 0.01), self.f.seq)  # nothing new: times out

    def test_written_is_told_only_after_a_write(self):
        told = []
        observer = fd.persist(self.path, written=lambda: told.append(1))
        observer(self.f, fd.Tick())
        self.assertEqual(told, [])  # nothing pending
        self.post(self.a, range(3), T0 + 3)
        observer(self.f, fd.Tick())
        self.assertEqual(told, [1])
        self.assertEqual(self.db.execute("SELECT count(*) FROM live_points").fetchone()[0], 3)


if __name__ == "__main__":
    unittest.main()