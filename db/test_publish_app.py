"""Publish's files for the phone apps: run.json and summary.json
(app_fingerprints, app_json and app-json.mjs, dwp #103) and
beach-land.json (beach_land.py, #141).

    python3 -m unittest db/test_publish_app.py

app_json's test runs app-json.mjs, so it needs node (skipped without);
web/tests/app-json-test.mjs checks what the files hold.
"""

import csv
import json
import os
import shutil
import struct
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import beach_land  # noqa: E402
import dwp_publish as dp  # noqa: E402

FIXTURES = os.path.join(HERE, "..", "apps", "apple", "DwpFeed", "Tests", "DwpFeedTests", "Fixtures")


def run(rid, ts, rider="dustin", downwind=True, h=None, km=10.0):
    return {"rider": rider, "id": rid, "ts": ts, "downwind": downwind, "h": h or f"h-{rid}",
            "distance_km": km, "duration_sec": 3600, "distance_on_foil": 8000, "duration_on_foil": 2400}


def track(rid, rider="dustin", fp=None):
    return {"rider": rider, "dwid": rid, "fp": fp or f"fp-{rid}"}


RIDERS = [{"rider": "dustin", "max_hr": None}, {"rider": "walter", "max_hr": 180}]


class ExperienceTest(unittest.TestCase):
    def test_counts_earlier_downwinds_only(self):
        exp = dp.experience([run("c", "2026-03-01"), run("a", "2026-01-01"),
                             run("b", "2026-02-01", downwind=False)])
        self.assertEqual(exp["a"], "0.000:0.000:0.000:0.000:0.000")
        self.assertEqual(exp["b"], exp["c"])  # the wing run in between adds nothing
        self.assertEqual(exp["c"], "1.000:3600.000:2400.000:8.000:10.000")

    def test_each_activity_counts_its_own(self):  # dwp #156
        exp = dp.experience([run("a", "2026-01-01"), dict(run("b", "2026-02-01"), activity="sup"),
                             dict(run("c", "2026-03-01"), activity="sup"), run("d", "2026-04-01")])
        self.assertEqual(exp["b"], "0.000:0.000:0.000:0.000:0.000")  # the first SUP downwind
        self.assertEqual(exp["c"], "1.000:3600.000:2400.000:8.000:10.000")
        self.assertEqual(exp["d"], exp["c"])  # one foil downwind before it, not three runs


class AppFingerprintsTest(unittest.TestCase):
    def fps(self, runs, tracks, riders=RIDERS, acts=()):
        lists = dp.list_fingerprints(riders, runs, tracks, list(acts))
        return dp.app_fingerprints(riders, runs, tracks, list(acts), lists)

    def test_keys(self):
        runs = [run("a", "2026-01-01"), run("b", "2026-02-01", rider="walter"), run("c", "2026-03-01")]
        got = self.fps(runs, [track("a"), track("b", rider="walter")])  # c has no track
        self.assertEqual(sorted(got), ["runs/hub.json",
                                       "runs/rider=dustin/dwid=a/run.json", "runs/rider=dustin/summary.json",
                                       "runs/rider=walter/dwid=b/run.json", "runs/rider=walter/summary.json"])

    def test_hub(self):
        runs = [run("a", "2026-01-01"), run("b", "2026-02-01", rider="walter")]
        base = self.fps(runs, [])
        # A rider with no name is shown by their username as it is (dwp #213).
        self.assertEqual(dp.hub_riders(RIDERS, runs), [("dustin", "dustin"), ("walter", "walter")])
        # Who takes part, their names and their runs move it.
        out = [{**RIDERS[0]}, {**RIDERS[1], "hub": False}]
        self.assertEqual(dp.hub_riders(out, runs), [("dustin", "dustin")])
        self.assertNotEqual(self.fps(runs, [], riders=out)[dp.HUB_JSON], base[dp.HUB_JSON])
        # A name of their own is shown as it's written, whatever its case.
        named = [{**RIDERS[0], "name": "dustin s"}, RIDERS[1]]
        self.assertEqual(dp.hub_riders(named, runs), [("dustin", "dustin s"), ("walter", "walter")])
        self.assertNotEqual(self.fps(runs, [], riders=named)[dp.HUB_JSON], base[dp.HUB_JSON])
        self.assertNotEqual(self.fps([runs[0], run("b", "2026-02-01", rider="walter", h="new")], [])[dp.HUB_JSON],
                            base[dp.HUB_JSON])
        # A rider with no downwind isn't on the hub; nobody: no file.
        self.assertEqual(dp.hub_riders(RIDERS, [runs[0], run("b", "2026-02-01", rider="walter", downwind=False)]),
                         [("dustin", "dustin")])
        self.assertNotIn(dp.HUB_JSON, self.fps([], []))

    def test_what_moves_a_run_json(self):
        runs = [run("a", "2026-01-01"), run("b", "2026-02-01")]
        tracks = [track("a"), track("b")]
        base = self.fps(runs, tracks)
        key_a, key_b = "runs/rider=dustin/dwid=a/run.json", "runs/rider=dustin/dwid=b/run.json"
        # an earlier run's distance: b's milestones move, a's don't
        got = self.fps([run("a", "2026-01-01", km=12.0, h="h-a2"), runs[1]], tracks)
        self.assertNotEqual(got[key_a], base[key_a])  # its own row changed
        self.assertNotEqual(got[key_b], base[key_b])
        # its track
        got = self.fps(runs, [track("a"), track("b", fp="new")])
        self.assertEqual((got[key_a], got[key_b] != base[key_b]), (base[key_a], True))
        # the rider's max heart rate and the activities: every one
        got = self.fps(runs, tracks, riders=[{"rider": "dustin", "max_hr": 175}, RIDERS[1]])
        self.assertNotEqual(got[key_a], base[key_a])
        got = self.fps(runs, tracks, acts=[{"slug": "sup_foil", "kinds": "board,foil"}])
        self.assertNotEqual(got[key_a], base[key_a])

    def test_unknown_or_odd_riders_left_out(self):
        got = self.fps([run("a", "2026-01-01", rider="ghost"), run("b", "2026-01-01", rider="Bad Name")],
                       [track("a", rider="ghost"), track("b", rider="Bad Name")],
                       riders=RIDERS + [{"rider": "Bad Name", "max_hr": None}])
        self.assertEqual(sorted(got), ["runs/rider=dustin/summary.json", "runs/rider=walter/summary.json"])


@unittest.skipUnless(shutil.which("node"), "no node")
class AppJsonTest(unittest.TestCase):
    """app_json: the job it writes, app-json.mjs on it, and which keys count as made."""

    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.tmp = self.dir.name
        self.raw = os.path.join(self.tmp, "raw")
        lists = os.path.join(self.raw, "lists", "dustin")
        os.makedirs(lists)
        shutil.copy(os.path.join(FIXTURES, "site-runs.csv"), os.path.join(lists, "runs.csv"))
        with open(os.path.join(lists, "runs.csv")) as f:
            self.ids = [r["id"] for r in csv.DictReader(f)]

    def tearDown(self):
        self.dir.cleanup()

    def put_track(self, rid):
        d = os.path.join(self.raw, "runs", "rider=dustin", f"dwid={rid}")
        os.makedirs(d, exist_ok=True)
        shutil.copy(os.path.join(FIXTURES, "site-track.csv"), os.path.join(d, "data.csv"))

    def test_makes_what_it_can(self):
        good, bad = self.ids[0], "00000000-0000-0000-0000-00000000dead"  # not in runs.csv
        self.put_track(good)
        self.put_track(bad)
        todo = {f"runs/rider=dustin/dwid={good}/run.json": "f1",
                f"runs/rider=dustin/dwid={bad}/run.json": "f2",
                "runs/rider=dustin/summary.json": "f3"}
        acts = [{"slug": "sup_foil", "kinds": "board,foil"}]
        with mock.patch.object(dp, "duckdb", side_effect=[
                 [{"rider": "dustin", "max_hr": 181}],
                 [{"id": good, "start_tsi": 1, "end_tsi": None, "auto": True, "head": [], "tail": []}],
                 [{"id": good, "dropped": [[1700000000.0, 52.1]]}]]) as db, \
             mock.patch.object(dp, "log") as log:
            made = dp.app_json(self.tmp, self.raw, todo, acts)
        self.assertIn("'dustin'", db.call_args_list[0].args[0])
        self.assertIn(f"'{good}'::uuid", db.call_args_list[1].args[0])  # its trim
        self.assertEqual(made, {f"runs/rider=dustin/dwid={good}/run.json", "runs/rider=dustin/summary.json"})
        self.assertIn("not in runs.csv", log.call_args.args[0])  # the bad one, said and left out
        job = json.load(open(os.path.join(self.tmp, "app-json.json")))
        self.assertEqual(job["riders"][0]["max_hr"], 181)
        with open(os.path.join(self.raw, f"runs/rider=dustin/dwid={good}/run.json")) as f:
            made_json = json.load(f)
        self.assertEqual(made_json["id"], good)
        self.assertTrue(made_json["trim"]["auto"])
        self.assertEqual(made_json["dropped"], [[1700000000.0, 52.1]])  # dwp #112

    def test_hub_json(self):
        with mock.patch.object(dp, "duckdb") as db:
            made = dp.app_json(self.tmp, self.raw, {dp.HUB_JSON: "f"}, [], [("dustin", "Dustin")])
        db.assert_not_called()  # no run.json or summary.json, so no database
        self.assertEqual(made, {dp.HUB_JSON})
        with open(os.path.join(self.raw, dp.HUB_JSON)) as f:
            hub = json.load(f)
        self.assertEqual([(r["rider"], r["name"]) for r in hub["riders"]], [("dustin", "Dustin")])
        self.assertEqual(hub["recent"][0]["id"], self.ids[0])

    def test_nothing_to_do_runs_nothing(self):
        with mock.patch.object(dp, "duckdb") as db:
            self.assertEqual(dp.app_json(self.tmp, self.raw, {}, []), set())
        db.assert_not_called()


def wkb_polygon(ring):
    """WKB (little endian) of a polygon from [(lon, lat)], as beaches.geom holds it."""
    pts = ring + ring[:1]
    return (struct.pack("<BII", 1, 3, 1) + struct.pack("<I", len(pts))
            + b"".join(struct.pack("<2d", x, y) for x, y in pts))


class BeachLandTest(unittest.TestCase):
    # An island south of lat 20.9 (lat, lon rings), clockwise to check the
    # turn to land-on-the-left, and a beach shape straddling its north coast.
    ISLAND = [[[(20.9, -156.5), (20.9, -156.4), (20.8, -156.4), (20.8, -156.5)]]]
    BEACH = wkb_polygon([(-156.46, 20.899), (-156.44, 20.899), (-156.44, 20.902), (-156.46, 20.902)])

    def setUp(self):
        self.data = beach_land.build([("Ka'a", self.BEACH)], self.ISLAND)

    def test_shape(self):
        self.assertEqual(self.data["v"], beach_land.VERSION)
        (b,) = self.data["beaches"]
        s, w, n, e = b["box"]
        self.assertAlmostEqual(n - 20.902, beach_land.MARGIN_M / beach_land.M_PER_DEG, places=6)
        self.assertLess(w, -156.46)
        # Only the north coast is near: one edge, four numbers.
        self.assertEqual(len(b["edges"]), 4)

    def test_places(self):
        # The same points as the apps' tests (BeachLandTests, BeachLandTest.kt).
        c = lambda lat, lon: beach_land.classify(self.data, lat, lon)  # noqa: E731
        self.assertEqual(c(20.899, -156.45), ("land", "Ka'a"))
        self.assertEqual(c(20.901, -156.45), ("water", "Ka'a"))
        self.assertEqual(c(20.9001, -156.45), ("shore", "Ka'a"))
        self.assertEqual(c(20.95, -156.45), ("away", None))

    def test_holes_are_water(self):
        # A pond inside the island (a hole, given counterclockwise): its
        # shore has the land on the outside.
        pond = [(20.85, -156.45), (20.85, -156.44), (20.86, -156.44), (20.86, -156.45)]
        island = [[self.ISLAND[0][0], pond]]
        shape = wkb_polygon([(-156.452, 20.848), (-156.438, 20.848), (-156.438, 20.862), (-156.452, 20.862)])
        data = beach_land.build([("Pond", shape)], island)
        self.assertEqual(beach_land.classify(data, 20.855, -156.445)[0], "water")
        self.assertEqual(beach_land.classify(data, 20.846, -156.445)[0], "land")

    def test_shared_cases(self):
        # testcases/beach-land.json (dwp #151): the apps run the same.
        with open(os.path.join(HERE, "..", "testcases", "beach-land.json")) as f:
            doc = json.load(f)
        self.assertEqual(doc["rule"], {"shore_m": beach_land.SHORE_M})
        island = [[self.ISLAND[0][0], [(20.85, -156.45), (20.85, -156.44), (20.86, -156.44), (20.86, -156.45)]]]
        pond = wkb_polygon([(-156.452, 20.848), (-156.438, 20.848), (-156.438, 20.862), (-156.452, 20.862)])
        self.assertEqual(json.loads(json.dumps(beach_land.build([("Ka'a", self.BEACH), ("Pond", pond)], island))),
                         doc["data"])  # what publish makes
        for c in doc["cases"]:
            with self.subTest(c["name"]):
                self.assertEqual(list(beach_land.classify(doc["data"], c["lat"], c["lon"])), c["expect"])

    def test_written_file_is_compact_json(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "beach-land.json")
            beach_land.write(p, [("Ka'a", self.BEACH)], self.ISLAND)
            self.assertEqual(json.load(open(p)), self.data)


if __name__ == "__main__":
    unittest.main()


class CodeDigestTest(unittest.TestCase):
    """The code behind an output is in its fingerprint (dwp #154)."""

    def test_app_json_follows_components(self):
        names = {os.path.relpath(f, os.path.dirname(dp.DB_DIR))
                 for f in dp.code_files(os.path.join(dp.DB_DIR, "app-json.mjs"))}
        # loaded by component(), and imported by those in turn
        for f in ("web/lib/components/achievements.js", "web/lib/components/timeline.js",
                  "web/lib/components/color.js", "web/lib/components/scope.js"):
            self.assertIn(f, names)
        self.assertFalse(any("node_modules" in n for n in names))

    def test_a_change_changes_the_digest(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        main, dep = os.path.join(tmp, "main.mjs"), os.path.join(tmp, "dep.js")
        with open(main, "w") as f:
            f.write("import {x} from './dep.js';\nimport * as d3 from 'npm:d3';\n")
        with open(dep, "w") as f:
            f.write("export const x = 1;\n")
        before = dp.code_digest(main)
        with open(dep, "w") as f:
            f.write("export const x = 2;\n")
        self.assertNotEqual(dp.code_digest(main), before)
