"""recorder.py: what the apps put in a GPX beside the track.

    python3 -m unittest db/test_recorder.py
"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import recorder  # noqa: E402

GPX = """<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="Downwind Pro watch/1" xmlns="http://www.topografix.com/GPX/1/1"
 xmlns:dwp="https://downwind.pro/xmlschemas/recorder/v1">
<metadata><time>2026-12-24T20:00:00.000Z</time></metadata>
<wpt lat="20.7500000" lon="-156.4600000"><time>2026-12-24T20:10:03.400Z</time><name>Marked 10:10:03</name><type>pin</type></wpt>
<wpt lat="20.8" lon="-156.5"><time>2026-12-24T20:11:00Z</time><name>a Garmin waypoint</name></wpt>
<wpt lat="x" lon="-156.5"><time>2026-12-24T20:12:00Z</time><type>pin</type></wpt>
<wpt lat="20.8" lon="-156.5"><type>pin</type></wpt>
<trk><trkseg><trkpt lat="20.75" lon="-156.46"><time>2026-12-24T20:10:03Z</time></trkpt></trkseg></trk>
</gpx>
"""


class Pins(unittest.TestCase):
    def test_only_pins_with_a_time_and_place(self):
        with tempfile.NamedTemporaryFile("w", suffix=".gpx", delete=False) as f:
            f.write(GPX)
        try:
            self.assertEqual(recorder.pins(f.name),
                             [("2026-12-24T20:10:03.400Z", 20.75, -156.46, "Marked 10:10:03")])
            self.assertEqual(recorder.rows(f.name), [])
        finally:
            os.unlink(f.name)


if __name__ == "__main__":
    unittest.main()
