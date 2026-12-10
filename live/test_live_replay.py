"""Tests for dwp-live-replay:  python3 -m unittest live/test_live_replay.py"""

import gzip
import importlib.machinery
import importlib.util
import os
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("replay", os.path.join(HERE, "dwp-live-replay"))
spec = importlib.util.spec_from_loader("replay", loader)
rp = importlib.util.module_from_spec(spec)
loader.exec_module(rp)
import app_live as lv  # noqa: E402
import feed as fd  # noqa: E402
import run_events as rv  # noqa: E402
import threading  # noqa: E402
from http.server import ThreadingHTTPServer  # noqa: E402

aloader = importlib.machinery.SourceFileLoader("dwp_api", os.path.join(HERE, "dwp-api"))
aspec = importlib.util.spec_from_loader("dwp_api", aloader)
api = importlib.util.module_from_spec(aspec)
aloader.exec_module(api)


class Edges:
    """Stands in for feed.Effects: keeps what the replay's batches made."""

    def __init__(self):
        self.edges = []

    def post(self, edges):
        self.edges += edges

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
        # The real dwp-api handler, on a real port, in front of the feed.
        rv.connect(self.path).close()
        self.feed, self.effects = fd.Feed(), Edges()
        self.feed.load(rv.connect(self.path))
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), api.handler(
            self.path, "sekrit", api.Limiter(), live=self.feed, effects=self.effects))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.dir.cleanup()

    def run_tool(self, *args):
        with mock.patch.object(rp.time, "sleep", lambda s: None), mock.patch("builtins.print"):
            # Each tick moves the clock on 1 s per call, so the loop finishes without waiting.
            clock = iter(range(10**6))
            with mock.patch.object(rp.time, "time", lambda: 1_800_000_000 + next(clock)):
                rp.main(["--db", self.path, "--api", self.url, "--token-file", self.token, *args])
        fd.persist(self.path)(self.feed, fd.Tick())  # what the effects thread does behind it

    def test_gpx_then_its_replay(self):
        self.run_tool("play", self.gpx, "--rider", "Dustin", "--speed", "2")
        db = rv.connect(self.path)
        (s,) = lv.started(db, 0)
        self.assertEqual((s["rider"], s["spot"]), ("dustin", "maliko"))
        self.assertEqual(s["replay"]["of"], "gpx:run.gpx")
        self.assertIsNotNone(s["ended"])
        pts = db.execute("SELECT t, hr FROM live_points ORDER BY t").fetchall()
        self.assertEqual(len(pts), 10)
        self.assertEqual(pts[1]["t"] - pts[0]["t"], 0.5)  # twice as fast
        self.assertEqual(pts[-1]["hr"], 129)
        orig = s["replay"]["started"]
        # A replay of that replay plays the GPX again, with the same original time.
        self.run_tool("play", s["session"][:8])
        again = [x for x in lv.started(db, 0) if x["session"] != s["session"]][0]
        self.assertEqual(again["rider"], "dustin")
        self.assertEqual(again["replay"], {"of": "gpx:run.gpx", "started": orig})
        live = lv.live(db, now=again["last"] + 1)["riders"][0]
        self.assertEqual(live["replay"]["of"], "gpx:run.gpx")

    def test_a_replay_is_in_the_live_feed(self):
        """The feed is what /v1/live, the apps and the bot read: a replay that
        only reached the log would never show (the log is read at startup)."""
        self.run_tool("play", self.gpx, "--rider", "dustin")
        (r,) = self.feed.snapshot(now=self.feed.sessions[next(iter(self.feed.sessions))].last + 1)["riders"]
        self.assertEqual((r["rider"], r["replay"]["of"], len(r["points"])), ("dustin", "gpx:run.gpx", 10))
        kinds = [e.kind for e in self.effects.edges]
        self.assertEqual(kinds, [fd.STARTED, fd.ENDED])
        started = self.feed.facts(self.effects.edges[0])
        self.assertEqual(started["replay"]["of"], "gpx:run.gpx")  # the bot says ▶️, not 🟢
        ses = next(iter(self.feed.sessions.values()))
        self.assertEqual([e for e in self.feed.due(now=ses.last + 1) if e.kind == fd.WENT_DUE], [])

    def test_the_stream_sends_the_snapshot_then_each_batch(self):
        import json as js
        import urllib.request
        old = api.PING
        api.PING = 0.2
        try:
            with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(
                    f"{self.url}/v1/live/stream", timeout=5) as r:
                self.assertEqual(r.headers["Content-Type"], "text/event-stream")
                self.assertEqual(r.headers["Access-Control-Allow-Origin"], "*")

                def event():
                    while True:
                        line = r.readline().decode()
                        if line.startswith("data: "):
                            return js.loads(line[6:])
                first = event()
                self.assertEqual(first["riders"], [])
                self.run_tool("play", self.gpx, "--rider", "dustin")
                got = event()
                while not got["riders"]:
                    got = event()
                self.assertEqual(got["riders"][0]["replay"]["of"], "gpx:run.gpx")
        finally:
            api.PING = old

    def test_a_replay_needs_the_token(self):
        with open(self.token, "w") as f:
            f.write("wrong")
        with self.assertRaises(SystemExit):
            self.run_tool("play", self.gpx, "--rider", "dustin")
        self.assertEqual(self.feed.sessions, {})

    def test_destinations_and_a_change(self):
        self.run_tool("play", self.gpx, "--rider", "dustin", "--dest", "wailea", "--dest", "Ulua@0.1")
        db = rv.connect(self.path)
        s = db.execute("SELECT * FROM live_sessions").fetchone()
        self.assertEqual((s["dest"], s["dest_seq"]), ("Ulua", 1))  # Wailea from the start, Ulua 6 s in
        import app_push as ap
        (n,) = [n for n in ap.due(db, s["dest_at"] + 1) if n["kind"] == "destination"]
        self.assertTrue(n["skip"])  # the replay ended (the tool's clock races ahead); live it would send
        self.assertEqual(ap.message(db, n)["title"], "Replay: Dustin is heading to Ulua")
        with self.assertRaises(SystemExit):
            self.run_tool("play", self.gpx, "--rider", "dustin", "--dest", "Kam")  # Kam I, II, III

    def test_together_on_one_clock(self):
        later = os.path.join(self.dir.name, "later.gpx")
        with open(later, "w") as f:
            f.write(GPX.replace("22:00:", "22:01:"))  # a minute after the first
        self.run_tool("play", f"dustin={self.gpx}", f"walter={later}")
        db = rv.connect(self.path)
        got = {s["rider"]: s for s in lv.started(db, 0)}
        self.assertEqual(got["walter"]["started"] - got["dustin"]["started"], 60)
        self.assertEqual(got["walter"]["replay"]["started"] - got["dustin"]["replay"]["started"], 60)
        self.assertIsNotNone(got["dustin"]["ended"])
        self.assertLess(got["dustin"]["ended"], got["walter"]["ended"])  # each ends when its run does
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
        db = rv.connect(self.path)
        (s,) = lv.started(db, 0)
        self.assertEqual((s["rider"], s["spot"], s["replay"]["of"]), ("walter", "maliko", "run:walter/f3ebd33b-0010-4d7c-83f2-6d4ceb528b60"))
        pts = db.execute("SELECT spd, hr FROM live_points ORDER BY t").fetchall()
        self.assertEqual([tuple(p) for p in pts[:2]], [(None, None), (5.0, 130)])  # km/h to m/s


if __name__ == "__main__":
    unittest.main()
