"""Tests for app_push.py:  python3 -m unittest live/test_app_push.py"""

import os
import sys
import tempfile
import unittest
import unittest.mock
from datetime import timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_live as lv  # noqa: E402
import app_push as ap  # noqa: E402
import run_events as rv  # noqa: E402
from test_app_live import T0, batch  # noqa: E402
from test_app_uploads import link, signed  # noqa: E402
from test_run_events import NOW, Device  # noqa: E402

TOKEN = "ab" * 32
S1 = "6B1D2C3E-1111-4222-8333-000000000001"
S2 = "6B1D2C3E-1111-4222-8333-000000000002"


class PushTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = rv.connect(os.path.join(self.dir.name, "events.sqlite"))
        self.walter, self.dustin, self.fan = Device(), Device(), Device()
        link(self.db, self.walter, "walter")
        link(self.db, self.dustin, "dustin")
        self.sent = []

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def register(self, dev, **kw):
        body = {"platform": "apns", "app": "pro.downwind.app", "token": TOKEN,
                "riders": "all", "started": True, "ended": True, **kw}
        return ap.register(self.db, *signed(dev, body), now=T0)

    def send(self, device, msg):
        self.sent.append((device["person"], msg["title"]))
        return "ok"

    def live(self, dev, pts, sid=S1, **kw):
        lv.accept(self.db, *batch(dev, pts, sid=sid, **kw), now=T0 + max(pts) + 1)

    def tick(self, now):
        self.sent = []
        return ap.tick(self.db, self.send, now=now)

    def test_register_and_unregister(self):
        self.assertEqual(self.register(self.fan, riders=["Walter"]),
                         {"ok": True, "riders": ["walter"], "started": True, "ended": True, "messages": False,
                          "help": True, "replays": False, "guests": False, "arriving": [],
                          "going": False})
        self.assertEqual(self.db.execute("SELECT count(*) FROM push_devices").fetchone()[0], 1)
        self.register(self.fan, token=None)
        self.assertEqual(self.db.execute("SELECT count(*) FROM push_devices").fetchone()[0], 0)
        self.register(self.fan, started=False, ended=False)  # help requests still come through
        self.assertEqual(self.db.execute("SELECT count(*) FROM push_devices").fetchone()[0], 1)
        self.register(self.fan, started=False, ended=False, help=False)
        self.assertEqual(self.db.execute("SELECT count(*) FROM push_devices").fetchone()[0], 0)

    def plan(self, dev, cmd, at=None, after=0, run="2026-12-01/kihei/14"):
        ev = dev.ev(cmd, run, **({"at": at} if at else {}))
        rv.accept(self.db, *dev.batch(ev), now=NOW + timedelta(seconds=after))

    def going_fans(self, **kw):
        self.register(self.fan, started=False, ended=False, going=True, **kw)
        return rv.person_of(self.fan.key)[0]

    def test_going_notifies_after_it_settles(self):
        fan = self.going_fans()
        self.register(self.walter, going=True)
        self.register(self.dustin)  # going off
        self.plan(self.walter, "going", "14:30")
        self.tick(T0 + 10)
        self.assertEqual(self.sent, [])  # not settled yet
        self.tick(T0 + ap.SETTLE + 1)
        self.assertEqual(self.sent, [(fan, "Walter is going to Kīhei at 14:30")])
        self.tick(T0 + ap.SETTLE + 30)
        self.assertEqual(self.sent, [])  # once

    def test_moved_and_taken_back(self):
        fan = self.going_fans()
        self.plan(self.walter, "going", "14:30")
        self.tick(T0 + ap.SETTLE + 1)
        self.plan(self.walter, "going", "15:00", after=100)
        self.tick(T0 + 100 + ap.SETTLE + 1)
        self.assertEqual(self.sent, [(fan, "Walter is going to Kīhei now at 15:00")])
        self.plan(self.walter, "not-going", after=200)
        self.tick(T0 + 200 + ap.SETTLE + 1)
        self.assertEqual(self.sent, [(fan, "Walter isn't going to Kīhei at 15:00 anymore")])

    def test_quick_undo_sends_nothing(self):
        self.going_fans()
        self.plan(self.walter, "going", "14:30")
        self.plan(self.walter, "not-going", after=5)
        self.assertEqual(self.tick(T0 + ap.SETTLE + 10)[0][2], 0)
        self.assertEqual(self.sent, [])

    def test_second_device_same_plan_is_quiet(self):
        self.going_fans()
        watch = Device()
        link(self.db, watch, "walter")
        self.plan(self.walter, "going", "14:30")
        self.tick(T0 + ap.SETTLE + 1)
        self.plan(watch, "going", "14:30", after=100)
        self.tick(T0 + 100 + ap.SETTLE + 1)
        self.assertEqual(self.sent, [])

    def test_going_body_names_the_others(self):
        self.going_fans()
        sent = []
        self.plan(self.dustin, "going", "14:00")
        self.plan(self.fan, "going", "14:30")  # unlinked: one more
        self.plan(self.walter, "going", "14:30", after=100)
        ap.tick(self.db, lambda d, m: sent.append(m) or "ok", now=T0 + 100 + ap.SETTLE + 1)
        self.assertEqual([m["body"] for m in sent if m["title"].startswith("Walter")],
                         ["Also going: Dustin and 1 more."])
        self.assertEqual(sent[-1]["data"]["url"], "https://downwind.pro/kihei.html")

    def test_going_follows_riders_hidden_and_start_time(self):
        self.going_fans(riders=["dustin"])
        self.plan(self.walter, "going", "14:30")
        self.tick(T0 + ap.SETTLE + 1)
        self.assertEqual(self.sent, [])
        self.going_fans()
        rv.change(self.db, rv.person_of(self.dustin.key)[0], "hide", now=NOW)
        self.plan(self.dustin, "going", "14:30")
        self.tick(T0 + ap.SETTLE + 1)
        self.assertEqual(self.sent, [])
        self.plan(self.walter, "going", "08:30", run="2026-12-01/kihei/08", after=100)
        self.tick(T0 + 3600)  # 09:00, the run has started
        self.assertEqual(self.sent, [])

    def test_going_tomorrow_says_so(self):
        fan = self.going_fans()
        self.plan(self.walter, "going", "07:00", run="2026-12-02/maliko/07")
        self.tick(T0 + ap.SETTLE + 1)
        self.assertEqual(self.sent, [(fan, "Walter is going to Maliko tomorrow at 07:00")])

    def test_register_refuses(self):
        for bad in ({"platform": "fax"}, {"app": "com.example"}, {"token": "not hex!"}, {"riders": "some"}):
            with self.assertRaises(rv.Refused):
                self.register(self.fan, **bad)
        body, sig = signed(self.fan, {"platform": "apns", "app": "pro.downwind.app", "token": TOKEN,
                                      "started": True})
        with self.assertRaises(rv.Refused):
            ap.register(self.db, body, sig[:-4] + "AAA=")

    def test_started_and_finished_not_to_the_rider(self):
        self.register(self.fan)
        self.register(self.walter)  # his own run: never told
        self.live(self.walter, range(0, 10))
        self.tick(T0 + 20)
        self.assertEqual(self.sent, [(rv.person_of(self.fan.key)[0], "Walter started a run at Maliko")])
        self.tick(T0 + 30)
        self.assertEqual(self.sent, [])  # once
        self.live(self.walter, range(10, 20), ended=True)
        self.tick(T0 + 30)
        self.assertEqual(self.sent, [])  # waits to see whether he carries on
        self.tick(T0 + 30 + ap.RESTART)
        self.assertEqual([t for _, t in self.sent], ["Walter finished a run at Maliko"])

    def test_escorts_never_notify(self):
        self.register(self.fan)
        self.live(self.walter, range(0, 10), escort={"label": None, "for": []}, ended=True)
        self.tick(T0 + 20 + ap.RESTART)
        self.assertEqual(self.sent, [])

    def test_quiet_run_ends(self):
        self.register(self.fan)
        self.live(self.walter, range(0, 10))
        self.tick(T0 + 20)
        self.tick(T0 + 9 + lv.ACTIVE - 1)
        self.assertEqual(self.sent, [])
        self.tick(T0 + 9 + lv.ACTIVE + ap.RESTART + 1)
        self.assertEqual([t for _, t in self.sent], ["Walter's run at Maliko went quiet"])

    def test_restart_carries_the_run_on(self):
        self.register(self.fan)
        self.live(self.walter, range(0, 10))
        self.tick(T0 + 20)
        self.live(self.walter, range(10, 20), ended=True)
        # the watch restarts recording two minutes later: a new session
        body = batch(self.walter, range(140, 150), sid=S2)
        lv.accept(self.db, *body, now=T0 + 150)
        self.db.execute("UPDATE live_sessions SET started = ? WHERE id = ?", (T0 + 140, S2))
        self.tick(T0 + 160)
        self.tick(T0 + 160 + ap.RESTART)
        self.assertEqual(self.sent, [])  # no second start, and the first part didn't "finish"
        self.live(self.walter, range(150, 160), sid=S2, ended=True)
        self.tick(T0 + 200 + ap.RESTART)
        self.assertEqual([t for _, t in self.sent], ["Walter finished a run at Maliko"])
        msg = ap.message(self.db, {"kind": "ended", "s": self.db.execute(
            "SELECT * FROM live_sessions WHERE id = ?", (S2,)).fetchone()})
        self.assertTrue(msg["body"].startswith("3 min"), msg)  # counted from the first session

    def test_follows_chosen_riders_and_switches(self):
        self.register(self.fan, riders=["dustin"])
        self.register(self.dustin, ended=False)
        self.live(self.walter, range(0, 10))
        self.tick(T0 + 20)
        self.assertEqual(self.sent, [(rv.person_of(self.dustin.key)[0], "Walter started a run at Maliko")])
        self.live(self.walter, range(10, 20), ended=True)
        self.tick(T0 + 30 + ap.RESTART)
        self.assertEqual(self.sent, [])

    def say(self, dev, text, at, urgent=False, sid=S1, mid=None):
        m = {"id": mid or f"{int(at):08d}-msg", "t": T0 + at, "text": text, "urgent": urgent}
        lv.accept(self.db, *batch(dev, [at], sid=sid, messages=[m]), now=T0 + at + 1)

    def test_messages_go_to_followers_who_want_them(self):
        fan, plain = rv.person_of(self.fan.key)[0], rv.person_of(self.dustin.key)[0]
        self.register(self.fan, messages=True, riders=["walter"])
        self.register(self.dustin)  # started/ended only
        self.register(self.walter, messages=True)  # his own: never
        self.live(self.walter, range(0, 10))
        self.tick(T0 + 20)
        self.say(self.walter, "Going to be a while", 30)
        self.tick(T0 + 40)
        self.assertEqual(self.sent, [(fan, "Walter: Going to be a while")])
        self.tick(T0 + 50)
        self.assertEqual(self.sent, [])  # once
        self.say(self.dustin, "Heading in", 60, sid=S2)  # fan follows only Walter; Walter wants all
        self.tick(T0 + 70)
        walter = rv.person_of(self.walter.key)[0]
        self.assertEqual([x for x in self.sent if ":" in x[1]], [(walter, "Dustin: Heading in")])
        self.assertNotIn(plain, [p for p, _ in self.sent])

    def test_destination_change_notifies_message_followers(self):
        fan = rv.person_of(self.fan.key)[0]
        self.register(self.fan, messages=True, riders=["walter"])
        self.register(self.dustin)  # started/ended only
        kanaha = {"name": "Kanaha", "lat": 20.91, "lon": -156.3}
        self.live(self.walter, range(0, 10), destination=kanaha)  # with the first batch: no alert
        self.tick(T0 + 20)
        self.assertEqual([x for x in self.sent if "heading" in x[1]], [])
        self.live(self.walter, range(10, 60), destination=kanaha)  # unchanged
        self.tick(T0 + 70)
        self.assertEqual(self.sent, [])
        kaa = dict(kanaha, name="Ka'a")
        self.live(self.walter, range(60, 70), destination=kaa)
        (n,) = [n for n in ap.due(self.db, T0 + 80) if n["kind"] == "destination"]
        self.assertIn("km", ap.message(self.db, n)["body"])
        self.tick(T0 + 80)
        self.assertEqual(self.sent, [(fan, "Walter is heading to Ka'a")])
        self.tick(T0 + 90)
        self.assertEqual(self.sent, [])  # once
        self.live(self.walter, range(90, 95), destination=None)  # cleared: nothing
        self.live(self.walter, range(95, 100), destination=kanaha)
        self.live(self.walter, range(100, 105), destination=kaa)  # only the latest
        self.tick(T0 + 110)
        self.assertEqual(self.sent, [(fan, "Walter is heading to Ka'a")])

    def test_unknown_riders_only_when_asked(self):
        guest = Device()  # never linked: live as a made-up name
        fan, other = rv.person_of(self.fan.key)[0], rv.person_of(self.dustin.key)[0]
        self.register(self.fan, guests=True)
        self.register(self.dustin)  # all riders, but not unknown ones
        self.register(guest)  # its own runs: never
        self.live(guest, range(0, 10))
        self.tick(T0 + 20)
        name = lv.guest_name(rv.person_of(guest.key)[0]).title()
        self.assertEqual(self.sent, [(fan, f"{name} started a run at Maliko")])
        self.assertNotIn(other, [p for p, _ in self.sent])

    def test_arriving_soon(self):
        fan, other = rv.person_of(self.fan.key)[0], rv.person_of(self.dustin.key)[0]
        today = ap.datetime.fromtimestamp(T0, ap.HST).date().isoformat()
        # Follows nobody, but asked about Walter by name: that's enough.
        self.register(self.fan, started=False, ended=False, help=False, riders=[],
                      arriving=[{"rider": "Walter", "minutes": 10, "day": today}])
        self.register(self.dustin, started=False, ended=False, arriving=[{"rider": "walter", "minutes": 5, "every": True}])
        # Heading north at 11 m/s; the beach 5.5 km on: about 8 min.
        dest = {"name": "Ka'a", "lat": 20.9199 + 0.05, "lon": -156.3}
        self.live(self.walter, range(0, 200), destination=dest)
        self.tick(T0 + 201)
        self.assertEqual(self.sent, [(fan, "Walter is about 8 min from Ka'a")])
        self.tick(T0 + 202)
        self.assertEqual(self.sent, [])  # once
        self.assertEqual(self.db.execute("SELECT fired FROM push_arrivals WHERE person = ?", (fan,)).fetchone()[0], today)
        # Sending the same request again keeps it used; another day's doesn't count today.
        self.register(self.fan, started=False, ended=False, help=False, riders=[],
                      arriving=[{"rider": "walter", "minutes": 10, "day": today}])
        self.assertEqual(self.db.execute("SELECT fired FROM push_arrivals WHERE person = ?", (fan,)).fetchone()[0], today)
        self.register(self.walter, started=False, ended=False, arriving=[{"rider": "dustin", "minutes": 30, "day": "2026-01-01"}])
        self.live(self.dustin, range(0, 200), sid=S2, destination=dest)
        self.tick(T0 + 203)
        self.assertEqual(self.sent, [])
        # Dropping every request (and every switch) unregisters.
        self.register(self.fan, started=False, ended=False, help=False)
        self.assertEqual(self.db.execute("SELECT count(*) FROM push_arrivals WHERE person = ?", (fan,)).fetchone()[0], 0)
        self.assertEqual(self.register(self.fan, arriving=5)["arriving"], [])  # the old app's number: ignored
        for bad in ([{"rider": "walter", "minutes": 0}], [{"rider": "walter", "minutes": 5, "day": "soon"}], "x"):
            with self.assertRaises(rv.Refused):
                self.register(self.fan, arriving=bad)

    def test_help_reaches_everyone_and_so_does_the_answer(self):
        fan, other = rv.person_of(self.fan.key)[0], rv.person_of(self.dustin.key)[0]
        self.register(self.fan, started=False, ended=False, riders=["jeff"])  # follows nobody here
        self.register(self.dustin, help=False)  # turned help requests off
        self.live(self.walter, range(0, 10))
        self.tick(T0 + 20)
        self.sent = []
        self.say(self.walter, "Need help", 30, urgent=True)
        (n,) = [n for n in ap.due(self.db, T0 + 40) if n["kind"] == "message"]
        msg = ap.message(self.db, n)
        self.assertTrue(msg["urgent"])
        self.assertIn("Last position 20.90", msg["body"])
        self.tick(T0 + 40)
        self.assertEqual(self.sent, [(fan, "Walter: Need help")])
        self.say(self.walter, "I'm OK", 50)
        self.tick(T0 + 60)
        self.assertEqual(self.sent, [(fan, "Walter: I'm OK")])
        self.say(self.walter, "Heading in", 70)  # plain again: only for those who follow messages
        self.tick(T0 + 80)
        self.assertEqual(self.sent, [])
        self.assertNotIn(other, [p for p, _ in self.sent])

    def test_urgent_apns_is_time_sensitive(self):
        sent = {}

        class Fake(ap.APNs):
            def __init__(self):
                self.log = print

            def token(self):
                return "jwt"

            class client:
                @staticmethod
                def post(url, json, headers):
                    sent["body"] = json

                    class R:
                        status_code = 200
                    return R()
        dev = {"platform": "apns", "token": TOKEN, "app": "pro.downwind.app", "person": "p" * 32}
        msg = {"title": "Walter: Need help", "body": "x", "urgent": True,
               "data": {"kind": "message", "session": S1}}
        self.assertEqual(Fake()(dev, msg), "ok")
        self.assertEqual(sent["body"]["aps"]["interruption-level"], "time-sensitive")
        Fake()(dev, {**msg, "urgent": False})
        self.assertNotIn("interruption-level", sent["body"]["aps"])

    def test_old_news_is_never_sent(self):
        self.register(self.fan)
        self.live(self.walter, range(0, 10), ended=True)
        done = self.tick(T0 + ap.LATE + 60)
        self.assertEqual(self.sent, [])
        self.assertEqual(sorted(k for _, k, _ in done), ["ended", "started"])
        self.assertEqual(self.tick(T0 + ap.LATE + 120), [])

    def test_gone_token_is_dropped(self):
        self.register(self.fan)
        self.live(self.walter, range(0, 10))
        ap.tick(self.db, lambda d, m: "gone", now=T0 + 20)
        self.assertEqual(self.db.execute("SELECT count(*) FROM push_devices").fetchone()[0], 0)

    def test_replays_only_when_asked(self):
        self.register(self.fan)
        self.live(self.walter, range(0, 10))
        self.db.execute("UPDATE live_sessions SET replay_of = 'gpx:run.gpx'")
        self.tick(T0 + 20)
        self.assertEqual(self.sent, [])

    def test_replay_says_so(self):
        self.register(self.fan, replays=True)
        self.live(self.walter, range(0, 10))
        self.db.execute("UPDATE live_sessions SET replay_of = 'gpx:run.gpx'")
        self.tick(T0 + 20)
        self.assertEqual([t for _, t in self.sent], ["Replay: Walter's run at Maliko"])

    def test_a_replay_s_person_is_not_a_device(self):
        """#74: a replay's person is "replay", which isn't a key hash."""
        self.register(self.fan, replays=True)
        self.live(self.walter, range(0, 10))
        self.db.execute("UPDATE live_sessions SET replay_of = 'gpx:run.gpx', person = 'replay'")
        self.tick(T0 + 20)
        self.assertEqual([t for _, t in self.sent], ["Replay: Walter's run at Maliko"])

    def test_next_due_is_the_end_wait_then_nothing(self):
        """The sender sleeps until a deadline the log already holds, and with
        none waits for a poke alone: no ticks while nothing is due."""
        self.assertIsNone(ap.next_due(self.db, now=T0))
        self.live(self.walter, range(0, 10))
        self.tick(T0 + 20)  # started handled
        self.assertEqual(ap.next_due(self.db, now=T0 + 20), T0 + 9 + lv.ACTIVE + 1)  # a quiet end
        self.live(self.walter, [10], ended=True)
        ended = self.db.execute("SELECT ended FROM live_sessions").fetchone()[0]
        self.assertEqual(ap.next_due(self.db, now=T0 + 20), ended + ap.RESTART + 1)
        self.tick(ended + ap.RESTART + 1)
        self.assertIsNone(ap.next_due(self.db, now=ended + ap.RESTART + 2))

    def test_the_waker_runs_the_sender_on_a_poke(self):
        import threading
        w, ticks = ap.Waker(), []
        real = ap.tick
        done = threading.Event()

        def counting(db, send, now=None):
            ticks.append(1)
            if len(ticks) == 2:
                done.set()
            return real(db, send, now)
        old_gap = ap.GAP
        ap.GAP = 0
        try:
            with unittest.mock.patch.object(ap, "tick", counting):
                threading.Thread(target=ap.run, args=(os.path.join(self.dir.name, "events.sqlite"),
                                                      self.send, lambda m: None, w), daemon=True).start()
                for _ in range(100):
                    if ticks:
                        break
                    threading.Event().wait(0.01)
                self.assertEqual(len(ticks), 1)  # the first, then it waits
                threading.Event().wait(0.2)
                self.assertEqual(len(ticks), 1)
                w.poke()
                self.assertTrue(done.wait(2))
        finally:
            ap.GAP = old_gap

    def test_replays_skip_the_restart_rule(self):
        self.register(self.fan, replays=True)
        self.live(self.walter, range(0, 10), ended=True)
        self.db.execute("UPDATE live_sessions SET replay_of = 'gpx:run.gpx'")
        self.tick(T0 + 20)
        self.assertEqual([t for _, t in self.sent], ["Replay: Walter's run at Maliko",
                                                     "Replay of Walter's run at Maliko ended"])
        # played again a minute later: notifies again
        lv.accept(self.db, *batch(self.walter, range(60, 70), sid=S2, ended=True), now=T0 + 71)
        self.db.execute("UPDATE live_sessions SET replay_of = 'gpx:run.gpx', started = ? WHERE id = ?", (T0 + 60, S2))
        self.tick(T0 + 80)
        self.assertEqual(len(self.sent), 2)


class FcmTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.db = rv.connect(os.path.join(self.dir.name, "events.sqlite"))
        self.fan = Device()

    def tearDown(self):
        self.db.close()
        self.dir.cleanup()

    def test_fcm_token_kept_as_is(self):
        tok = "dQw4w9WgXcQ:APA91bH-Ab_Cd" + "x" * 140
        body = {"platform": "fcm", "app": "pro.downwind.app", "token": tok, "riders": "all",
                "started": True, "ended": False}
        ap.register(self.db, *signed(self.fan, body), now=T0)
        self.assertEqual(self.db.execute("SELECT token, platform FROM push_devices").fetchone()[:], (tok, "fcm"))
        with self.assertRaises(rv.Refused):
            ap.register(self.db, *signed(self.fan, {**body, "token": "bad token!"}), now=T0)

    def test_senders_route_by_platform(self):
        got = []
        s = ap.Senders(apns=lambda d, m: got.append(("apns", d["platform"])) or "ok",
                       fcm=lambda d, m: got.append(("fcm", d["platform"])) or "ok")
        for p in ("apns", "apns-sandbox", "fcm"):
            self.assertEqual(s({"platform": p}, {}), "ok")
        self.assertEqual(got, [("apns", "apns"), ("apns", "apns-sandbox"), ("fcm", "fcm")])
        self.assertEqual(ap.Senders(apns=lambda d, m: "ok")({"platform": "fcm"}, {}), "failed")
        self.assertFalse(ap.Senders())

    def test_fcm_body_is_data_only_strings(self):
        msg = {"title": "Walter started a run", "body": "Tap to follow live.",
               "data": {"kind": "started", "rider": "walter", "session": S1, "replay": False, "url": "u"}}
        b = ap.FCM.body({"token": "t"}, msg)["message"]
        self.assertNotIn("notification", b)
        self.assertEqual(b["data"]["replay"], "0")
        self.assertTrue(all(isinstance(v, str) for v in b["data"].values()))
        self.assertEqual(b["android"]["priority"], "high")

    def test_rs256_assertion_verifies(self):
        import base64
        import json
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import padding, rsa
        f = ap.FCM.__new__(ap.FCM)
        f.key, f.email, f.token_uri = rsa.generate_private_key(public_exponent=65537, key_size=2048), \
            "sender@p.iam.gserviceaccount.com", "https://oauth2.googleapis.com/token"
        head, claims, sig = f.assertion(T0).split(".")

        def unb64(s):
            return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
        c = json.loads(unb64(claims))
        self.assertEqual((c["iss"], c["aud"], c["exp"] - c["iat"]), (f.email, f.token_uri, 3600))
        f.key.public_key().verify(unb64(sig), f"{head}.{claims}".encode(), padding.PKCS1v15(), hashes.SHA256())


class JwtTest(unittest.TestCase):
    def test_es256_token_verifies(self):
        import base64
        import json
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import ec
        from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
        apns = ap.APNs.__new__(ap.APNs)  # no HTTP client needed
        apns.key, apns.key_id, apns.team_id, apns.jwt, apns.jwt_at = \
            ec.generate_private_key(ec.SECP256R1()), "ABC123DEFG", "N6X26WACUN", None, 0
        tok = apns.token()
        self.assertIs(apns.token(), tok)  # reused until it's old

        def unb64(s):
            return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
        head, claims, sig = tok.split(".")
        self.assertEqual(json.loads(unb64(head)), {"alg": "ES256", "kid": "ABC123DEFG"})
        self.assertEqual(json.loads(unb64(claims))["iss"], "N6X26WACUN")
        raw = unb64(sig)
        der = encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big"))
        apns.key.public_key().verify(der, f"{head}.{claims}".encode(), ec.ECDSA(hashes.SHA256()))


if __name__ == "__main__":
    unittest.main()
