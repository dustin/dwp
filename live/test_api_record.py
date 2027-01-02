"""api_record.Keeper: records wait in the spool until dwp-api acks them."""

import json
import os
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

from api_record import Keeper


class Api(BaseHTTPRequestHandler):
    got = []
    bodies = []
    up = True

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if not Api.up or self.headers.get("Authorization") != "Bearer t":
            self.send_response(503)
            self.end_headers()
            return
        Api.got.extend(body["records"])
        Api.bodies.append(body["records"])
        out = json.dumps({"acked": len(body["records"])}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, *a):
        pass


class KeeperTest(unittest.TestCase):
    def setUp(self):
        Api.got, Api.up = [], True
        self.srv = HTTPServer(("127.0.0.1", 0), Api)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.dir = tempfile.mkdtemp()
        token = os.path.join(self.dir, "token")
        with open(token, "w") as f:
            f.write("t\n")
        self.keeper = Keeper(f"http://127.0.0.1:{self.srv.server_port}", token, os.path.join(self.dir, "s", "r.jsonl"))

    def tearDown(self):
        self.srv.shutdown()

    def test_holds_until_acked(self):
        Api.up = False
        self.keeper.keep("rating", "a", {"kihei": 7})
        self.assertEqual(len(self.keeper.waiting()), 1)
        Api.up = True
        self.keeper.keep("rating", "b", {"kihei": 8})
        self.assertEqual([r["stamp"] for r in Api.got], ["a", "b"])
        self.assertEqual(self.keeper.waiting(), [])

    def test_big_records_go_in_smaller_batches(self):
        Api.up, Api.bodies = False, []
        for i in range(6):
            self.keeper.keep("swell", str(i), {"hours": "x" * 300_000})
        Api.up = True
        self.keeper.send()
        self.assertEqual([r["stamp"] for r in Api.got], [str(i) for i in range(6)])
        self.assertTrue(all(len(b) <= 2 for b in Api.bodies))  # 768 KiB a batch

    def test_no_api_keeps_nothing(self):
        k = Keeper(None, None, os.path.join(self.dir, "x.jsonl"))
        k.keep("swell", "a", {})
        self.assertEqual(k.waiting(), [])


if __name__ == "__main__":
    unittest.main()
