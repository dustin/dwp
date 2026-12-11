"""The route table and the /public, /app and /backend surfaces (API.md)."""

import base64
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_events as rv  # noqa: E402
from test_app_uploads import GPX, link, signed  # noqa: E402
from test_run_events import Device  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
_loader = importlib.machinery.SourceFileLoader("dwp_api", os.path.join(HERE, "dwp-api"))
api = importlib.util.module_from_spec(importlib.util.spec_from_loader("dwp_api", _loader))
_loader.exec_module(api)


class RouteTest(unittest.TestCase):
    def test_surfaces(self):
        self.assertEqual(api.route("GET", "/public/live"), ("public", "live_snapshot", ()))
        self.assertEqual(api.route("POST", "/app/events"), ("app", "events_post", ()))
        self.assertEqual(api.route("GET", "/backend/uploads/abc-123/gpx"), ("token", "upload_gpx", ("abc-123",)))
        self.assertEqual(api.route("POST", "/v1/uploads/status"), ("app", "uploads_status", ()))
        self.assertEqual(api.route("POST", "/v1/uploads/abc-123"), ("token", "upload_move", ("abc-123",)))

    def test_wrong_method_and_unknown(self):
        self.assertEqual(api.route("POST", "/public/live"), (None, None, ()))
        self.assertEqual(api.route("GET", "/app/events"), (None, None, ()))
        self.assertIsNone(api.route("GET", "/public/nope"))
        self.assertIsNone(api.route("POST", "/app/uploads/status"))  # in state now
        self.assertIsNone(api.route("GET", "/v1/uploads/abc/gpx/more"))

    def test_every_handler_exists(self):
        h = api.handler(":memory:", None, api.Limiter())
        for _, _, _, name in api.ROUTES:
            self.assertTrue(callable(getattr(h, name, None)), name)


class ServerTest(unittest.TestCase):
    def test_http(self):
        with tempfile.TemporaryDirectory() as d:
            db = os.path.join(d, "e.sqlite")
            a, b = Device(), Device()
            c = rv.connect(db)
            link(c, a, "dustin")
            c.close()
            tok = os.path.join(d, "token")
            open(tok, "w").write("sekrit\n")
            port = 20000 + os.getpid() % 1000
            p = subprocess.Popen([sys.executable, os.path.join(HERE, "dwp-api"),
                                  "--db", db, "--listen", f"127.0.0.1:{port}", "--token-file", tok],
                                 stderr=subprocess.DEVNULL)
            base = f"http://127.0.0.1:{port}"

            def post(path, body, sig):
                req = urllib.request.Request(base + path, body, {"X-Signature": sig}, method="POST")
                return json.load(urllib.request.urlopen(req))

            def code(req):
                with self.assertRaises(urllib.error.HTTPError) as e:
                    urllib.request.urlopen(req)
                return e.exception.code

            try:
                for _ in range(50):
                    try:
                        urllib.request.urlopen(base + "/public/health")
                        break
                    except OSError:
                        time.sleep(0.1)
                self.assertEqual(code(urllib.request.Request(base + "/public/health", b"{}", method="POST")), 405)
                self.assertEqual(code(urllib.request.Request(base + "/nope")), 404)

                # An upload, then a plain refresh: state carries it, no status call
                up = post("/app/uploads", *signed(a, {"id": "0F6C2A4E-1111-4111-8111-922233334444", "name": "r.gpx",
                                                       "foil": "F4", "board": "Gator",
                                                       "gpx": base64.b64encode(GPX).decode()}))
                self.assertEqual(up["state"]["uploads"][0]["state"], "queued")
                self.assertEqual(up["state"]["account"]["status"], "linked")
                now = datetime.now(timezone.utc)
                run = f"{now.astimezone(rv.HST).date()}/kihei/10"
                got = post("/app/events", *a.batch({**a.ev("went", run), "ts": now.isoformat()}))
                self.assertEqual(got["acked"], 1)  # an old build's went drains...
                self.assertEqual(got["state"]["mine"], [])  # ...and isn't kept
                self.assertEqual(set(got), {"acked", "state"})
                self.assertEqual(set(got["state"]), {"account", "mine", "uploads", "export"})
                self.assertIsNone(got["state"]["export"])
                # /v1 replies keep their old shape
                old = post("/v1/events", *b.batch())
                self.assertEqual(old, {"acked": 0, "account": {}, "mine": []})

                # An unlinked device is refused an upload; its state shows nothing of others'
                body, sig = signed(b, {"id": "0F6C2A4E-2222-4222-8222-922233334444", "name": "r",
                                       "foil": "F4", "gpx": base64.b64encode(GPX).decode()})
                self.assertEqual(code(urllib.request.Request(base + "/app/uploads", body, {"X-Signature": sig},
                                                             method="POST")), 400)
                self.assertEqual(post("/app/events", *b.batch())["state"]["uploads"], [])

                # Backend: the GPX needs the token
                gpx = base + "/backend/uploads/0F6C2A4E-1111-4111-8111-922233334444/gpx"
                self.assertEqual(code(urllib.request.Request(gpx)), 401)
                r = urllib.request.urlopen(urllib.request.Request(gpx, headers={"Authorization": "Bearer sekrit"}))
                self.assertEqual(r.read(), GPX)

                # Public live, any origin
                r = urllib.request.urlopen(base + "/public/live")
                self.assertEqual(r.headers["Access-Control-Allow-Origin"], "*")
                self.assertEqual(json.load(r)["riders"], [])
            finally:
                p.terminate()
                p.wait()


if __name__ == "__main__":
    unittest.main()
