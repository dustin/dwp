"""Routes (dwp #160): route_geom (suggest, guide, routes.json) and the
db/route CLI's file reading. testcases/route-guide.json is shared with the
apps' RouteGuide."""

import importlib.machinery
import importlib.util
import json
import os
import random
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import route_geom as G  # noqa: E402


def load_cli():
    loader = importlib.machinery.SourceFileLoader("route_cli", os.path.join(HERE, "route"))
    spec = importlib.util.spec_from_loader("route_cli", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


M = G.M_PER_DEG
LAT = 21.0


def track(offset_m, wobble=0.0, n=60, rnd=None):
    """East along LAT from -156.50 to -156.45, offset_m north of it."""
    out = []
    for i in range(n):
        w = (rnd.uniform(-wobble, wobble) if rnd else 0.0)
        out.append((LAT + (offset_m + w) / M, -156.50 + 0.05 * i / (n - 1)))
    return out


class SuggestTest(unittest.TestCase):
    def test_straight_corridor(self):
        rnd = random.Random(1)
        # Tracks spread evenly 300 m south to 300 m north of the line.
        tracks = [track(-300 + 600 * k / 40, 10, rnd=rnd) for k in range(41)]
        r = G.suggest(tracks, (LAT, -156.50), (LAT, -156.45))
        mid = len(r["center"]) // 2
        self.assertAlmostEqual((r["center"][mid][0] - LAT) * M, 0, delta=30)
        self.assertAlmostEqual((r["left"][mid][0] - LAT) * M, 270, delta=30)   # 95th percentile
        self.assertAlmostEqual((r["right"][mid][0] - LAT) * M, -270, delta=30)  # 5th

    def test_shifted_bunch_pulls_the_centerline(self):
        tracks = [track(400 + k * 5) for k in range(20)]
        r = G.suggest(tracks, (LAT, -156.50), (LAT, -156.45))
        mid = len(r["center"]) // 2
        self.assertAlmostEqual((r["center"][mid][0] - LAT) * M, 450, delta=40)

    def test_never_narrower_than_the_minimum(self):
        r = G.suggest([track(0)] * 5, (LAT, -156.50), (LAT, -156.45))
        for a, b in zip(r["left"], r["right"]):
            self.assertGreaterEqual(G.dist_m(a, b), 2 * G.MIN_HALF_M - 1)

    def test_no_tracks(self):
        with self.assertRaises(ValueError):
            G.suggest([], (LAT, -156.50), (LAT, -156.45))


class SharedCasesTest(unittest.TestCase):
    """testcases/route-guide.json: the apps run the same cases."""

    def test_cases(self):
        with open(os.path.join(HERE, "..", "testcases", "route-guide.json")) as f:
            doc = json.load(f)
        self.assertEqual(doc["rule"]["warn_m"], 100)
        route = doc["route"]
        for c in doc["guide"]:
            with self.subTest(c["name"]):
                got, want = G.guide(route, c["lat"], c["lon"]), c["expect"]
                self.assertEqual(got["state"], want["state"])
                self.assertEqual(got["side"], want["side"])
                self.assertAlmostEqual(got["edge_m"], want["edge_m"], delta=1)
                self.assertAlmostEqual(got["pos"], want["pos"], delta=0.01)
                self.assertAlmostEqual(got["along"], want["along"], delta=0.01)
                self.assertLess(abs((got["back"] - want["back"] + 180) % 360 - 180), 1)
        for c in doc["picks_up"]:
            with self.subTest(c["name"]):
                self.assertEqual(G.picks_up(route, c["lat"], c["lon"], c["course"]), c["expect"])


class RoutesJsonTest(unittest.TestCase):
    ROUTE = {"route": "t", "name": "Test", "start_lat": 21.0, "start_lon": -156.5, "start_r": 300.0,
             "finish_lat": 21.0, "finish_lon": -156.45, "finish_r": 200.0, "finish_name": None,
             "activities": None, "warn_m": None, "pickup_m": None}

    def edge(self, source, side, off):
        return {"route": "t", "side": side, "source": source,
                "coords": json.dumps([[LAT + off / M, -156.5], [LAT + off / M, -156.45]])}

    def test_drawn_wins_and_center_is_made(self):
        edges = [self.edge("suggested", s, o) for s, o in (("left", 100), ("right", -100), ("center", 0))]
        edges += [self.edge("drawn", "left", 300), self.edge("drawn", "right", -300)]
        d = G.routes_json([self.ROUTE], edges)
        r = d["routes"][0]
        self.assertAlmostEqual((r["left"][0][0] - LAT) * M, 300, delta=1)
        self.assertAlmostEqual((r["center"][0][0] - LAT) * M, 0, delta=1)
        self.assertEqual(r["warn_m"], 100.0)
        self.assertEqual(r["finish"]["name"], "Test")

    def test_route_without_edges_is_left_out(self):
        self.assertEqual(G.routes_json([self.ROUTE], [self.edge("drawn", "left", 1)])["routes"], [])


class CliFilesTest(unittest.TestCase):
    def setUp(self):
        self.cli = load_cli()
        self.dir = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.dir.cleanup()

    def write(self, name, text):
        p = os.path.join(self.dir.name, name)
        with open(p, "w") as f:
            f.write(text)
        return p

    def test_race_tracker_columns(self):
        # dustin/pailolo's trails.csv and results.csv, as they are.
        t = self.write("trails.csv", "bib,ts,lon,lat,speed,heading\n"
                       "2,1784324242000,-156.65,21.02,20,270\n2,1784324212000,-156.64,21.02,20,270\n"
                       "7,1784324212000,-156.64,21.03,20,270\n")
        r = self.write("results.csv", "participant_id,contest_number,contest_name,bib,place,name\n"
                       "x,2,Wing Foil,2,1,A\ny,2,Wing Foil,7,,B\n")
        tracks = self.cli.read_tracks(t)
        self.assertEqual([p[2] for p in tracks["2"]], [-156.64, -156.65])  # time order
        self.assertEqual(tracks["2"][0][0].year, 2026)
        ranks = self.cli.read_ranks(r)
        self.assertEqual(ranks, {"2": (1, "Wing Foil"), "7": (None, "Wing Foil")})

    def test_iso_times_and_our_names(self):
        t = self.write("tracks.csv", "track,ts,lat,lon\na,2026-12-01T10:00:00Z,21,-156\n")
        self.assertEqual(self.cli.read_tracks(t)["a"][0][0].hour, 10)

    def test_good_tracks_best_half_per_activity(self):
        tracks = {str(i): [] for i in range(10)}
        ranks = {"0": (1, "SUP"), "1": (2, "SUP"), "2": (3, "SUP"), "3": (4, "SUP"),
                 "4": (1, "OC1"), "5": (2, "OC1"), "6": (None, "SUP")}
        self.assertEqual(self.cli.good_tracks(tracks, ranks, 0.5), ["0", "1", "4"])
        self.assertEqual(self.cli.good_tracks(tracks, ranks, 0.5, {"OC1"}), ["4"])
        self.assertEqual(len(self.cli.good_tracks(tracks, {}, 0.5)), 10)

    def test_kml_edges(self):
        k = self.write("e.kml", """<?xml version="1.0"?><kml xmlns="http://www.opengis.net/kml/2.2"><Document>
<Placemark><name>Left</name><LineString><coordinates>-156.5,21.001,0 -156.45,21.001,0</coordinates></LineString></Placemark>
<Placemark><name>right</name><LineString><coordinates>-156.5,20.999 -156.45,20.999</coordinates></LineString></Placemark>
<Placemark><name>start area (not read back)</name><LineString><coordinates>-156.5,21,0 -156.4,21,0</coordinates></LineString></Placemark>
</Document></kml>""")
        got = self.cli.read_edges_kml(k)
        self.assertEqual(set(got), {"left", "right"})
        self.assertEqual(got["left"][0], (21.001, -156.5))

    def import_sql(self, exists, *extra):
        """The SQL ./route import sends, with the route there already or not."""
        t = self.write("tracks.csv", "track,ts,lat,lon\na,1,21.0,-156.6\na,2,21.1,-156.0\n")
        sent = []
        from unittest import mock
        with mock.patch.object(self.cli, "q", return_value=[{"1": 1}] if exists else []), \
                mock.patch.object(self.cli.P, "duckdb", side_effect=lambda sql, **kw: sent.append(sql)):
            self.cli.main(["import", "r", t, "--no-suggest", *extra])
        return sent[0]

    def test_reimport_keeps_the_start_and_finish(self):
        self.assertIn("start_lat", self.import_sql(False))
        self.assertNotIn("start_lat", self.import_sql(True))
        self.assertIn("start_lat", self.import_sql(True, "--ends-from-tracks"))
        self.assertIn("finish_lat", self.import_sql(True, "--finish", "21.1,-156.0"))

    def test_no_edges_is_an_error_not_a_traceback(self):
        from unittest import mock
        rt = {"start_lat": 21.0, "start_lon": -156.6, "finish_lat": 21.0, "finish_lon": -156.6, "activities": None}
        with mock.patch.object(self.cli, "get_route", return_value=rt), \
                mock.patch.object(self.cli, "our_runs", return_value=[]):
            with self.assertRaises(SystemExit) as e:
                self.cli.suggest("r", tracks=False)
        self.assertIn("no edges suggested", str(e.exception.code))


if __name__ == "__main__":
    unittest.main()
