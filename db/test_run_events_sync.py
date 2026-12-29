"""run-events-sync's copy of dwp-api's other tables (dwp #179): paging by
key, and what it asks after."""

import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import urllib.parse
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
loader = importlib.machinery.SourceFileLoader("run_events_sync", os.path.join(HERE, "run-events-sync"))
spec = importlib.util.spec_from_loader(loader.name, loader)
res = importlib.util.module_from_spec(spec)
loader.exec_module(res)
from dwp_publish import last_json  # noqa: E402

POINTS = next(t for t in res.TABLES if t[0] == "live_points")


class CopyTableTest(unittest.TestCase):
    def test_pages_after_the_last_key(self):
        asked, sql = [], []
        pages = [{"rows": [{"session": "s", "t": 1.0, "lat": 20.9, "lon": -156.2, "got": 5.5},
                           {"session": "s", "t": 2.0, "lat": 20.9, "lon": -156.2, "got": 5.5}], "limit": 2},
                 {"rows": [], "limit": 2}]

        def get(path, token):
            asked.append(path)
            return pages[len(asked) - 1]

        def duckdb(q, json_out=False, what=None):
            sql.append(q)
            return [{"got": 5.0, "session": "r", "t": 9.0}] if json_out else None

        with mock.patch.object(res, "get", get), mock.patch.object(res, "duckdb", duckdb):
            self.assertEqual(res.copy_table("tok", *POINTS), 2)
        after = [json.loads(urllib.parse.unquote(p.split("after=")[1])) for p in asked]
        self.assertEqual(after, [[5.0, "r", 9.0], [5.5, "s", 2.0]])
        self.assertIn("insert or replace into live_points by name", sql[1])

    def test_a_whole_table_comes_once(self):
        whole = next(t for t in res.TABLES if t[0] == "push_devices")
        with mock.patch.object(res, "get", return_value={"rows": [{"device": "d", "started": 1}], "limit": 1000}) as g, \
                mock.patch.object(res, "duckdb") as d:
            self.assertEqual(res.copy_table("tok", *whole), 1)
        self.assertEqual(g.call_count, 1)
        self.assertNotIn("after=", g.call_args[0][0])
        self.assertIn("true", d.call_args[0][0])  # started as a flag


@unittest.skipUnless(shutil.which("duckdb"), "no duckdb CLI")
class StoredTypesTest(unittest.TestCase):
    """What dwp-api sends goes in as the schema's types, and what's asked
    after never runs ahead of what dwp-api has."""

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = os.path.join(self.dir.name, "t.duckdb")
        with open(os.path.join(HERE, "schema.sql")) as fh:
            self.duckdb(fh.read())

    def tearDown(self):
        self.dir.cleanup()

    def duckdb(self, sql, json_out=False, what=None):
        r = subprocess.run(["duckdb", "-no-agent", self.db, "-bail"] + (["-json"] if json_out else []),
                           input=sql, capture_output=True, text=True)
        if r.returncode != 0 or "Error" in r.stderr:
            raise RuntimeError(r.stderr)
        if json_out:
            out = r.stdout.strip()
            return last_json(out) if out else []
        return None

    def copy(self, name, rows):
        table = next(t for t in res.TABLES if t[0] == name)
        asked = []

        def get(path, token):
            asked.append(path)
            return {"rows": rows if len(asked) == 1 else [], "limit": len(rows) or 1}

        with mock.patch.object(res, "get", get), mock.patch.object(res, "duckdb", self.duckdb):
            res.copy_table("tok", *table)
        return [json.loads(urllib.parse.unquote(p.split("after=")[1])) if "after=" in p else None
                for p in asked]

    def test_live_sessions(self):
        changed = (2461038.9 - 2440587.5) * 86400.0  # dwp-api's clock: float noise in the last bits
        base = {"device": "d", "rider": "dustin", "spot": "kihei", "last": 1797377500.0,
                "foil": None, "board": None, "dest": None, "dest_lat": None, "dest_lon": None, "dest_seq": None,
                "dest_at": None, "escort": None, "escort_label": None, "emoji": None, "stopped": None,
                "changed_at": changed}
        self.copy("live_sessions", [
            {**base, "id": "a", "started": 1797377400.25, "ended": 1797380000.0, "went": 0,
             "escort_for": None, "downwind": 0},
            {**base, "id": "b", "started": 1797377400.0, "ended": None, "went": 42,
             "escort_for": '["walter", "apphia"]', "downwind": None}])
        got = self.duckdb("select id, epoch(started) as started, went_event, downwind, escort_for, "
                          "typeof(changed) as t from live_sessions order by id;", json_out=True)
        self.assertEqual(got, [
            {"id": "a", "started": 1797377400.25, "went_event": None, "downwind": False, "escort_for": None,
             "t": "TIMESTAMP WITH TIME ZONE"},
            {"id": "b", "started": 1797377400.0, "went_event": 42, "downwind": None,
             "escort_for": ["walter", "apphia"], "t": "TIMESTAMP WITH TIME ZONE"}])
        # the next run asks after a moment just before dwp-api's own
        after = self.copy("live_sessions", [])[0]
        self.assertLess(after[0], changed)
        self.assertGreater(after[0], changed - 0.00001)
        self.assertEqual(after[1], "b")

    def test_hints_records_asks(self):
        self.copy("live_hints", [{"session": "s", "id": "h", "t": 1797377400.5, "kind": "wider", "text": None,
                                  "to_riders": '["walter"]', "lat": 20.9, "lon": -156.4, "extra": "{}",
                                  "received": 1797377401.0, "stored": 1797377401.0}])
        self.copy("records", [{"id": 1, "kind": "rating", "stamp": "2026-12-15T23:30:00.000Z",
                               "received": 1797377401.0, "body": "{}"}])
        self.copy("push_asks", [{"device": "d", "rider": "walter", "minutes": 10, "day": "2026-12-15", "fired": ""}])
        self.assertEqual(self.duckdb("select to_riders, epoch(t) as t from live_hints;", json_out=True),
                         [{"to_riders": ["walter"], "t": 1797377400.5}])
        self.assertEqual(self.duckdb("select epoch(ts) as ts from conditions_rating;", json_out=True),
                         [{"ts": 1797377400.0}])
        self.assertEqual(self.duckdb("select day::varchar as day, fired from push_asks;", json_out=True),
                         [{"day": "2026-12-15", "fired": None}])


if __name__ == "__main__":
    unittest.main()
