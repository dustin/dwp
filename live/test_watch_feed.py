"""watch_feed's buoy parts: dominant swell, kJ trend, swells, spectrum."""

import os
import sys
import unittest
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import watch_feed  # noqa: E402

SWELL = """ts,wave_height,wave_period,wave_direction,water_temp
2026-12-17 05:26:00-10,3.6,15.0,320,24.6
2026-12-17 11:26:00-10,2.7,14.0,309,24.7
"""

PARTS = """ts,rank,period,direction,spread,height,energy,surfline_kj
2026-12-17 05:26:00-10,1,15.0,320.0,,3.6,7.0,3364.0
2026-12-17 11:00:00-10,1,13.0,310.0,,2.8,4.9,2300.0
2026-12-17 11:00:00-10,2,13.8,313.0,0.9,2.0,2.4,2300.0
2026-12-17 11:00:00-10,3,10.2,331.0,0.8,1.3,1.0,2300.0
2026-12-17 11:26:00-10,1,14.0,309.0,,2.7,4.58,2172.0
"""

SPECTRUM = """ts,freq,energy,direction,r1
2026-12-17 10:00:00-10,0.07,1.0,320.0,0.8
2026-12-17 11:00:00-10,0.03,0.0,348.0,0.2
2026-12-17 11:00:00-10,0.07,2.5,312.0,0.8
2026-12-17 11:00:00-10,0.1,0.75,330.0,0.7
2026-12-17 11:00:00-10,0.5,0.0,72.0,0.6
"""

NOW = watch_feed._ts("2026-12-17 12:00:00-10")


class BuoyTest(unittest.TestCase):
    def setUp(self):
        self.swell = watch_feed.parse_swell(SWELL)
        self.parts = watch_feed.parse_partitions(PARTS)
        self.spec = watch_feed.parse_spectrum(SPECTRUM)

    def test_dominant_and_kj(self):
        b = watch_feed.buoy("waimea", "Waimea", self.swell, self.parts, NOW)
        self.assertFalse(b["offline"])
        self.assertEqual((b["heightFt"], b["period"], b["dir"]), (8.9, 14.0, 309))
        self.assertEqual((b["kj"], b["kjThen"], b["trend"]), (2172, 3364, "down"))

    def test_swells_from_latest_split(self):
        b = watch_feed.buoy("waimea", "Waimea", self.swell, self.parts, NOW)
        self.assertEqual([s["period"] for s in b["swells"]], [14.0, 13.8, 10.2])
        # Shares of 11:00's 2300 kJ by energy × period².
        a, c = 2.4 * 13.8 ** 2, 1.0 * 10.2 ** 2
        self.assertEqual([s["kj"] for s in b["swells"]], [2172, round(2300 * a / (a + c)), round(2300 * c / (a + c))])

    def test_trend_steady_and_up(self):
        kjs = {0: 1000.0, 6 * 3600: 1100.0}
        self.assertEqual(watch_feed.kj_trend(kjs, 6 * 3600), (1000, "steady"))
        kjs[6 * 3600] = 1300.0
        self.assertEqual(watch_feed.kj_trend(kjs, 6 * 3600), (1000, "up"))
        self.assertEqual(watch_feed.kj_trend({6 * 3600: 1.0}, 6 * 3600), (None, None))

    def test_offline(self):
        b = watch_feed.buoy("pauwela", "Pauwela", [], [], NOW)
        self.assertTrue(b["offline"])
        late = watch_feed.buoy("waimea", "Waimea", self.swell, self.parts, NOW + 4 * 3600)
        self.assertTrue(late["offline"])

    def test_detail_spectrum_and_history(self):
        d = watch_feed.buoy_detail("waimea", "Waimea Bay", "off Oʻahu", self.swell, self.parts, self.spec, NOW)
        self.assertEqual(d["spectrum"]["stamp"], "2026-12-17T11:00:00-10:00")
        self.assertEqual(d["spectrum"]["bins"], [[0.07, 2.5, 312], [0.1, 0.75, 330]])
        self.assertEqual([h["kj"] for h in d["kjHistory"]], [3364, 2300, 2172])
        self.assertEqual(d["where"], "off Oʻahu")

    def test_build_writes_buoys_file(self):
        files = watch_feed.build({}, {}, None, {}, NOW, buoys={"waimea": (self.swell, self.parts, self.spec)})
        bj = files["live/watch/buoys.json"]
        self.assertEqual([b["site"] for b in bj["buoys"]], [b[0] for b in watch_feed.BUOYS])
        self.assertEqual((bj["buoys"][1]["lat"], bj["buoys"][1]["lon"]), (21.671, -158.118))
        self.assertEqual(files["live/watch/kihei.json"]["buoys"], [])
        self.assertEqual(files["live/watch/maliko.json"]["buoys"][1]["trend"], "down")


if __name__ == "__main__":
    unittest.main()


class SwellForecastTest(unittest.TestCase):
    DOC = {"updated": "2026-12-23T17:30:00+00:00", "big": 9.0,
           "hours": [{"t": f"2026-12-{d:02d}T{h:02d}:00:00Z", "hs": 10.0 + d - 23 + h / 100, "tp": 16.0, "dp": 330.0}
                     for d in range(23, 26) for h in range(24)],
           "headsUp": {"from": "2026-12-23T17:00:00Z", "to": "2026-12-25T23:00:00Z", "through": True,
                       "peak": {"t": "2026-12-25T23:00:00Z", "hs": 12.2, "tp": 16.0, "dp": 330.0},
                       "pulses": [], "text": "Big NNW swell now.", "short": "Big NNW swell · Fri 12 ft @ 16 s"}}
    NOW = datetime(2026, 12, 23, 18, tzinfo=timezone.utc).timestamp()

    def test_hst_days_and_steps(self):
        s = watch_feed.swell_forecast(self.DOC, self.NOW)
        self.assertEqual(s["headsUp"]["short"], "Big NNW swell · Fri 12 ft @ 16 s")
        self.assertEqual(s["headsUp"]["peak"]["t"], "2026-12-25T13:00:00-10:00")
        self.assertEqual([d["day"] for d in s["days"]], ["2026-12-23", "2026-12-24", "2026-12-25"])
        self.assertEqual(s["hours"][0]["t"], "2026-12-23T09:00:00-10:00")  # 08:00 is an hour back, off the 3 h steps
        off = [h["t"][11:13] for h in s["hours"] if int(h["t"][11:13]) % 3]
        self.assertEqual(off, ["13"])
        self.assertEqual(s["hours"][-1]["t"], "2026-12-25T13:00:00-10:00")  # the peak, same hour as the heads-up's

    def test_chart_peak_matches_the_heads_up(self):
        # Like 2027-01-07: the peak at 08:00 (17.5 s) sat between the 06:00 and 09:00 steps (17.2 s).
        hours = [{"t": f"2026-12-24T{h:02d}:00:00Z", "hs": 10.0, "tp": 16.0, "dp": 330.0} for h in range(24)]
        hours[18] = {**hours[18], "hs": 16.2, "tp": 17.5}
        hours[19] = {**hours[19], "hs": 16.1, "tp": 17.2}
        s = watch_feed.swell_forecast({**self.DOC, "hours": hours}, self.NOW)
        top = max(s["hours"], key=lambda h: h["hs"])
        self.assertEqual((top["t"], top["tp"]), ("2026-12-24T08:00:00-10:00", 17.5))

    def test_stale_or_missing(self):
        self.assertIsNone(watch_feed.swell_forecast(None, self.NOW))
        self.assertIsNone(watch_feed.swell_forecast(self.DOC, self.NOW + 3 * 86400))

    def test_heads_up_over(self):
        s = watch_feed.swell_forecast({**self.DOC, "updated": "2026-12-25T12:00:00Z"}, datetime(2026, 12, 25, 23, 30, tzinfo=timezone.utc).timestamp())
        self.assertIsNone(s["headsUp"])

    def test_unreadable_heads_up_keeps_the_rest(self):
        broken = {**self.DOC, "headsUp": {"to": "2026-12-25T23:00:00Z", "text": "x"}}  # no from, peak
        s = watch_feed.swell_forecast(broken, self.NOW)
        self.assertIsNone(s["headsUp"])
        self.assertEqual(len(s["days"]), 3)

    def test_heads_up_without_period_or_direction(self):
        import importlib.machinery
        import importlib.util
        import os
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "swell-forecast")
        spec = importlib.util.spec_from_loader("swell_forecast", importlib.machinery.SourceFileLoader("swell_forecast", path))
        sf = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sf)
        hours = [{"t": f"2026-12-23T{h:02d}:00:00Z", "hs": 12.0, "tp": None, "dp": None, "sh": None} for h in range(8)]
        up = sf.heads_up(hours)
        self.assertEqual(up["short"], "Big swell · Tue 12 ft")
        self.assertIn("Peaks ~12 ft Tue", up["text"])

    def test_hours_missing_a_period_or_direction_are_left_out(self):
        hours = [dict(h) for h in self.DOC["hours"]]
        hours[20]["tp"] = None  # 2026-12-23T20:00Z, 10:00 HST: would be a 3 h step
        s = watch_feed.swell_forecast({**self.DOC, "hours": hours}, self.NOW)
        self.assertNotIn("2026-12-23T10:00:00-10:00", [h["t"] for h in s["hours"]])
        self.assertTrue(all(h["tp"] is not None for h in s["hours"]))

    def test_buoy_forecasts(self):
        sb = {"updated": self.DOC["updated"],
              "buoys": {"nw_hawaii": {"point": {"lat": 24.475, "lon": -162.03, "name": "at the buoy"},
                                      "model": "PacIOOS WaveWatch III global", "hours": self.DOC["hours"]}}}
        p = watch_feed.buoy_forecast("pauwela", self.DOC, sb, self.NOW)
        self.assertEqual(p["big"], 9.0)
        self.assertIsNotNone(p["headsUp"])
        nw = watch_feed.buoy_forecast("nw_hawaii", self.DOC, sb, self.NOW)
        self.assertEqual((nw["big"], nw["headsUp"], nw["where"]), (None, None, "at the buoy"))
        self.assertEqual(len(nw["days"]), 3)
        self.assertIsNone(watch_feed.buoy_forecast("hilo", self.DOC, sb, self.NOW))
        self.assertIsNone(watch_feed.buoy_forecast("hilo", self.DOC, None, self.NOW))
        files = watch_feed.build({}, {}, None, {}, self.NOW, swell=self.DOC, swell_buoys=sb)
        got = {b["site"]: b["forecast"] is not None for b in files["live/watch/buoys.json"]["buoys"]}
        self.assertEqual({k for k, v in got.items() if v}, {"pauwela", "nw_hawaii"})

    def test_buoy_models(self):
        import importlib.machinery
        import importlib.util
        import os
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "swell-forecast")
        spec = importlib.util.spec_from_loader("swell_forecast", importlib.machinery.SourceFileLoader("swell_forecast", path))
        sf = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sf)
        self.assertEqual({b[0] for b in sf.BUOYS} | {"pauwela"}, {b[0] for b in watch_feed.BUOYS})
        asked = {}
        csv = "time,Thgt,Tper,Tdir,shgt,sper,sdir,whgt\nUTC,m,s,deg,m,s,deg,m\n2026-12-23T18:00:00Z,2,14,320,1.5,14,320,1\n"

        def fetch(now, lat, lon, model):
            asked[(lat, round(lon, 3))] = model
            if model == "ww3_global" and lat < 18:
                raise OSError("down")
            return csv
        out = sf.buoy_forecasts(None, fetch=fetch)
        self.assertEqual(asked[(21.671, 201.882)], "ww3_hawaii")
        self.assertEqual(asked[(19.779, 205.03)], "ww3_hawaii")
        self.assertEqual(asked[(24.475, 197.97)], "ww3_global")
        self.assertEqual(asked[(23.534, 206.248)], "ww3_global")
        self.assertNotIn("sw_hawaii", out)  # a failed fetch leaves that buoy out
        self.assertEqual(out["nw_hawaii"]["model"], "PacIOOS WaveWatch III global")
        self.assertEqual(out["waimea"]["hours"][0]["hs"], 6.6)


class BlendRowsTest(unittest.TestCase):
    def test_kanaha_borrows_hookipa_models(self):
        row = lambda m: {"model": m, "issued": 1.0, "ts": 2.0, "wavg": 10.0, "wdir": 60.0}  # noqa: E731
        fc = {"kanaha": [row("pacioos_wrf_mo")],
              "hookipa": [row("pacioos_wrf_mo"), row("gem_global"), row("gfs_global"),
                          row("ukmo_global_deterministic_10km")]}
        got = watch_feed.blend_rows("kanaha", fc)
        self.assertEqual(sorted(r["model"] for r in got),
                         ["gem_global", "gfs_global", "pacioos_wrf_mo", "ukmo_global_deterministic_10km"])
        self.assertIs(next(r for r in got if r["model"] == "pacioos_wrf_mo"), fc["kanaha"][0])
        self.assertEqual(len(watch_feed.blend_rows("hookipa", fc)), 4)
        self.assertIn("kanaha", watch_feed.forecast_sites())
