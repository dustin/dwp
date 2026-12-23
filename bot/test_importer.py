"""The import queue and the importer (dwp #150).  cd bot && python3 -m unittest test_importer.py"""

import os
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import import_queue  # noqa: E402
import importer  # noqa: E402


class Spool(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.spool = self.dir.name
        self.gpx = os.path.join(self.spool, "in.gpx")
        with open(self.gpx, "w") as f:
            f.write("<gpx/>")
        p = mock.patch.object(import_queue, "SPOOL", self.spool)
        p.start()
        self.addCleanup(p.stop)

    def tearDown(self):
        self.dir.cleanup()

    def ask(self, rider="dustin", **req):
        return import_queue.submit(self.gpx, rider, "room", name="in.gpx", **req)


class QueueTest(Spool):
    def test_submit_take_finish(self):
        a, b = self.ask(foil="585"), self.ask("walter")
        self.assertLess(a, b)
        self.assertEqual([r["id"] for r in import_queue.pending()], [a, b])
        req, gpx = import_queue.take(a)
        self.assertEqual((req["rider"], req["foil"], req["taker"]), ("dustin", "585", os.getpid()))
        with open(gpx) as f:
            self.assertEqual(f.read(), "<gpx/>")
        self.assertIsNone(import_queue.take(a))  # one taker
        self.assertIsNone(import_queue.result(a))
        import_queue.finish(a, req, {"ok": True, "dwids": ["r1"]})
        r = import_queue.result(a)
        self.assertEqual((r["ok"], r["dwids"], r["foil"]), (True, ["r1"], "585"))
        self.assertNotIn("taker", r)
        self.assertFalse(os.path.exists(gpx))
        import_queue.published([a], False, "S3 away")
        self.assertEqual(import_queue.result(a)["published"], {"ok": False, "error": "S3 away"})
        self.assertEqual(import_queue.wait_published(a, timeout=1), {"ok": False, "error": "S3 away"})

    def test_a_crashed_taker_puts_it_back(self):
        a = self.ask()
        req, _ = import_queue.take(a)
        req["taker"] = 2 ** 22 + 12345  # no such process
        import_queue._write_json(os.path.join(self.spool, "work", f"{a}.json"), req)
        self.assertEqual(import_queue.requeue_stale(), [a])
        self.assertEqual([r["id"] for r in import_queue.pending()], [a])
        self.assertNotIn("taker", import_queue.pending()[0])
        # one still running stays
        import_queue.take(a)
        self.assertEqual(import_queue.requeue_stale(), [])

    def test_wait_imports_here_without_an_importer(self):
        a = self.ask()
        done = []
        r = import_queue.wait(a, lambda req, gpx: done.append(req["id"]) or {"ok": True, "dwids": ["x"]},
                              publish=lambda: (True, None))
        self.assertEqual(done, [a])
        self.assertEqual((r["ok"], r["published"]), (True, {"ok": True, "error": None}))

    def test_wait_leaves_it_to_a_running_importer(self):
        a = self.ask()
        import_queue.heartbeat()
        self.assertIsNone(import_queue.wait(a, lambda req, gpx: self.fail("imported here"), timeout=0.2, poll=0.05))

    def test_an_exception_is_a_failed_result(self):
        a = self.ask()

        def boom(req, gpx):
            raise RuntimeError("no duckdb")
        r = import_queue.process(a, boom)
        self.assertFalse(r["ok"])
        self.assertIn("no duckdb", r["why"])

    def test_notices_are_taken_once(self):
        import_queue.notice("one")
        import_queue.notice("two")
        self.assertEqual(import_queue.take_notices(), ["one", "two"])
        self.assertEqual(import_queue.take_notices(), [])

    def test_rider_lock_is_per_rider(self):
        order = []
        with import_queue.rider_lock("dustin"):
            t = threading.Thread(target=lambda: [import_queue.rider_lock("dustin").__enter__(), order.append("d2")])
            t.start()
            with import_queue.rider_lock("walter"):
                order.append("w")  # another rider isn't held up
            time.sleep(0.1)
            order.append("d1")
        t.join(2)
        self.assertEqual(order, ["w", "d1", "d2"])


class ImporterTest(Spool):
    def test_one_at_a_time_per_rider_riders_side_by_side(self):
        a1, a2, b1 = self.ask("dustin"), self.ask("dustin"), self.ask("walter")
        running, seen, gate = set(), [], threading.Event()

        def do(req, gpx):
            running.add(req["rider"])
            seen.append((req["id"], set(running)))
            gate.wait(2)
            running.discard(req["rider"])
            return {"ok": True, "dwids": [req["id"]]}
        published = []
        imp = importer.Importer(workers=2, do=do, publish=lambda: (published.append(1) or 0.1, None))
        first = imp.step()
        self.assertEqual(len(first), 2)  # dustin's first and walter's, not dustin's second
        time.sleep(0.1)
        self.assertEqual({i for i, _ in seen}, {a1, b1})
        self.assertEqual(imp.step(), [])  # both busy
        imp.publish_if_idle()
        self.assertEqual(published, [])  # not while importing
        gate.set()
        for t in first:
            t.join(2)
        for t in imp.step():  # now dustin's second
            t.join(2)
        self.assertEqual([i for i, _ in seen][-1], a2)
        imp.publish_if_idle()
        self.assertEqual(published, [1])  # once, for all three
        self.assertEqual({k: import_queue.result(k)["published"]["ok"] for k in (a1, a2, b1)},
                         {a1: True, a2: True, b1: True})

    def test_workers_limit(self):
        for r in ("a", "b", "c"):
            self.ask(r)
        gate = threading.Event()
        imp = importer.Importer(workers=1, do=lambda req, gpx: gate.wait(2) and {"ok": False})
        started = imp.step()
        self.assertEqual(len(started), 1)
        gate.set()
        started[0].join(2)

    def test_failures_dont_publish(self):
        self.ask()
        imp = importer.Importer(do=lambda req, gpx: {"ok": False, "why": "no points"},
                                publish=lambda: self.fail("published"))
        for t in imp.step():
            t.join(2)
        imp.publish_if_idle()


class DoImportTest(Spool):
    def setUp(self):
        super().setUp()
        self.calls = []

    def fake_run(self, outs):
        outs = iter(outs)

        def run(cmd, **kw):
            self.calls.append(cmd)
            return next(outs)
        return run

    def test_room_file(self):
        seen = iter([set(), {"r1"}])
        with mock.patch.object(importer, "run", self.fake_run([(True, "add-run: committed parse=1.5s db=2.0s")])), \
             mock.patch.object(importer, "runs", lambda r: next(seen)), \
             mock.patch.object(importer.originals, "keep_room_file") as keep:
            r = importer.do_import({"source": "room", "rider": "dustin", "foil": "585", "name": "x.gpx"}, self.gpx)
        self.assertEqual((r["ok"], r["dwids"], r["parse"], r["db"]), (True, ["r1"], 1.5, 2.0))
        self.assertEqual(self.calls[0][:3], ["./add-run", self.gpx, "585"])
        self.assertIn("--no-publish", self.calls[0])
        self.assertEqual(keep.call_args.args[:4], (self.gpx, "x.gpx", "dustin", "r1"))

    def test_foil_question(self):
        out = "Error: no foil matches 'zzz' for dustin"
        with mock.patch.object(importer, "run", self.fake_run([(False, out)])), \
             mock.patch.object(importer, "runs", lambda r: set()), \
             mock.patch.object(importer.originals, "keep_failed") as kept:
            r = importer.do_import({"source": "room", "rider": "dustin", "foil": "zzz"}, self.gpx)
        self.assertFalse(r["ok"])
        self.assertIn("no foil matches", r["foil_question"])
        kept.assert_called_once()

    def test_a_zip_falls_back_to_unknown_foil(self):
        seen = iter([set(), {"r1"}])
        with mock.patch.object(importer, "run", self.fake_run([(False, "Error: no foil from that beach"), (True, "")])), \
             mock.patch.object(importer, "runs", lambda r: next(seen)), \
             mock.patch.object(importer.originals, "keep_room_file"):
            r = importer.do_import({"source": "room", "rider": "dustin", "foil": "-", "unknown_foil_ok": True}, self.gpx)
        self.assertTrue(r["ok"] and r["unknown_foil"])
        self.assertEqual(self.calls[1][2:4], ["unknown", "--new-foil"])

    def test_write_conflict_tried_again(self):
        with mock.patch.object(importer, "run", self.fake_run([(False, "TransactionContext Error: Conflict on tuple"),
                                                               (True, "")])), \
             mock.patch.object(importer.time, "sleep"):
            self.assertEqual(importer.add_run(self.gpx, "585", None, "dustin"), (True, ""))
        self.assertEqual(len(self.calls), 2)

    def test_lost_file_is_recorded_not_kept_again(self):
        seen = iter([set(), {"r1"}])
        with mock.patch.object(importer, "run", self.fake_run([(True, "")])), \
             mock.patch.object(importer, "runs", lambda r: next(seen)), \
             mock.patch.object(importer.originals, "record") as rec, \
             mock.patch.object(importer.originals, "keep_room_file") as keep:
            importer.do_import({"source": "lost", "rider": "dustin", "sha": "s1", "foil": "unspecified"}, self.gpx)
        rec.assert_called_once_with([("s1", "dustin", "r1")])
        keep.assert_not_called()


if __name__ == "__main__":
    unittest.main()
