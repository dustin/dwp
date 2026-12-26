"""Tests for export's pure parts:  python3 -m unittest db/test_export.py"""

import importlib.machinery
import importlib.util
import os
import unittest
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
_loader = importlib.machinery.SourceFileLoader("export", os.path.join(HERE, "export"))
_spec = importlib.util.spec_from_loader("export", _loader)
ex = importlib.util.module_from_spec(_spec)
_loader.exec_module(ex)

T = 1762128000  # 2025-11-02 14:00 HST


class ExportTest(unittest.TestCase):
    def test_slug(self):
        self.assertEqual(ex.slug("Kanahā"), "Kanaha")
        self.assertEqual(ex.slug("Ma'alaea Harbor"), "Ma-alaea-Harbor")
        self.assertEqual(ex.slug(None), "run")

    def test_gpx_names_by_hst_and_unique(self):
        runs = [{"id": 1, "ts": T, "start_beach": "Maliko", "start_region": "North"},
                {"id": 2, "ts": T, "start_beach": "Maliko", "start_region": "North"},
                {"id": 3, "ts": T, "start_beach": None, "start_region": None}]
        self.assertEqual(ex.gpx_names(runs), {1: "gpx/2025/20251102-1400-Maliko.gpx",
                                              2: "gpx/2025/20251102-1400-Maliko-2.gpx",
                                              3: "gpx/2025/20251102-1400-run.gpx"})

    def test_gpx_is_well_formed(self):
        run = {"ts": T, "start_beach": "Maliko", "end_beach": "Kanahā & co", "name": None,
               "activity": "sup_foil", "downwind": True}
        doc = ex.gpx_start(run) + ex.trkpt(T + 0.25, 20.9, -156.3, 120) + ex.trkpt(T + 1, 20.9, -156.3, None) + ex.GPX_END
        root = ET.fromstring(doc.encode())
        ns = {"g": "http://www.topografix.com/GPX/1/1"}
        pts = root.findall(".//g:trkpt", ns)
        self.assertEqual(len(pts), 2)
        self.assertEqual(pts[0].find("g:time", ns).text, "2025-11-03T00:00:00.250Z")
        self.assertEqual(pts[1].find("g:time", ns).text, "2025-11-03T00:00:01Z")
        self.assertEqual(root.find(".//g:trk/g:name", ns).text, "Maliko → Kanahā & co")
        # The run's activity, so re-importing reads it back (dwp #98).
        self.assertEqual(root.find(".//g:trk/g:type", ns).text, "sup_foil")

    def test_pins_are_waypoints(self):
        """Pins as shown go in as waypoints (dwp #192) that the importer reads back."""
        import tempfile
        import recorder
        run = {"ts": T, "start_beach": "Maliko", "end_beach": "Kahului", "name": None, "activity": "sup_foil"}
        pins = [{"t": T + 60, "lat": 20.91, "lon": -156.31, "name": "Marked 14:01:00", "note": "Big <set>", "added": False},
                {"t": T + 90.5, "lat": 20.92, "lon": -156.32, "name": None, "note": None, "added": True, "icon": "🐢",
                 "description": "A turtle, then two"}]
        doc = ex.gpx_start(run, pins) + ex.trkpt(T + 60, 20.91, -156.31, None) + ex.GPX_END
        ns = {"g": "http://www.topografix.com/GPX/1/1"}
        root = ET.fromstring(doc.encode())
        self.assertEqual([w.findtext("g:desc", None, ns) for w in root.findall("g:wpt", ns)], ["Big <set>", "A turtle, then two"])
        self.assertEqual([w.findtext("g:sym", None, ns) for w in root.findall("g:wpt", ns)], [None, "🐢"])
        with tempfile.NamedTemporaryFile("w", suffix=".gpx", delete=False) as f:
            f.write(doc)
        try:
            self.assertEqual(recorder.pins(f.name), [("2025-11-03T00:01:00Z", 20.91, -156.31, "Big <set>"),
                                                     ("2025-11-03T00:01:30.500Z", 20.92, -156.32, "🐢 Added pin")])
        finally:
            os.unlink(f.name)

    def test_optional_tables_left_out_when_missing(self):
        names = [n for n, _ in ex.tables_for({"dwlist", "run_recorder"})]
        self.assertIn("recorder", names)
        self.assertIn("runs", names)
        for n in ("course_lines", "app_uploads", "room_imports", "edits", "live_points", "upload_log"):
            self.assertNotIn(n, names)
        everything = set(ex.OPTIONAL.values())
        self.assertEqual(len(ex.tables_for(everything)), len(ex.TABLES))

    def test_no_archive_no_originals(self):
        from unittest import mock
        with mock.patch.dict(os.environ, {"DWP_ORIGINALS": ""}), mock.patch.object(ex.subprocess, "run") as rn:
            self.assertEqual(ex.originals("dustin", "/nonexistent"), [])
        rn.assert_not_called()

    def test_readme_is_html(self):
        from datetime import datetime
        from html.parser import HTMLParser
        one = {"runs": 2, "first": "2025-01-01", "last": "2025-11-02", "km": 30.5, "foil_km": 25.0,
               "hours": 2.0, "foil_hours": 1.5, "top_kmh": 31.2, "best_km_kmh": 24.0,
               "longest_flight_km": 3.25, "avg_foiling_hr": None, "points": 9000, "app_events": 3}
        gear = {"foil": [{"name": "ART 999 <v2>", "runs": 2, "km": 30.5, "first": "2025-01-01", "last": "2025-11-02"}],
                "board": [{"name": "unknown", "runs": 2, "km": 30.5, "first": "2025-01-01", "last": "2025-11-02"}]}
        doc = ex.readme("apphia", "Apphia", one, [{"year": 2025, "runs": 2, "km": 30.5, "foil_km": 25.0}], gear,
                        [{"start": "Maliko", "finish": "Kanahā", "runs": 2, "km": 30.5}], 2, datetime(2025, 11, 3, 8, 0))
        self.assertIn("ART 999 &lt;v2&gt;", doc)
        self.assertIn("apphia.duckdb", doc)
        for what in ("course_sec", "recorder", "originals/", "course-lines.geojson", "room_imports"):
            self.assertIn(what, doc)
        self.assertNotIn("&lt;rider&gt;", doc)
        HTMLParser().feed(doc)

    def test_runs_csv_points_at_gpx(self):
        import csv
        rows = [{"id": 1, "ts": T, "foil": "ART 999", "name": None, "tags": ["a"]},
                {"id": 2, "ts": T + 60, "foil": "Orca, 685", "name": "x", "tags": []}]
        real, ex.local = ex.local, lambda db, sql: rows
        try:
            got = list(csv.reader(ex.runs_csv("db", {"1": "gpx/a.gpx", "2": "gpx/b.gpx"}, {"1"}).splitlines()))
        finally:
            ex.local = real
        self.assertEqual(got, [["gpx", "id", "ts", "foil", "name", "tags"],
                               ["gpx/a.gpx", "1", str(T), "ART 999", "", '["a"]'],
                               ["", "2", str(T + 60), "Orca, 685", "x", "[]"]])

    def test_non_downwind_run_listed_but_not_counted(self):
        # A wing run that wasn't a downwinder (dwp #98): runs.csv and the
        # GPX files carry every run, the README's numbers only the
        # downwinds.
        import csv
        rows = [{"id": 1, "ts": T, "foil": "ART 999", "name": None, "tags": [],
                 "activity": "sup_foil", "downwind": True},
                {"id": 2, "ts": T + 60, "foil": None, "name": "wing", "tags": [],
                 "activity": "wing", "downwind": False}]
        real, ex.local = ex.local, lambda db, sql: rows
        try:
            got = list(csv.reader(ex.runs_csv("db", {"1": "gpx/a.gpx", "2": "gpx/b.gpx"},
                                              {"1", "2"}).splitlines()))
        finally:
            ex.local = real
        self.assertEqual([r[1] for r in got[1:]], ["1", "2"])  # both runs are listed
        self.assertEqual(got[0][-2:], ["activity", "downwind"])
        self.assertEqual(got[2][-2:], ["wing", "False"])

        seen = []

        def fake(db, sql):
            seen.append(sql)
            if "from trackpoints" in sql:
                return [{"n": 0}]
            if "from app_events" in sql:
                return [{"n": 0}]
            if "order by runs desc" in sql:
                return []  # gear and ends
            if "group by 1 order by 1" in sql:
                return []  # years
            return [{"runs": 0, "first": None, "last": None, "km": 0, "foil_km": 0,
                     "hours": 0, "foil_hours": 0, "top_kmh": None, "best_km_kmh": None,
                     "longest_flight_km": None, "avg_foiling_hr": None}]

        real, ex.local = ex.local, fake
        try:
            ex.summary("db", "dustin")
        finally:
            ex.local = real
        stats = [s for s in seen if "from runs" in s]
        self.assertEqual(len(stats), 5)  # the totals, the years, each gear, the ends
        for s in stats:
            self.assertIn("where downwind", s)


if __name__ == "__main__":
    unittest.main()
