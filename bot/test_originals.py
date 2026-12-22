"""Every imported GPX kept in the archive, and room runs the database lost
imported again from it (dwp #123).  cd bot && python3 -m unittest test_originals.py"""

import json
import os
import sys
import threading
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import originals  # noqa: E402


class Fake:
    """rclone over a dict of path -> bytes."""

    def __init__(self, files=None):
        self.files = dict(files or {})

    def __call__(self, *args, data=None):
        cmd = args[0]
        if cmd == "copyto":
            src, dst = args[1], args[2]
            if src.startswith("s3:"):
                if src not in self.files:
                    return False, b"", "not found"
                with open(dst, "wb") as f:
                    f.write(self.files[src])
            else:
                with open(src, "rb") as f:
                    self.files[dst] = f.read()
            return True, b"", ""
        if cmd == "rcat":
            self.files[args[1]] = data
            return True, b"", ""
        if cmd == "cat":
            return (args[1] in self.files), self.files.get(args[1], b""), ""
        if cmd == "lsjson":
            root = args[-1]
            return True, json.dumps([{"Path": k[len(root):]} for k in self.files
                                     if k.startswith(root) and k.endswith(".json")]).encode(), ""
        raise AssertionError(cmd)


ARCHIVE = "s3:bk/dwp-originals"


@mock.patch.dict(os.environ, {"DWP_ORIGINALS": ARCHIVE + "/"})
class OriginalsTest(unittest.TestCase):
    def test_keep_writes_file_and_sidecar(self):
        fake = Fake()
        with mock.patch.object(originals, "_rclone", fake):
            p = os.path.join(os.path.dirname(__file__), "test_originals.py")
            meta = originals.sidecar("walter", "app", "r.gpx", {"id": "r1", "foil": "Axis 1180", "board": None})
            self.assertTrue(originals.keep(p, "app", "u1", meta))
        self.assertIn(f"{ARCHIVE}/app/walter/u1.gpx", fake.files)
        side = json.loads(fake.files[f"{ARCHIVE}/app/walter/u1.json"])
        self.assertEqual((side["run"], side["foil"], side["board"]), ("r1", "Axis 1180", None))

    def test_keep_failure_is_said_not_raised(self):
        said = []
        with mock.patch.object(originals, "_rclone", return_value=(False, b"", "denied")):
            self.assertFalse(originals.keep(__file__, "matrix", "abc", {"rider": "dustin", "name": "x.gpx"}, said.append))
        self.assertEqual(len(said), 1)

    def test_no_archive_keeps_nothing(self):
        with mock.patch.dict(os.environ, {"DWP_ORIGINALS": ""}), mock.patch.object(originals, "_rclone") as rc:
            self.assertTrue(originals.keep(__file__, "app", "u1", {"rider": "dustin"}))
        rc.assert_not_called()

    def test_record_sql(self):
        sql = originals.record_sql([("ab", "dustin", "r1"), ("cd", "walt'er", None)])
        self.assertIn("('ab', 'dustin', 'r1'::uuid, now())", sql)
        self.assertIn("('cd', 'walt''er', null, now())", sql)

    def test_lost(self):
        files = [("dustin", "a"), ("dustin", "b"), ("dustin", "c"), ("dustin", "d")]
        metas = {"a": {"run": "r1"}, "b": {"run": "r2"}, "c": {"run": None}}
        for m in metas.values():
            m["imported"] = "2026-12-23T00:00:00+00:00"
        rec, again = originals.lost(files, recorded={"d"}, present={"r1"}, metas=metas, since=0)
        self.assertEqual(rec, [("a", "dustin", "r1"), ("c", "dustin", None)])
        self.assertEqual([s for _, s, _ in again], ["b"])

    def test_lost_before_any_record_is_only_recorded(self):
        # Archived while the bot had no matrix_imports to record in: the run
        # may have been deleted on purpose since, so it's not brought back.
        metas = {"a": {"run": "r1", "imported": "2026-12-22T18:00:00+00:00"},
                 "b": {"run": "r2", "imported": "2026-12-22T20:00:00+00:00"},
                 "c": {"run": "r3"}}
        files = [("dustin", "a"), ("dustin", "b"), ("dustin", "c")]
        rec, again = originals.lost(files, set(), set(), metas, since=None)
        self.assertEqual([s for s, _, _ in rec], ["a", "b", "c"])
        self.assertEqual(again, [])
        first = originals.imported_at({"imported": "2026-12-22T19:00:00+00:00"})
        rec, again = originals.lost(files, set(), set(), metas, since=first)
        self.assertEqual([s for s, _, _ in rec], ["a", "c"])
        self.assertEqual([s for _, s, _ in again], ["b"])

    def test_keep_failed(self):
        fake = Fake()
        with mock.patch.object(originals, "_rclone", fake):
            originals.keep_failed(__file__, "bad.gpx", "dustin", "Error: no points")
        key = originals.sha256(__file__)
        self.assertIn(f"{ARCHIVE}/failed/dustin/{key}.gpx", fake.files)
        side = json.loads(fake.files[f"{ARCHIVE}/failed/dustin/{key}.json"])
        self.assertEqual((side["source"], side["run"], side["error"]), ("failed", None, "Error: no points"))

    def test_find_lost_imports_again_from_the_archive(self):
        meta = {"rider": "dustin", "name": "x.gpx", "foil": "Axis 1180", "board": None, "activity": "", "run": "r9",
                "imported": "2026-12-23T00:00:00+00:00"}
        fake = Fake({f"{ARCHIVE}/matrix/dustin/s1.gpx": b"<gpx/>", f"{ARCHIVE}/matrix/dustin/s1.json": json.dumps(meta).encode()})
        runs_seen = iter([set(), {"n1"}])
        calls, said, published = [], [], []

        def run(cmd, cwd=None):
            calls.append(cmd)
            return True, ""

        cmd = lambda path, foil, board, rider, publish, activity: ["add-run", foil, board]  # noqa: E731
        with mock.patch.object(originals, "_rclone", fake), mock.patch.object(originals, "run", run), \
             mock.patch.object(originals, "query", side_effect=[[], [{"t": 0}], []]), \
             mock.patch.object(originals, "runs", lambda r: next(runs_seen)):
            originals.find_lost(cmd, lambda: published.append(1), threading.Lock(), said.append)
        self.assertIn(["add-run", "Axis 1180", "unspecified"], calls)
        self.assertIn("('s1', 'dustin', 'n1'::uuid", calls[-1][-1])
        self.assertEqual(published, [1])
        self.assertIn("Dustin x.gpx", said[0])

    def test_find_lost_leaves_recorded_alone(self):
        fake = Fake({f"{ARCHIVE}/matrix/dustin/s1.json": b"{}"})
        with mock.patch.object(originals, "_rclone", fake), mock.patch.object(originals, "run", return_value=(True, "")) as rn, \
             mock.patch.object(originals, "query", side_effect=[[{"sha256": "s1"}]]):
            originals.find_lost(None, None, threading.Lock())
        self.assertEqual(len(rn.call_args_list), 1)  # the write probe only

    def test_find_lost_read_only_does_nothing(self):
        with mock.patch.object(originals, "run", return_value=(False, "read-only")), \
             mock.patch.object(originals, "_rclone") as rc:
            originals.find_lost(None, None, threading.Lock())
        rc.assert_not_called()


if __name__ == "__main__":
    unittest.main()
