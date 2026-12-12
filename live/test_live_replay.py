"""Tests for dwp-live-replay:  python3 -m unittest live/test_live_replay.py

The batches it would POST to dwp-api's /backend/live/replay are kept, not
sent: what dwp-api does with them is tested with dwp-api (api/)."""

import gzip
import importlib.machinery
import importlib.util
import os
import sqlite3
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("replay", os.path.join(HERE, "dwp-live-replay"))
spec = importlib.util.spec_from_loader("replay", loader)
rp = importlib.util.module_from_spec(spec)
loader.exec_module(rp)

GPX = """<?xml version="1.0"?>
<gpx xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
<trk><trkseg>
""" + "".join(f"""<trkpt lat="{20.93 + i * 1e-4}" lon="-156.33"><time>2026-12-01T22:00:{i:02d}Z</time>
<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>{120 + i}</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>
""" for i in range(10)) + "</trkseg></trk></gpx>"


class ReplayTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "events.sqlite")
        self.gpx = os.path.join(self.dir.name, "run.gpx")
        with open(self.gpx, "w") as f:
            f.write(GPX)
        self.token = os.path.join(self.dir.name, "token")
        with open(self.token, "w") as f:
            f.write("sekrit\n")
        self.sent = []

    def tearDown(self):
        self.dir.cleanup()

    def run_tool(self, *args):
        sent, tokens = self.sent, []

        class Api:
            def __init__(self, url, token):
                tokens.append(token)

            def __call__(self, body):
                sent.append(body)
                return {}

        with mock.patch.object(rp.time, "sleep", lambda s: None), mock.patch("builtins.print"), \
                mock.patch.object(rp, "Api", Api):
            # Each tick moves the clock on 1 s per call, so the loop finishes without waiting.
            clock = iter(range(10**6))
            with mock.patch.object(rp.time, "time", lambda: 1_800_000_000 + next(clock)):
                rp.main(["--db", self.path, "--token-file", self.token, *args])
        self.assertEqual(set(tokens), {"sekrit"})

    def points(self, rider=None):
        return [p for b in self.sent if rider in (None, b["rider"]) for p in b["points"]]

    def test_a_gpx(self):
        self.run_tool("play", self.gpx, "--rider", "Dustin", "--speed", "2")
        first, last = self.sent[0], self.sent[-1]
        self.assertEqual((first["rider"], first["spot"], first["replay"]["of"]), ("dustin", "maliko", "gpx:run.gpx"))
        self.assertEqual({b["session"] for b in self.sent}, {first["session"]})
        self.assertTrue(last["ended"])
        self.assertFalse(any(b["ended"] for b in self.sent[:-1]))
        pts = self.points()
        self.assertEqual(len(pts), 10)
        self.assertEqual(pts[1][0] - pts[0][0], 0.5)  # twice as fast
        self.assertEqual(pts[-1][4], 129)

    def test_a_session_from_the_log(self):
        db = sqlite3.connect(self.path)
        db.executescript("""
            CREATE TABLE live_sessions(id TEXT, rider TEXT, spot TEXT, started REAL, last REAL, ended REAL,
                                       replay_of TEXT, replay_started REAL);
            CREATE TABLE live_points(session TEXT, t REAL, lat REAL, lon REAL, spd REAL, hr INTEGER);
            INSERT INTO live_sessions VALUES ('6B1DAAAA', 'dustin', 'kihei', 100, 109, 109, 'gpx:run.gpx', 50);
        """)
        db.executemany("INSERT INTO live_points VALUES ('6B1DAAAA', ?, 20.8, -156.45, 5.0, 130)",
                       [(100 + i,) for i in range(10)])
        db.commit()
        db.close()
        # A replay of a replay plays the original again, with its time.
        self.run_tool("play", "6B1D")
        self.assertEqual((self.sent[0]["rider"], self.sent[0]["spot"]), ("dustin", "kihei"))
        self.assertEqual(self.sent[0]["replay"], {"of": "gpx:run.gpx", "started": 50})
        self.assertEqual(len(self.points()), 10)
        with self.assertRaises(SystemExit):
            self.run_tool("play", "FFFF")
        self.assertAlmostEqual(rp.km(rp.connect(self.path), "6B1DAAAA"), 0.0)

    def test_no_log(self):
        with self.assertRaises(SystemExit):
            self.run_tool("list")

    def test_destinations_and_a_change(self):
        self.run_tool("play", self.gpx, "--rider", "dustin", "--dest", "wailea", "--dest", "Ulua@0.1")
        dests = [b["dest"]["name"] for b in self.sent if "dest" in b]
        self.assertEqual((dests[0], dests[-1]), ("Wailea", "Ulua"))  # Wailea from the start, Ulua 6 s in
        with self.assertRaises(SystemExit):
            self.run_tool("play", self.gpx, "--rider", "dustin", "--dest", "Kam")  # Kam I, II, III

    def test_together_on_one_clock(self):
        later = os.path.join(self.dir.name, "later.gpx")
        with open(later, "w") as f:
            f.write(GPX.replace("22:00:", "22:01:"))  # a minute after the first
        self.run_tool("play", f"dustin={self.gpx}", f"walter={later}")
        first = {b["rider"]: b for b in reversed(self.sent)}
        self.assertEqual(first["walter"]["started"] - first["dustin"]["started"], 60)
        self.assertEqual(first["walter"]["replay"]["started"] - first["dustin"]["replay"]["started"], 60)
        ends = [b["rider"] for b in self.sent if b["ended"]]
        self.assertEqual(ends, ["dustin", "walter"])  # each ends when its run does
        with self.assertRaises(SystemExit):
            self.run_tool("play", f"dustin={self.gpx}", f"dustin={later}")

    def test_run_page_links(self):
        rows = "tsi,lat,lon,speed,hr,synthetic\n" + "".join(
            f"{1796081481 + i},{20.93 + i * 1e-4},-156.33,{18.0 if i else ''},{130 if i else ''},{'true' if not i else 'false'}\n"
            for i in range(10))

        class Body:
            def __init__(self, data): self.data = data
            def read(self): return self.data
            def __enter__(self): return self
            def __exit__(self, *a): pass
        asked = []

        def urlopen(url, timeout):
            asked.append(url)
            return Body(gzip.compress(rows.encode()))
        with mock.patch.object(rp.urllib.request, "urlopen", urlopen):
            self.run_tool("https://walter.downwind.pro/run.html?id=f3ebd33b-0010-4d7c-83f2-6d4ceb528b60")
        self.assertEqual(asked, [rp.TRACKS.format(rider="walter", id="f3ebd33b-0010-4d7c-83f2-6d4ceb528b60")])
        s = self.sent[0]
        self.assertEqual((s["rider"], s["spot"], s["replay"]["of"]),
                         ("walter", "maliko", "run:walter/f3ebd33b-0010-4d7c-83f2-6d4ceb528b60"))
        self.assertEqual([tuple(p[3:]) for p in self.points()[:2]], [(None, None), (5.0, 130)])  # km/h to m/s


if __name__ == "__main__":
    unittest.main()
