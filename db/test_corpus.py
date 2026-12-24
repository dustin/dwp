"""testcases/runs/ (dwp #176) against the reference processing, db/corpus.py:
every run's stats come out of run-stats.sql as runs.json has them, a run's
stored trackpoints are what gpx_filter.py makes of its GPX, and
filtered/*.csv.gz (what the apps' GPX filters must match) is what
gpx_filter.py makes now. Needs the duckdb CLI; skipped without one.

    python3 -m unittest db/test_corpus.py
"""

import os
import shutil
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import corpus  # noqa: E402


@unittest.skipUnless(shutil.which("duckdb"), "no duckdb CLI")
@unittest.skipUnless(os.path.exists(os.path.join(corpus.CORPUS, "runs.json")), "no corpus")
class CorpusTest(unittest.TestCase):
    def test_runs_come_out_as_the_database_has_them(self):
        results = corpus.check()
        self.assertTrue(results, "no run in the corpus has trackpoints or a GPX")
        for dwid, diffs in results.items():
            with self.subTest(dwid):
                self.assertEqual(diffs, [])

    def test_filtered_is_what_gpx_filter_makes(self):
        runs, _ = corpus.load()
        for r in runs:
            path = os.path.join(corpus.CORPUS, "filtered", r["dwid"] + ".csv.gz")
            rows = corpus.filtered(r)
            if rows is None:
                continue
            with self.subTest(r["dwid"]):
                self.assertTrue(os.path.exists(path), "run db/corpus.py expect")
                want = [{c: ("" if v is None else str(v)) for c, v in row.items()} for row in rows]
                self.assertEqual(corpus.read_csv_gz(path), want, "run db/corpus.py expect")


if __name__ == "__main__":
    unittest.main()
