"""One run from a watch's and a phone's recordings (dwp #149).
cd bot && python3 -m unittest test_track_merge.py"""

import os
import sys
import unittest
from unittest import mock
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import phone_uploads  # noqa: E402
import track_merge as tm  # noqa: E402

T0 = 1_766_400_000  # 2025-12-22T10:40:00Z


def gpx(app, pts, hr=False, extra=""):
    """A GPX like the apps write: pts are (seconds after T0, lat)."""
    rows = []
    for s, lat in pts:
        h = (f"<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>{100 + s % 50}</gpxtpx:hr>"
             f"</gpxtpx:TrackPointExtension></extensions>") if hr else ""
        rows.append(f'<trkpt lat="{lat}" lon="-156.4"><time>{tm.iso(T0 + s)}</time>{h}</trkpt>')
    return (f'<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1" creator="Downwind Pro {app}" '
            f'xmlns="http://www.topografix.com/GPX/1/1" '
            f'xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1" '
            f'xmlns:dwp="https://downwind.pro/xmlschemas/recorder/v1">\n'
            f'<metadata><time>{tm.iso(T0)}</time><extensions><dwp:run activity="sup_foil" downwind="true"/>'
            f'{extra}</extensions></metadata>\n'
            f'<trk><name>Maliko</name><type>sup</type><trkseg>{"".join(rows)}</trkseg></trk></gpx>').encode()


def points(data):
    root = ET.fromstring(data)
    out = []
    for el in root.iter(f"{{{tm.GPX}}}trkpt"):
        out.append((tm.when(el.find(f"{{{tm.GPX}}}time").text) - T0, float(el.get("lat")), tm.heart(el)))
    return out


WATCH = [(s, 20.9) for s in range(0, 600)]
PHONE = [(s, 21.0) for s in range(-60, 660)]


class Kinds(unittest.TestCase):
    def test_creators(self):
        self.assertEqual(tm.device_kind("Downwind Pro watch/1.4.2"), "watch")
        self.assertEqual(tm.device_kind("Downwind Pro wear"), "watch")
        self.assertEqual(tm.device_kind("Downwind Pro phone/2.0.1"), "phone")
        self.assertIsNone(tm.device_kind("Strava"))
        self.assertIsNone(tm.device_kind(""))


class Merge(unittest.TestCase):
    def test_watch_wins_phone_fills_the_ends(self):
        w = tm.Track(gpx("watch/1", WATCH, hr=True))
        p = tm.Track(gpx("phone/1", PHONE))
        out, note = tm.merge([p, w], "watch")
        pts = points(out)
        inside = [q for q in pts if 0 <= q[0] < 600]
        self.assertTrue(all(q[1] == 20.9 for q in inside), "the watch's positions where it has them")
        self.assertEqual(len([q for q in pts if q[1] == 21.0]), 120, "the phone's before and after")
        self.assertIn("positions from the watch", note)
        self.assertIn("points from the phone", note)

    def test_phone_preferred_gets_watch_heart_rate(self):
        w = tm.Track(gpx("wear", WATCH, hr=True))
        p = tm.Track(gpx("phone", PHONE))
        out, note = tm.merge([w, p], "phone")
        pts = points(out)
        self.assertTrue(all(q[1] == 21.0 for q in pts), "only the phone's positions: it covers it all")
        self.assertEqual(len(pts), len(PHONE))
        with_hr = [q for q in pts if q[2] is not None]
        # the watch's beats run 0..599, so phone points within 10 s of them
        self.assertEqual(len(with_hr), 620)
        self.assertEqual(dict((q[0], q[2]) for q in pts)[30], 130)
        self.assertIn("heart rate added on 620 points", note)

    def test_watch_pins_kept_when_the_phone_wins(self):
        pin = (f'<wpt lat="20.9" lon="-156.4"><time>{tm.iso(T0 + 30)}</time>'
               f'<name>Marked</name><type>pin</type></wpt>')
        w = tm.Track(gpx("watch/1", WATCH).replace(b"<trk>", pin.encode() + b"<trk>"))
        p = tm.Track(gpx("phone", PHONE))
        out, note = tm.merge([w, p], "phone")
        root = ET.fromstring(out)
        kids = [c.tag.split("}")[1] for c in root]
        self.assertEqual(kids, ["metadata", "wpt", "trk"])
        self.assertIn("1 pin from the other recording", note)
        # the watch preferred: its own pin, not twice
        out, note = tm.merge([w, p], "watch")
        self.assertEqual(len(ET.fromstring(out).findall(f"{{{tm.GPX}}}wpt")), 1)
        self.assertNotIn("pin", note)

    def test_gap_in_the_preferred_is_filled(self):
        holey = [q for q in WATCH if not 200 <= q[0] < 260]
        w = tm.Track(gpx("watch/1", holey, hr=True))
        p = tm.Track(gpx("phone/1", WATCH))  # same times, so only the hole differs
        pts = points(tm.merge([w, p], "watch")[0])
        self.assertEqual([q[0] for q in pts], list(range(0, 600)))
        self.assertEqual({q[1] for q in pts if 200 <= q[0] < 260}, {20.9})
        hr = {q[0]: q[2] for q in pts}
        self.assertIsNotNone(hr[205], "the watch's beat at 199 is within 10 s")
        self.assertIsNone(hr[230], "and none in the middle of the hole")

    def test_short_hole_is_left(self):
        holey = [q for q in WATCH if not 200 <= q[0] < 210]
        w = tm.Track(gpx("watch/1", holey, hr=True))
        p = tm.Track(gpx("phone/1", [(s, 21.0) for s in range(0, 600)]))
        pts = points(tm.merge([w, p], "watch")[0])
        self.assertFalse(any(q[1] == 21.0 for q in pts))

    def test_no_watch_falls_back_to_the_other(self):
        p = tm.Track(gpx("phone/1", PHONE))
        out, note = tm.merge([p], "watch")
        self.assertEqual(len(points(out)), len(PHONE))
        self.assertIn("positions from the phone", note)

    def test_metadata_kept_and_marked(self):
        extra = '<dwp:recorder><dwp:gap from="x" to="y" seconds="60" beats="2"/></dwp:recorder>'
        w = tm.Track(gpx("watch/1", WATCH, hr=True, extra=extra))
        p = tm.Track(gpx("phone/1", PHONE))
        out, note = tm.merge([w, p], "watch")
        root = ET.fromstring(out)
        self.assertEqual(root.get("creator"), "Downwind Pro watch/1")
        self.assertIsNotNone(root.find(f".//{{{tm.DWP}}}run"))
        self.assertIsNotNone(root.find(f".//{{{tm.DWP}}}gap"))
        ev = root.find(f".//{{{tm.DWP}}}event[@kind='merged']")
        self.assertEqual(ev.text, note)
        self.assertEqual(len(root.findall(f".//{{{tm.GPX}}}trkseg")), 1)

    def test_nothing(self):
        self.assertEqual(tm.merge([], "watch"), (None, "no points"))


class Import(unittest.TestCase):
    """phone_uploads.merged: the second copy of a run finds the first's."""

    def setUp(self):
        self.files = {"w1": gpx("wear", WATCH, hr=True)}
        self.rows = [{"upload": "w1", "dwid": "run-1"}]
        self.prefer = "phone"

        def query(sql, check=False):
            if "from app_uploads" in sql:
                return self.rows
            if "track_source" in sql:
                return [{"track_source": self.prefer}]
            raise AssertionError(sql)
        for p in (mock.patch.object(phone_uploads, "query", query),
                  mock.patch.object(phone_uploads, "_gpx", lambda uid: self.files[uid])):
            p.start()
            self.addCleanup(p.stop)

    def test_second_copy_merges(self):
        data, note, others, old = phone_uploads.merged({"id": "p1", "rider": "walter"}, gpx("phone/1", PHONE))
        self.assertEqual((others, old), (["w1"], "run-1"))
        self.assertIn("positions from the phone", note)
        self.assertTrue(any(q[2] for q in points(data)))

    def test_alone(self):
        self.rows = []
        mine = gpx("phone/1", PHONE)
        self.assertEqual(phone_uploads.merged({"id": "p1", "rider": "walter"}, mine), (mine, None, [], None))

    def test_not_from_the_apps(self):
        other = gpx("phone/1", PHONE).replace(b"Downwind Pro phone/1", b"Strava")
        self.assertEqual(phone_uploads.merged({"id": "x", "rider": "walter"}, other), (other, None, [], None))

    def test_copy_that_cant_be_fetched_fails_the_import(self):
        def gone(uid):
            raise phone_uploads.Trouble("can't fetch the GPX")
        with mock.patch.object(phone_uploads, "_gpx", gone):
            with self.assertRaises(phone_uploads.Trouble):
                phone_uploads.merged({"id": "p1", "rider": "walter"}, gpx("phone/1", PHONE))


if __name__ == "__main__":
    unittest.main()
