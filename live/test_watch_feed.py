"""watch_feed's buoy parts: dominant swell, kJ trend, swells, spectrum."""

import os
import sys
import unittest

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
