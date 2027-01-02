"""motion-sync (dwp #265): each complete capture is read by the database
from dwp-api, and only then dropped there."""

import importlib.machinery
import importlib.util
import os
import sys
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
loader = importlib.machinery.SourceFileLoader("motion_sync", os.path.join(HERE, "motion-sync"))
spec = importlib.util.spec_from_loader(loader.name, loader)
ms = importlib.util.module_from_spec(spec)
loader.exec_module(ms)

CAP = {"upload": "0F6C2A4E-1111-4111-8111-922233334444", "rider": "dustin", "device": "ab" * 16,
       "bytes": 1234, "parts": 1, "offered": 1798852000.5, "complete": 1798852100.25}


class MotionSyncTest(unittest.TestCase):
    def test_load_sql_reads_from_the_api_in_one_transaction(self):
        with mock.patch.object(ms, "API", "http://aws1:8485"):
            sql = ms.load_sql(CAP, "tok'en")
        self.assertIn("'Bearer tok''en'", sql)
        self.assertIn("scope 'http://aws1:8485/backend/motion/'", sql)
        self.assertIn(f"read_csv('http://aws1:8485/backend/motion/{CAP['upload']}/file', compression = 'gzip'", sql)
        self.assertLess(sql.index("begin transaction"), sql.index("delete from motion_samples"))
        self.assertLess(sql.index("insert into motion_samples"), sql.index("insert or replace into motion_captures"))
        self.assertTrue(sql.strip().endswith("commit;"))

    def test_done_only_after_the_load(self):
        order = []
        with mock.patch.object(ms, "API", "http://aws1:8485"), \
             mock.patch.dict(os.environ, {"DWP_API_TOKEN_FILE": __file__}), \
             mock.patch("builtins.open", mock.mock_open(read_data="tok")), \
             mock.patch.object(ms, "duckdb", side_effect=lambda sql, **k: order.append("load") or ([{"n": 2}] if k.get("json_out") else None)), \
             mock.patch.object(ms, "call", side_effect=lambda path, tok, method="GET": order.append(f"{method} {path}") or {"captures": [CAP]}):
            ms.main()
        self.assertEqual(order, ["load", "GET /backend/motion", "load", f"POST /backend/motion/{CAP['upload']}/done"])

    def test_nothing_without_the_tables(self):
        with mock.patch.object(ms, "API", "http://aws1:8485"), \
             mock.patch.dict(os.environ, {"DWP_API_TOKEN_FILE": __file__}), \
             mock.patch("builtins.open", mock.mock_open(read_data="tok")), \
             mock.patch.object(ms, "duckdb", return_value=[{"n": 0}]), \
             mock.patch.object(ms, "call") as call:
            ms.main()
        call.assert_not_called()


if __name__ == "__main__":
    unittest.main()
