"""run-events-sync's copy of dwp-api's other tables (dwp #179): paging by
key, and what it asks after."""

import importlib.machinery
import importlib.util
import json
import os
import sys
import unittest
import urllib.parse
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
loader = importlib.machinery.SourceFileLoader("run_events_sync", os.path.join(HERE, "run-events-sync"))
spec = importlib.util.spec_from_loader(loader.name, loader)
res = importlib.util.module_from_spec(spec)
loader.exec_module(res)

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


if __name__ == "__main__":
    unittest.main()
