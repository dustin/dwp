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

    def test_rules_coast_gives_the_stored_nearest_land(self):
        """The coastline in rules.json.gz (what the apps get) finds each
        stored point's nearest land, as nearest_land.py did on import."""
        import nearest_land
        rules = corpus.load_rules()
        coast = nearest_land.Coast([[list(zip(r[0::2], r[1::2])) for r in rings] for rings in rules["coast"]])
        runs, _ = corpus.load()
        n = 0
        for r in runs:
            for p in corpus.stored_points(r) or []:
                if p["lat"] is None:
                    continue
                self.assertEqual(coast.nearest(p["lat"], p["lon"]), (p["nearest_land_lat"], p["nearest_land_lon"]))
                n += 1
        self.assertGreater(n, 0)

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


@unittest.skipUnless(os.path.exists(os.path.join(corpus.CORPUS, "filter-cases.json")), "no corpus")
class FilterCasesTest(unittest.TestCase):
    """filter-cases/*.csv.gz (dwp #211) is what gpx_filter.py makes now."""

    def test_filter_cases_are_what_gpx_filter_makes(self):
        cases = corpus.filter_cases()
        self.assertTrue(cases)
        for c in cases:
            with self.subTest(c["name"]):
                path = os.path.join(corpus.CORPUS, "filter-cases", c["name"] + ".csv.gz")
                self.assertTrue(os.path.exists(path), "run db/corpus.py expect")
                want = [{k: ("" if v is None else str(v)) for k, v in row.items()}
                        for row in corpus.filter_case(c["name"])]
                self.assertEqual(corpus.read_csv_gz(path), want, "run db/corpus.py expect")


if __name__ == "__main__":
    unittest.main()
