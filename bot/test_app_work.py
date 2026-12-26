"""Requests done once and answered (app_work.py, dwp #214).
cd bot && python3 -m unittest test_app_work.py"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_work  # noqa: E402


class RequestsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "done.json")
        self.commands, self.handled = [], []

    def tearDown(self):
        self.dir.cleanup()

    def requests(self):
        return app_work.Requests(self.path, lambda kind, body: self.commands.append((kind, body)))

    def test_done_once_answered_every_time(self):
        on = self.requests().once(self.handled.append)
        on({"request": "r1", "trim": {}})
        on({"request": "r1", "trim": {}})  # a resend: answered, not done again
        self.assertEqual(len(self.handled), 1)
        self.assertEqual(self.commands, [("done", {"request": "r1"})] * 2)
        self.requests().once(self.handled.append)({"request": "r1"})  # after a restart
        self.assertEqual(len(self.handled), 1)

    def test_old_message_without_id(self):
        self.requests().once(self.handled.append)({"trim": {}})
        self.assertEqual((len(self.handled), self.commands), (1, []))

    def test_a_failure_is_answered_and_said(self):
        said = []

        def broke(msg):
            raise RuntimeError("no")
        app_work.Requests(self.path, lambda kind, body: self.commands.append((kind, body)), said.append).once(broke)({"request": "r2"})
        self.assertEqual(self.commands, [("done", {"request": "r2"})])
        self.assertEqual(len(said), 1)

if __name__ == "__main__":
    unittest.main()
