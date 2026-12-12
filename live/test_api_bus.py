"""api_bus: dwp-api's state messages and the bot's commands (API.md, MQTT),
with a stand-in link (test_api.py's BusTest goes through a real broker)."""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import api_bus  # noqa: E402
import app_exports  # noqa: E402
import app_uploads as up  # noqa: E402
import run_events as rv  # noqa: E402
from test_app_uploads import UID, link, signed, upload  # noqa: E402
from test_run_events import Device  # noqa: E402


class FakeLink:
    def __init__(self):
        self.sent, self.topics, self.on_message = [], [], None

    def publish(self, topic, obj, db=None):
        self.sent.append((topic.removeprefix("dwp/api/"), obj))


class BusTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        path = os.path.join(self.dir.name, "e.sqlite")
        self.db = rv.connect(path)
        self.link = FakeLink()
        self.changed, self.finished = [], []
        self.bus = api_bus.Bus(self.link, lambda: rv.connect(path), people_changed=lambda: self.changed.append(1),
                               export_finished=lambda: self.finished.append(1))
        self.a = Device()
        link(self.db, self.a, "dustin", now=None)

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def sent(self, kind):
        return [m for k, m in self.link.sent if k == kind]

    def command(self, kind, **msg):
        self.link.on_message("dwp/bot/" + kind, {"id": f"c{len(self.link.sent)}", **msg})
        return self.sent("result")[-1]

    def test_subscribes_to_the_bot(self):
        self.assertEqual(self.link.topics, ["dwp/bot/+"])

    def test_claim_then_link(self):
        b = Device()
        rv.accept(self.db, *signed(b, {"events": [], "claim": "walter"}))
        pb = rv.person_of(b.key)[0]
        self.bus.person(self.db, pb)
        p = self.sent("person")[-1]["person"]
        self.assertEqual((p["person"], p["claim"], p["rider"]), (pb, "walter", None))
        r = self.command("people", person=pb[:6], action="link", rider="walter")
        self.assertEqual((r["ok"], r["value"]), (True, {"person": pb}))
        p = self.sent("person")[-1]["person"]
        self.assertEqual((p["claim"], p["rider"]), (None, "walter"))
        self.assertEqual(self.changed, [1])
        self.assertFalse(self.command("people", person="zzzz", action="link", rider="walter")["ok"])

    def test_upload_through_import_and_regear(self):
        up.accept(self.db, *upload(self.a))
        self.bus.upload(self.db, UID)
        self.assertEqual(self.sent("upload")[-1]["upload"]["state"], "queued")
        self.assertTrue(self.command("upload", upload=UID, state="importing")["ok"])
        self.assertEqual(self.sent("upload")[-1]["upload"]["state"], "importing")
        self.assertFalse(self.command("upload", upload=UID, state="importing")["ok"])  # taken already
        self.command("upload", upload=UID, state="done", report={"text": "ok", "run": 42})
        u = self.sent("upload")[-1]["upload"]
        self.assertEqual((u["state"], u["run"], u["seq"], u["done"]), ("done", 42, 0, 0))
        up.gear(self.db, *signed(self.a, {"id": UID, "foil": "unspecified", "board": None}))
        self.bus.upload(self.db, UID)
        u = self.sent("upload")[-1]["upload"]
        self.assertEqual((u["seq"], u["done"]), (1, 0))  # gear for the bot to put on the run
        self.command("upload", upload=UID, gear=1)
        u = self.sent("upload")[-1]["upload"]
        self.assertEqual((u["seq"], u["done"]), (1, 1))

    def test_export(self):
        x = app_exports.request(self.db, *signed(self.a, {}))["export"]
        self.bus.export(self.db, x["id"])
        self.assertEqual(self.sent("export")[-1]["export"]["state"], "queued")
        self.command("export", export=x["id"], state="building")
        self.command("export", export=x["id"], state="done", url="https://x/e.zip", expires=2e9, runs=3, size=10)
        self.assertEqual(self.sent("export")[-1]["export"]["state"], "done")
        self.assertEqual(self.finished, [1])

    def test_resync_sends_whats_open(self):
        up.accept(self.db, *upload(self.a))
        b = Device()
        rv.accept(self.db, *signed(b, {"events": [], "claim": "walter"}))
        app_exports.request(self.db, *signed(self.a, {}))
        self.bus.resync(self.db)
        self.assertEqual([k for k, _ in self.link.sent], ["person", "upload", "export"])

    def test_hello_resyncs(self):
        up.accept(self.db, *upload(self.a))
        self.assertTrue(self.command("hello")["ok"])
        self.assertEqual([k for k, _ in self.link.sent], ["upload", "result"])

    def test_unknown_command(self):
        self.assertFalse(self.command("nope")["ok"])


if __name__ == "__main__":
    unittest.main()
