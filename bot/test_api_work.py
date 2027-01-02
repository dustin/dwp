"""The bot's work from dwp-api's messages (api_link.py): uploads, exports,
link requests.  cd bot && python3 -m unittest test_api_work.py"""

import json
import os
import time
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_exports  # noqa: E402
import app_people  # noqa: E402
import phone_uploads  # noqa: E402


def upload(state, **kw):
    return {"id": "x", "upload": {"id": "u1", "device": "p", "rider": "dustin", "name": "r.gpx", "foil": "F4",
                                  "board": "Gator", "state": state, "taken": None, "report": None, "seq": 0,
                                  "done": 0, "run": None, "tries": 1, "stuck": False, **kw}}


class Work(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.commands, self.posts = [], []

    def tearDown(self):
        self.dir.cleanup()

    def command(self, kind, body, on_result=None):
        self.commands.append((kind, body))


class FindLostTest(unittest.TestCase):
    """Runs the database lost after their import (dwp #123)."""

    def kept(self, uid, run):
        return {"id": uid, "rider": "dustin", "name": f"{uid}.gpx", "run": run, "state": "done"}

    def test_lost_records_present_and_requeues_missing(self):
        kept = [self.kept("a", "r1"), self.kept("b", "r2"), self.kept("c", None), self.kept("d", "r4")]
        rec, again = phone_uploads.lost(kept, recorded={"d"}, present={"r1"})
        self.assertEqual(rec, [("a", "dustin", "r1"), ("c", "dustin", None)])
        self.assertEqual([u["id"] for u in again], ["b"])

    def test_recorded_upload_is_never_brought_back(self):
        # deleted or replaced since: its record outlives the run
        rec, again = phone_uploads.lost([self.kept("a", "r1")], recorded={"a"}, present=set())
        self.assertEqual((rec, again), ([], []))

    def test_record_sql(self):
        sql = phone_uploads._record_sql([("a'b", "dustin", "r1"), ("c", "walter", None)])
        self.assertIn("('a''b', 'dustin', 'r1'::uuid, now())", sql)
        self.assertIn("('c', 'walter', null, now())", sql)
        self.assertTrue(sql.startswith("insert or replace into app_uploads"))

    def test_read_only_database_queues_nothing(self):
        with mock.patch.object(phone_uploads, "run", return_value=(False, "read-only")), \
             mock.patch.object(phone_uploads, "_backend") as be:
            phone_uploads.find_lost()
        be.assert_not_called()

    def test_failed_query_queues_nothing(self):
        kept = json.dumps({"uploads": [self.kept("a", "r1")]}).encode()
        with mock.patch.object(phone_uploads, "run", return_value=(True, "")), \
             mock.patch.object(phone_uploads, "_backend", return_value=kept) as be, \
             mock.patch.object(phone_uploads, "query", side_effect=RuntimeError("no table")):
            phone_uploads.find_lost()
        be.assert_called_once_with("uploads/kept")

    def test_requeues_lost_and_says_so(self):
        kept = json.dumps({"uploads": [self.kept("a", "r1"), self.kept("b", "r2")]}).encode()
        said = []
        with mock.patch.object(phone_uploads, "run", return_value=(True, "")) as rn, \
             mock.patch.object(phone_uploads, "_backend", return_value=kept) as be, \
             mock.patch.object(phone_uploads, "query", side_effect=[[], [{"id": "r1"}]]):
            phone_uploads.find_lost(said.append)
        self.assertEqual(be.call_args_list[-1], mock.call("uploads/reimport?id=b", method="POST"))
        self.assertIn("'a', 'dustin', 'r1'::uuid", rn.call_args_list[-1].args[0][-1])
        self.assertEqual(said, ["📱 The database lost an imported run; importing again: dustin b.gpx"])


class UploadsTest(Work):
    def path(self):
        return os.path.join(self.dir.name, "u.json")

    def uploads(self):
        return phone_uploads.Uploads(self.path(), self.command, self.posts.append)

    def test_take_import_report_once(self):
        u = self.uploads()
        u.on(upload("queued"))
        u.on(upload("queued"))  # a resend
        self.assertEqual(self.commands, [("upload", {"upload": "u1", "state": "importing"})])
        with mock.patch.object(phone_uploads, "import_upload",
                               return_value=("done", {"text": "ok"}, ("t", "<b>t</b>"))) as imp:
            u.on(upload("importing"))
            u.on(upload("importing"))  # a resend: not imported twice
        self.assertEqual(imp.call_count, 1)
        self.assertEqual(self.commands[1], ("upload", {"upload": "u1", "state": "done", "report": {"text": "ok"}}))
        self.assertEqual(len(self.posts), 1)
        self.assertEqual(self.posts[0]["text"], "t")  # the "imported" event (app_work.py)
        self.uploads().on(upload("queued"))  # after a restart, a late resend
        self.assertEqual(len(self.commands), 2)

    def test_tried_again_when_queued_newer(self):
        u = self.uploads()
        u.on(upload("queued"))
        with mock.patch.object(phone_uploads, "import_upload", return_value=("failed", {"why": "it broke"}, None)):
            u.on(upload("importing"))
        self.assertEqual(self.commands[1], ("upload", {"upload": "u1", "state": "failed", "report": {"why": "it broke"}}))
        u.on(upload("queued"))  # a resend of the try it reported
        self.assertEqual(len(self.commands), 2)
        u.on(upload("queued", tries=2))  # dwp-api queued it again
        self.assertEqual(self.commands[2], ("upload", {"upload": "u1", "state": "importing"}))
        with mock.patch.object(phone_uploads, "import_upload", return_value=("done", {}, None)) as imp:
            u.on(upload("importing", tries=2))
        self.assertEqual(imp.call_count, 1)

    def test_tried_again_after_a_restart(self):
        u = self.uploads()
        u.on(upload("queued"))
        with mock.patch.object(phone_uploads, "import_upload", return_value=("failed", {"why": "it broke"}, None)):
            u.on(upload("importing"))
        u = self.uploads()  # restarted, with what it reported
        u.on(upload("queued", tries=2))
        self.assertEqual(self.commands, [("upload", {"upload": "u1", "state": "importing"}),
                                         ("upload", {"upload": "u1", "state": "failed", "report": {"why": "it broke"}}),
                                         ("upload", {"upload": "u1", "state": "importing"})])

    def test_an_older_state_file_is_read(self):
        with open(self.path(), "w") as f:
            json.dump({"taking": [], "finished": ["u1"]}, f)
        u = self.uploads()
        u.on(upload("queued"))  # the try it reported
        self.assertEqual(self.commands, [])
        u.on(upload("queued", tries=2))
        self.assertEqual(self.commands, [("upload", {"upload": "u1", "state": "importing"})])

    def test_a_stuck_upload_is_said_aloud_once(self):
        handoff = []
        u = phone_uploads.Uploads(self.path(), self.command, self.posts.append, handoff.append)
        stuck = upload("failed", stuck=True, report={"why": "duckdb failed (exit 1)\nand why"})
        u.on(stuck)
        u.on(stuck)
        self.assertEqual(self.commands, [])
        self.assertEqual(handoff, ["📱 dustin r.gpx did not import and I have stopped trying it: "
                                   "duckdb failed (exit 1). Send the file again, or have a look at "
                                   "why it did not work."])
        phone_uploads.Uploads(self.path(), self.command, self.posts.append, handoff.append).on(stuck)
        self.assertEqual(len(handoff), 1)

    def test_taken_before_a_restart_is_interrupted(self):
        self.uploads().on(upload("importing"))
        self.assertEqual(self.commands, [("upload", {"upload": "u1", "state": "failed",
                                                     "report": {"why": phone_uploads.INTERRUPTED}})])

    def test_asked_before_a_restart_still_imports(self):
        self.uploads().on(upload("queued"))
        with mock.patch.object(phone_uploads, "import_upload", return_value=("done", {}, None)) as imp:
            self.uploads().on(upload("importing"))
        self.assertEqual(imp.call_count, 1)

    def test_new_gear(self):
        with mock.patch.object(phone_uploads, "regear") as rg:
            self.uploads().on(upload("done", seq=2, done=1, run=7))
            self.uploads().on(upload("done", seq=2, done=2, run=7))
        self.assertEqual(rg.call_count, 1)


class ExportsTest(Work):
    def test_take_build_report(self):
        x = app_exports.Exports(os.path.join(self.dir.name, "x.json"), self.command, "up", "link")
        msg = {"id": "m", "export": {"id": "e1", "rider": "dustin", "state": "queued"}}
        x.on(msg)
        with mock.patch.object(app_exports, "build", return_value={"url": "https://x", "expires": 1, "runs": 2,
                                                                   "size": 3}):
            x.on({"id": "m", "export": {"id": "e1", "rider": "dustin", "state": "building"}})
        self.assertEqual(self.commands, [("export", {"export": "e1", "state": "building"}),
                                         ("export", {"export": "e1", "state": "done", "url": "https://x",
                                                     "expires": 1, "runs": 2, "size": 3})])


class RequestsTest(Work):
    def test_claim_posted_once_then_settled(self):
        r = app_people.Requests(os.path.join(self.dir.name, "r.json"))
        edits = []
        post = lambda text: self.posts.append(text) or f"$m{len(self.posts)}"  # noqa: E731
        p = {"device": "abcdef0123", "claim": "walter", "claimed": "2026-12-10T10:00:00-10:00", "n": 3,
             "last": None, "rider": None}
        r.on_device(p, post, lambda mid, t: edits.append((mid, t)))
        r.on_device(p, post, lambda mid, t: edits.append((mid, t)))
        self.assertEqual(len(self.posts), 1)
        self.assertEqual(r.link("$m1", "walter", "@d", self.command), "✅ abcdef01 is walter.")
        self.assertEqual(self.commands, [("devices", {"device": "abcdef0123", "action": "link", "rider": "walter"})])
        r.on_device({**p, "claim": None, "rider": "walter"}, post, lambda mid, t: edits.append((mid, t)))
        self.assertEqual(edits, [("$m1", "📱 Device abcdef01 asked to be walter. ✅ Linked to walter by @d.")])
        self.assertEqual(r.open, {})

    def test_test_riders_accepted_at_once(self):
        """A claim for a test rider's name is linked without an admin; the
        room still sees it, and other names still wait."""
        self.assertTrue(app_people.is_test_rider("test-user"))
        self.assertTrue(app_people.is_test_rider("testrider2"))
        self.assertTrue(app_people.is_test_rider("test-rider-7c"))
        self.assertFalse(app_people.is_test_rider("test"))
        self.assertFalse(app_people.is_test_rider("my-testrider"))
        self.assertFalse(app_people.is_test_rider("walter"))
        r = app_people.Requests(os.path.join(self.dir.name, "r.json"))
        edits, accepted = [], []
        post = lambda text: self.posts.append(text) or f"$m{len(self.posts)}"  # noqa: E731
        p = {"device": "abcdef0123", "claim": "test-user", "claimed": "2026-12-10T10:00:00-10:00", "n": 0,
             "last": None, "rider": None}
        accept = lambda name, device: accepted.append((name, device))  # noqa: E731
        r.on_device(p, post, lambda mid, t: edits.append((mid, t)), accept)
        self.assertEqual(accepted, [("test-user", "abcdef0123")])
        self.assertEqual(self.posts, ["📱 Device abcdef01 asks to be test-user. 🧪 A test rider: accepting it automatically."])
        r.on_device({**p, "claim": None, "rider": "test-user"}, post, lambda mid, t: edits.append((mid, t)), accept)
        self.assertEqual(edits, [("$m1", "📱 Device abcdef01 asked to be test-user. ✅ Linked to test-user "
                                         "by auto-accept (test rider).")])
        r.on_device({**p, "device": "99887766aa", "claim": "kai"}, post, lambda mid, t: None, accept)
        self.assertEqual(len(accepted), 1)
        self.assertIn("asks to be kai", self.posts[-1])

    def test_app_link_settles_the_request(self):
        """An admin's link from the app: the request post says who did it."""
        r = app_people.Requests(os.path.join(self.dir.name, "r.json"))
        edits = []
        post = lambda text: self.posts.append(text) or f"$m{len(self.posts)}"  # noqa: E731
        p = {"device": "abcdef0123", "claim": "kai", "claimed": "2026-12-10T10:00:00-10:00", "n": 0,
             "last": None, "rider": None}
        r.on_device(p, post, lambda mid, t: edits.append((mid, t)))
        msg = {"op": "link", "by": "dustin", "target": "abcdef0123", "rider": "kai"}
        self.assertEqual(r.app_link(msg, {"dustin"}, self.command, lambda n: None),
                         "🛠 dustin (app): link abcdef01 to kai: ❌ kai isn't a rider, and the app didn't ask to add them.")
        self.assertEqual(self.commands, [])
        added = []
        self.assertEqual(r.app_link({**msg, "new": True}, {"dustin"}, self.command, lambda n: added.append(n)),
                         "🛠 dustin (app): link abcdef01 to kai: ✅ (added kai as a new rider; their page is "
                         "kai.downwind.pro after the next publish).")
        self.assertEqual(added, ["kai"])
        self.assertEqual(self.commands, [("devices", {"device": "abcdef0123", "action": "link", "rider": "kai"})])
        r.on_device({**p, "claim": None, "rider": "kai"}, post, lambda mid, t: edits.append((mid, t)))
        self.assertEqual(edits, [("$m1", "📱 Device abcdef01 asked to be kai. ✅ Linked to kai by dustin (app).")])

    def test_admin_text(self):
        now = 1798228800  # 2026-12-25 HST
        self.assertEqual(app_people.admin_text({"op": "push", "by": "dustin", "off": True}),
                         "🛠 dustin (app): turned notifications off for everyone, Need help included; "
                         "each is posted here instead.")
        self.assertEqual(app_people.admin_text({"op": "quiet", "by": "dustin", "target": "abcdef0123"}),
                         "🛠 dustin (app): quieted abcdef01 (notifies like a guest).")
        self.assertEqual(app_people.admin_text({"op": "ban", "by": "dustin", "who": "flying-ray", "minutes": 120,
                                                "until": now + 7200, "ended": ["s1"]}, now),
                         f"🛠 dustin (app): banned flying-ray from live sharing until "
                         f"{app_people._until(now + 7200, now)}; ended 1 live session.")
        self.assertEqual(app_people.admin_text({"op": "admin-add", "by": "dustin", "rider": "walter"}),
                         "🛠 dustin (app): made walter an admin.")
        self.assertEqual(app_people.admin_text({"op": "crew-add", "by": "dustin", "rider": "jeff",
                                                "crew": "c1", "crew_name": "Kihei dawn"}),
                         "🛠 dustin (app): added jeff to the crew Kihei dawn.")
        self.assertEqual(app_people.admin_text({"op": "crew-delete", "by": "dustin", "crew": "c1", "crew_name": "Kihei"}),
                         "🛠 dustin (app): deleted the crew Kihei.")

    def test_admin_commands(self):
        calls = []

        def call(path, body=None):
            calls.append((path, body))
            return {"admins": [{"rider": "dustin"}, {"rider": "walter"}]}
        live = app_people.live_text
        self.assertEqual(live("!admin", ["Walter"], call, "@d:x"),
                         "🛠 walter has the admin controls in the apps. Admins: dustin, walter.")
        self.assertEqual(calls, [("/backend/admins", {"rider": "walter", "admin": True, "by": "@d:x"})])
        self.assertEqual(live("!admins", [], call), "🛠 Admins in the apps: dustin, walter.")
        self.assertEqual(live("!unadmin", [], call), "Use !unadmin <rider>.")

    def test_browser_linked_by_the_phone(self):
        """A rider site's browser (dwp #97) says so, and the phone's code links it."""
        r = app_people.Requests(os.path.join(self.dir.name, "r.json"))
        edits = []
        post = lambda text: self.posts.append(text) or f"$m{len(self.posts)}"  # noqa: E731
        p = {"device": "abcdef0123", "claim": "walter", "claimed": "2026-12-10T10:00:00-10:00", "n": 0,
             "last": None, "rider": None, "kind": "browser", "model": "Safari 18"}
        r.on_device(p, post, lambda mid, t: edits.append((mid, t)))
        self.assertTrue(self.posts[0].startswith("🌐 Browser abcdef01 asks to be walter (no events yet; Safari 18)."),
                        self.posts[0])
        linked = {**p, "claim": None, "rider": "walter", "vouched_by": "99887766aa"}
        r.on_device(linked, post, lambda mid, t: edits.append((mid, t)))
        self.assertEqual(edits, [("$m1", "🌐 Browser abcdef01 asked to be walter. ✅ Linked to walter.")])
        self.assertEqual(app_people.describe(linked), "abcdef01 · browser · is walter (linked by 99887766) · 0 events · on Safari 18")

    def test_people_seen_and_build(self):
        """!people says when a device last called and with which build, and
        !people <rider> lists that rider's devices from all time."""
        self.assertEqual(app_people.short_agent("DwpPhone/41 CFNetwork/1568.200.51 Darwin/24.1.0"), "DwpPhone/41")
        self.assertEqual(app_people.short_agent("DownwindPro-phone/1.0.12341 (Android 14; Google Pixel 8)"),
                         "DownwindPro-phone/1.0.12341 (Android 14; Google Pixel 8)")
        self.assertEqual(app_people.short_agent(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"),
            "Safari 18.2 (Macintosh)")
        self.assertEqual(app_people.short_agent(""), "")
        old = {"device": "0123456789", "rider": "dustin", "n": 3, "last": "2026-11-01T09:00:00-10:00",
               "seen": "2026-11-02T10:30:00-10:00", "agent": "DownwindPro-phone/1.0.900 (Android 14; sdk_gphone64_arm64)"}
        self.assertEqual(app_people.describe(old), "01234567 · is dustin · 3 events, last 11-01 09:00 · "
                         "seen 2026-11-02 10:30 · on DownwindPro-phone/1.0.900 (Android 14; sdk_gphone64_arm64)")
        asked = []

        def call(path, body=None):
            asked.append(path)
            return {"devices": [old, {"device": "fedcba9876", "rider": "walter", "n": 0}]}
        with mock.patch.object(app_people, "_call", call):
            self.assertEqual(app_people.people_text(["Dustin"]), app_people.describe(old))
            self.assertEqual(app_people.people_text(["jeff", "30"]), "No devices for jeff in the last 30 days.")
        self.assertEqual(asked, ["/backend/devices?days=0", "/backend/devices?days=30"])

    def test_push_switch(self):
        asked = []

        def call(path, body=None):
            asked.append((path, body))
            off = bool(body and body["off"])
            return {"off": off, "since": time.time() if off else None}
        live = app_people.live_text
        self.assertTrue(live("!push", ["off"], call).startswith("🔇 Notifications are off since "))
        self.assertEqual(live("!push", ["on"], call), "🔔 Notifications are on.")
        self.assertEqual(live("!push", [], call), "🔔 Notifications are on.")
        self.assertEqual(live("!push", ["maybe"], call), "Use !push, !push off or !push on.")
        self.assertEqual(asked, [("/backend/push", {"off": True}), ("/backend/push", {"off": False}), ("/backend/push", None)])

    def test_motion_switch(self):
        asked = []

        def call(path, body=None):
            asked.append((path, body))
            return {"everyone": False, "riders": {"dustin": True}}
        live = app_people.live_text
        self.assertEqual(live("!motion", [], call), "📈 Motion captures are off for everyone, except: dustin on.")
        live("!motion", ["on"], call, "room-admin")
        live("!motion", ["default", "Walter"], call)
        self.assertEqual(live("!motion", ["maybe"], call),
                         "Use !motion, !motion on|off (everyone) or !motion on|off|default <rider>.")
        self.assertEqual(asked, [("/backend/motion-switch", None),
                                 ("/backend/motion-switch", {"on": True, "by": "room-admin"}),
                                 ("/backend/motion-switch", {"on": None, "by": "bot", "rider": "walter"})])
        self.assertEqual(app_people.admin_text({"op": "motion", "by": "dustin", "rider": "walter", "on": False}),
                         "🛠 dustin (app): turned motion captures off for walter.")
        self.assertEqual(app_people.admin_text({"op": "motion", "by": "dustin", "rider": None, "on": True}),
                         "🛠 dustin (app): turned motion captures on for everyone.")

    def test_live_commands(self):
        asked = []

        def call(path, body=None):
            asked.append((path, body))
            if path == "/backend/live/end":
                return {"ended": ["s1"] if body["who"] == "flying-ray" else []}
            if path == "/backend/live/bans":
                return {"bans": []}
            return {"until": time.time() + 7200, "ended": ["s1", "e1"]}
        live = app_people.live_text
        self.assertEqual(live("!end", ["Flying-Ray"], call),
                         "⏹ Ended flying-ray's 1 live session. Their app keeps recording; live sharing is off for those.")
        self.assertEqual(live("!end", ["walter", "escort"], call), "walter has no open escort live session.")
        self.assertEqual(live("!end", ["walter", "boat"], call), "Use !end <who> [escort|run].")
        self.assertTrue(live("!ban", ["flying-ray", "2h"], call).endswith(". Ended 2 live sessions."))
        self.assertEqual(live("!ban", ["flying-ray"], call), "Use !ban <who> <time> (30m, 2h, 1d; plain numbers are minutes).")
        self.assertEqual(live("!unban", ["flying-ray"], call), "✅ flying-ray can share live again.")
        self.assertEqual(live("!bans", [], call), "Nobody is banned from live sharing.")
        self.assertEqual(asked[1], ("/backend/live/end", {"who": "walter", "kind": "escort"}))
        self.assertEqual(asked[2], ("/backend/live/ban", {"who": "flying-ray", "minutes": 120.0}))
        self.assertEqual([app_people.minutes_of(t) for t in ("30m", "2h", "1.5h", "1d", "45", "0", "soon")],
                         [30, 120, 90, 1440, 45, None, None])

    def test_forgotten(self):
        r = app_people.Requests(os.path.join(self.dir.name, "r.json"))
        r.open["$m"] = {"device": "abcdef0123", "claim": "walter", "claimed": "2026-12-10T10:00:00-10:00"}
        edits = []
        r.on_device({"device": "abcdef0123", "n": 0, "claim": None, "refused": None, "rider": None},
                    lambda t: None, lambda mid, t: edits.append((mid, t)))
        self.assertEqual((edits, r.open), ([("$m", "📱 Device abcdef01 asked to be walter. 🗑 Forgotten.")], {}))

    def test_says_what_the_device_is_and_where_it_came_from(self):
        r = app_people.Requests(os.path.join(self.dir.name, "r.json"))
        r.on_device({"device": "abcdef0123", "claim": "walter", "claimed": "2026-12-10T10:00:00-10:00", "n": 0,
                     "model": "Pixel Watch 3", "os": "Android 15 (SDK 35)", "ver": "1.0.2",
                     "via": "a friend", "ip": "203.0.113.9"}, self.posts.append, lambda mid, t: None)
        self.assertEqual(len(self.posts), 1)
        for bit in ("Pixel Watch 3", "Android 15 (SDK 35)", "app 1.0.2", "heard via \"a friend\"", "from 203.0.113.9"):
            self.assertIn(bit, self.posts[0])

    def test_a_refusal_says_who_to_ask(self):
        r = app_people.Requests(os.path.join(self.dir.name, "r.json"))
        r.open["$m"] = {"device": "abcdef0123", "claim": "walter", "claimed": "2026-12-10T10:00:00-10:00"}
        edits = []
        r.on_device({"device": "abcdef0123", "claim": None, "refused": "walter", "rider": None, "why": "not approved"},
                    lambda t: None, lambda mid, t: edits.append((mid, t)))
        self.assertEqual(edits, [("$m", "📱 Device abcdef01 asked to be walter. ❌ Refused. "
                                         "They can email support@downwind.pro to sort it out.")])

    def test_expires(self):
        r = app_people.Requests(os.path.join(self.dir.name, "r.json"))
        r.open["$m"] = {"device": "abcdef0123", "claim": "walter", "claimed": "2026-12-10T10:00:00-10:00"}
        edits = []
        r.expire(lambda mid, t: edits.append(mid), now=1_000_000_000)
        self.assertEqual(edits, [])
        r.expire(lambda mid, t: edits.append(mid), now=3_000_000_000)
        self.assertEqual((edits, r.open), (["$m"], {}))


if __name__ == "__main__":
    unittest.main()
