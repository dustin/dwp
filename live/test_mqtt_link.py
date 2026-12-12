"""mqtt_link against a real broker: needs mosquitto on PATH (or skips)."""

import os
import queue
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mqtt_link  # noqa: E402

BROKER = shutil.which("mosquitto") or (os.path.exists("/usr/sbin/mosquitto") and "/usr/sbin/mosquitto")


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@unittest.skipUnless(BROKER, "no mosquitto")
class LinkTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.port = free_port()
        self.conf = os.path.join(self.dir.name, "m.conf")
        with open(self.conf, "w") as f:
            f.write(f"listener {self.port} 127.0.0.1\nallow_anonymous true\npersistence false\n")
        self.broker = None

    def tearDown(self):
        self.stop()
        self.dir.cleanup()

    def start(self):
        self.broker = subprocess.Popen([BROKER, "-c", self.conf], stderr=subprocess.DEVNULL,
                                       stdout=subprocess.DEVNULL)
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", self.port), timeout=1).close()
                return
            except OSError:
                time.sleep(0.1)

    def stop(self):
        if self.broker:
            self.broker.terminate()
            self.broker.wait()
            self.broker = None

    def link(self, name, subscribe=(), got=None):
        return mqtt_link.Link("127.0.0.1", self.port, name, os.path.join(self.dir.name, f"{name}.sqlite"),
                              subscribe=subscribe, on_message=(lambda t, o: got.put((t, o))) if got else None,
                              log=lambda m: None)

    def test_queued_while_broker_down_then_delivered_once(self):
        got = queue.Queue()
        api = self.link("api")
        api.publish("dwp/api/upload", {"id": "u1"})  # broker not up yet: kept
        api.publish("dwp/api/upload", {"id": "u2"})
        self.assertEqual(api.pending(), 2)
        self.start()
        bot = self.link("bot", ["dwp/api/+"], got).start()
        self.assertTrue(bot.connected.wait(10))
        api.start()
        self.assertEqual([got.get(timeout=10)[1]["id"] for _ in range(2)], ["u1", "u2"])
        for _ in range(50):
            if api.pending() == 0:
                break
            time.sleep(0.1)
        self.assertEqual(api.pending(), 0)

    def test_on_connect_runs_once_subscribed(self):
        self.start()
        got, hellos = queue.Queue(), []
        bot = self.link("bot", ["dwp/api/+"], got)
        bot.on_connect = lambda: (hellos.append(1), bot.publish("dwp/api/hello", {"id": f"h{len(hellos)}"}))
        bot.start()
        self.assertEqual(got.get(timeout=10)[1]["id"], "h1")  # subscribed before it ran
        self.assertEqual(hellos, [1])

    def test_subscriber_away_gets_it_on_return(self):
        self.start()
        got = queue.Queue()
        bot = self.link("bot", ["dwp/api/+"], got).start()
        self.assertTrue(bot.connected.wait(10))
        bot.stop()  # away; the broker keeps its session
        api = self.link("api").start()
        api.publish("dwp/api/claim", {"id": "c1"})
        for _ in range(50):
            if api.pending() == 0:
                break
            time.sleep(0.1)
        self.assertTrue(got.empty())
        back = self.link("bot", ["dwp/api/+"], got).start()
        self.assertEqual(got.get(timeout=10), ("dwp/api/claim", {"id": "c1"}))
        back.stop()

    def test_unacked_on_crash_comes_again(self):
        self.start()
        seen = []

        def boom(topic, obj):
            seen.append(obj["id"])
            if len(seen) == 1:
                raise SystemExit  # dies mid-handling: no PUBACK
        bot = self.link("bot")
        bot.topics, bot.on_message = ["dwp/api/+"], boom
        bot.deliver = lambda t, p: boom(t, __import__("json").loads(p))
        bot.start()
        self.assertTrue(bot.connected.wait(10))
        api = self.link("api").start()
        api.publish("dwp/api/upload", {"id": "u1"})
        for _ in range(50):
            if seen:
                break
            time.sleep(0.1)
        bot.stop()
        got = queue.Queue()
        self.link("bot", ["dwp/api/+"], got).start()
        self.assertEqual(got.get(timeout=10)[1]["id"], "u1")

if __name__ == "__main__":
    unittest.main()
