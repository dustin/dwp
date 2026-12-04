"""Tests for app_exports.py:  python3 -m unittest live/test_app_exports.py"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_exports as ax  # noqa: E402
import run_events as rv  # noqa: E402
from test_app_uploads import link, signed  # noqa: E402
from test_run_events import Device  # noqa: E402

T0 = 1_800_000_000
TOKEN = "ab" * 32


class ExportsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = rv.connect(os.path.join(self.dir.name, "events.sqlite"))
        self.walter, self.fan = Device(), Device()
        link(self.db, self.walter, "walter")

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def ask(self, dev, now=T0, **kw):
        return ax.request(self.db, *signed(dev, kw), now=now)["export"]

    def test_only_linked_riders(self):
        with self.assertRaises(rv.Refused):
            self.ask(self.fan)

    def test_whole_life(self):
        e = self.ask(self.walter, platform="apns", app="pro.downwind.app", token=TOKEN)
        self.assertEqual(e["state"], "queued")
        self.assertEqual(self.ask(self.walter)["id"], e["id"])  # asking again: the same one
        self.assertEqual([w["id"] for w in ax.waiting(self.db, now=T0)], [e["id"]])
        ax.move(self.db, e["id"], "building", {}, now=T0 + 1)
        self.assertEqual(ax.waiting(self.db, now=T0 + 2), [])
        with self.assertRaises(rv.Refused):
            ax.move(self.db, e["id"], "done", {"url": "http://x", "expires": T0}, now=T0 + 3)
        ax.move(self.db, e["id"], "done", {"url": "https://x/a.zip", "expires": T0 + 7 * 86400,
                                           "runs": 148, "size": 12_300_000}, now=T0 + 60)
        st = ax.status(self.db, *signed(self.walter, {}), now=T0 + 61)["export"]
        self.assertEqual((st["state"], st["url"], st["runs"]), ("done", "https://x/a.zip", 148))
        self.assertEqual(ax.status(self.db, *signed(self.walter, {}), now=T0 + 8 * 86400)["export"]["state"], "expired")
        # the token from the second ask (none) replaced the first, so nothing is sent
        sent = []
        self.assertEqual(ax.notify(self.db, lambda d, m: sent.append(m) or "ok"), 0)
        self.assertEqual(sent, [])

    def test_notifies_once(self):
        e = self.ask(self.walter, platform="fcm", app="pro.downwind.app", token="tok:en_-" * 3)
        ax.move(self.db, e["id"], "failed", {"why": "no runs"}, now=T0 + 5)
        sent = []
        self.assertEqual(ax.notify(self.db, lambda d, m: sent.append((d["platform"], m)) or "ok"), 1)
        self.assertEqual(ax.notify(self.db, lambda d, m: sent.append((d["platform"], m)) or "ok"), 0)
        self.assertEqual(sent[0][0], "fcm")
        self.assertEqual(sent[0][1]["data"], {"kind": "export", "session": e["id"], "state": "failed"})
        self.assertEqual(self.ask(self.walter, now=T0 + 10)["state"], "queued")  # a new one after

    def test_stale_build_listed_again(self):
        e = self.ask(self.walter)
        ax.move(self.db, e["id"], "building", {}, now=T0)
        self.assertEqual([w["state"] for w in ax.waiting(self.db, now=T0 + ax.STALE + 1)], ["building"])

    def test_bad_push_token_refused(self):
        with self.assertRaises(rv.Refused):
            self.ask(self.walter, platform="apns", app="pro.downwind.app", token="not hex!")


if __name__ == "__main__":
    unittest.main()
