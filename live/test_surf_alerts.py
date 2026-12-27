"""surf-alerts' WHERE parsing and when alerts count (dwp, 2026-12-27:
"North shores of Maui." came out as unsaid shores, so a north shore
advisory and a warning that hadn't started yet lowered Kīhei)."""

import importlib.machinery
import importlib.util
import os
import sys
import unittest
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import watch_feed  # noqa: E402


def load(name):
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), os.path.join(HERE, name))
    mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(mod)
    return mod


sa = load("surf-alerts")
rating = load("rating")

# The 2026-12-27 product: an advisory now, a warning from midnight, one text.
DESCRIPTION = """...HIGH SURF ADVISORY FOR NORTH FACING SHORES OF NIIHAU KAUAI
OAHU MOLOKAI MAUI AND BIG ISLAND TODAY...
...HIGH SURF WARNING FOR NORTH FACING SHORES OF NIIHAU KAUAI OAHU
MOLOKAI AND MAUI MONDAY...

* WHAT...For the Coastal Flood Statement, isolated minor coastal
flooding. For the today's High Surf Advisory, large surf
between 18 to 22 feet. For Monday's High Surf Warning,
dangerously large surf between 25 to 35 feet.

* WHERE...North shores of Maui.

* WHEN...For the Coastal Flood Statement through late tonight. For
the High Surf Advisory, until midnight HST tonight. For the
High Surf Warning, from midnight tonight to midnight HST Monday
night.

* IMPACTS...High. Expect very strong breaking waves."""


def feature(event, onset, ends, description=DESCRIPTION, area="Maui Windward West; Maui Central Valley North"):
    return {"properties": {
        "id": f"{event}-{onset}", "event": event, "status": "Actual", "messageType": "Update",
        "severity": "Minor", "areaDesc": area, "description": description,
        "sent": "2026-12-27T03:45:00-10:00", "onset": onset, "ends": ends,
        "parameters": {"NWSheadline": ["HIGH SURF ADVISORY NOW IN EFFECT"]}}}


NOW = datetime(2026, 12, 27, 8, 0, tzinfo=timezone.utc)  # 2026-12-26 22:00 HST
SAMPLE = {"features": [
    feature("High Surf Advisory", "2026-12-27T03:45:00-10:00", "2026-12-28T00:00:00-10:00"),
    feature("High Surf Warning", "2026-12-28T00:00:00-10:00", "2026-12-29T00:00:00-10:00"),
]}


class Where(unittest.TestCase):
    def test_shores_without_facing(self):
        self.assertEqual(sa.maui_shores("North shores of Maui."), ["north"])

    def test_facing_wordings(self):
        self.assertEqual(sa.maui_shores("North facing shores of Maui."), ["north"])
        self.assertEqual(sa.maui_shores("North-facing shores of Maui."), ["north"])
        self.assertEqual(sa.maui_shores("North and east facing shores of Molokai and Maui."), ["north", "east"])
        self.assertEqual(sa.maui_shores("North shores of Oahu and west shores of Maui."), ["west"])

    def test_unsaid_shores(self):
        self.assertEqual(sa.maui_shores("Portions of Kauai, Oahu and Maui."), [])
        self.assertIsNone(sa.maui_shores("North shores of Oahu."))

    def test_what_without_facing(self):
        self.assertEqual(sa.what_shores("For north shores, surf 10 to 15 feet. For west facing shores, 6 to 8."),
                         ["north", "west"])

    def test_real_alert_is_north_shore(self):
        alerts = sa.maui_alerts(SAMPLE, NOW)
        self.assertEqual([(a["event"], a["shores"], a["spots"]) for a in alerts],
                         [("High Surf Advisory", ["north"], ["maliko"]),
                          ("High Surf Warning", ["north"], ["maliko"])])

    def test_unreadable_shores_count_for_both(self):
        f = feature("High Surf Advisory", "2026-12-27T03:45:00-10:00", "2026-12-28T00:00:00-10:00",
                    description="* WHAT...Large surf.\n\n* WHERE...Portions of Maui.")
        self.assertEqual(sa.maui_alerts({"features": [f]}, NOW)[0]["spots"], ["kihei", "maliko"])


class Onset(unittest.TestCase):
    """A warning from midnight tonight isn't in effect before then."""

    def setUp(self):
        # unsaid shores, so only the onset can keep the warning off Kīhei
        self.alerts = [dict(a, shores=[], spots=["kihei", "maliko"]) for a in sa.maui_alerts(SAMPLE, NOW)]
        self.before = datetime.fromisoformat("2026-12-27T08:00:00-10:00").timestamp()
        self.after = datetime.fromisoformat("2026-12-28T01:00:00-10:00").timestamp()

    def test_watch_feed(self):
        self.assertEqual([a["event"] for a in watch_feed.surf_alerts(self.alerts, "kihei", self.before)],
                         ["High Surf Advisory"])
        self.assertEqual([a["event"] for a in watch_feed.surf_alerts(self.alerts, "kihei", self.after)],
                         ["High Surf Warning"])

    def test_rating(self):
        r = rating.SurfAlerts(url=None)
        r.alerts = self.alerts
        self.assertEqual([a["event"] for a in r.now(self.before)], ["High Surf Advisory"])
        self.assertEqual([a["event"] for a in r.now(self.after)], ["High Surf Warning"])

    def test_north_shore_alert_leaves_kihei_rating(self):
        alerts = sa.maui_alerts(SAMPLE, NOW)
        self.assertEqual(rating.surf_on("kihei", alerts), [])
        self.assertEqual(len(rating.surf_on("ns", alerts)), 2)


if __name__ == "__main__":
    unittest.main()
