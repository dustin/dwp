"""nearest_land.Coast: the shortcut for points far from every coast."""

import os
import sys
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import nearest_land  # noqa: E402


def square(lat, lon, d=0.2):
    return [[(lat, lon), (lat, lon + d), (lat + d, lon + d), (lat + d, lon)]]


# Maui-ish and Hood River-ish: the ocean and the West Coast lie between.
ISLANDS = [square(20.7, -156.5), square(45.6, -121.6)]


class FarTest(unittest.TestCase):
    def setUp(self):
        self.coast = nearest_land.Coast(ISLANDS)

    def test_between_the_coasts_is_far(self):
        # Inside the box both make, but nowhere near either (northern California).
        t0 = time.monotonic()
        with mock.patch.object(self.coast, "scan", wraps=self.coast.scan) as scan:
            got = [self.coast.nearest(38.0 + i * 1e-4, -123.0) for i in range(200)]
        self.assertLess(time.monotonic() - t0, 2)
        self.assertEqual(scan.call_count, 1)  # one full scan per FAR_CELL square
        self.assertEqual(got[0], self.coast.scan(38.0, -123.0, {}))

    def test_near_a_coast_searches_rings(self):
        with mock.patch.object(self.coast, "scan", side_effect=AssertionError("full scan")):
            self.assertEqual(self.coast.nearest(20.6, -156.4), (20.7, -156.4))
            # half a degree out: the ring search finds it
            lat, lon = self.coast.nearest(20.2, -156.4)
        self.assertAlmostEqual(lat, 20.7)
        self.assertAlmostEqual(lon, -156.4)
        self.assertEqual(self.coast.far, {})

    def test_on_land_is_itself(self):
        self.assertEqual(self.coast.nearest(45.7, -121.5), (45.7, -121.5))


if __name__ == "__main__":
    unittest.main()
