"""A worker's side of the MQTT link to dwp-api (live/API.md, MQTT): the
app work in dwp-importer (app_work.py) and the Matrix bot's room work
each have one, under their own client id, and poll nothing. dwp-api's state messages on dwp/api/+ go into a
durable inbox (a SQLite file in the state dir) and are acknowledged once
they're there; two workers drain it in order, one for the slow work
(imports, exports and trims, which republish) and one for the rest (link requests, live runs,
results), so a long import never holds up a run's start post. Commands
go back on dwp/bot/<kind> through the link's outbox.

    link = ApiLink(host, port, state_dir, handlers, log).start()
    link.command("upload", {"upload": uid, "state": "importing"})

handlers maps a kind (device, upload, export, trim, live, ...) to a function of the
message; a kind with no handler is left to the other link. event(kind,
body) tells observers what happened, on dwp/events/<kind> (the bot posts
them in the rooms); results go to the command's on_result. A handler that raises is logged and the message dropped:
dwp-api resends whatever is still open when it restarts, and when the bot
says hello, which it does on every connect: the broker only keeps what
came after the bot's first subscribe, so anything sent before that (or
while the session was gone) would otherwise wait for a dwp-api restart.
"""

import json
import os
import sqlite3
import sys
import threading
import uuid

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "live"))
import mqtt_link  # noqa: E402

CLIENT = "dwp-matrix-bot-api"  # the bot's; stable: the broker keeps our session (not the Weather client's id)
SLOW = ("upload", "export", "trim", "run-gear", "glitch", "split", "gear", "edit")
INBOX = """
CREATE TABLE IF NOT EXISTS inbox(  -- dwp-api's messages, until handled (api_link.py)
  seq INTEGER PRIMARY KEY,
  id TEXT UNIQUE,                   -- the message's id: a resend is dropped
  kind TEXT NOT NULL,
  body TEXT NOT NULL
);
"""


class ApiLink:
    def __init__(self, host, port, state_dir, handlers, log=print, client=CLIENT, subscribe=("dwp/api/+",)):
        self.path = os.path.join(state_dir, "api-link.sqlite")
        self.handlers, self.log = {**handlers, "result": self.result}, log
        self.waiting = {}  # command id -> what to do with its result (this process only)
        self.wake = {False: threading.Condition(), True: threading.Condition()}
        self.link = mqtt_link.Link(host, port, client, self.path, subscribe=list(subscribe),
                                   on_message=self.take, log=log, on_connect=self.hello)
        db = self._db()
        db.executescript(INBOX)
        db.close()

    def _db(self):
        db = sqlite3.connect(self.path, timeout=10, isolation_level=None)
        db.execute("PRAGMA journal_mode=WAL")
        return db

    def start(self):
        for slow in (False, True):
            threading.Thread(target=self.work, args=(slow,), name=f"api-{'slow' if slow else 'fast'}",
                             daemon=True).start()
        self.link.start()
        return self

    def command(self, kind, body, on_result=None):
        """Send a command. on_result(result) runs when dwp-api answers it
        (result {ok, why?, value?}), if this process is still running then."""
        cid = uuid.uuid4().hex
        if on_result:
            self.waiting[cid] = on_result
        self.link.publish(f"dwp/bot/{kind}", {"id": cid, **body})
        return cid

    def event(self, kind, body):
        """Tell observers (the Matrix bot, anything else) what happened."""
        self.link.publish(f"dwp/events/{kind}", {"id": uuid.uuid4().hex, **body})

    def hello(self):
        """On the link's thread, at each connect: dwp-api sends again
        everything still open (repeats are dropped as usual)."""
        self.command("hello", {})

    def result(self, msg):
        then = self.waiting.pop(msg.get("re"), None)
        if then:
            then(msg)
        elif not msg.get("ok"):
            self.log(f"api command {msg.get('re')}: {msg.get('why')}")

    def take(self, topic, msg):
        """On the link's thread: keep it, then the broker may forget it."""
        kind = topic.rsplit("/", 1)[-1]
        if not isinstance(msg, dict) or kind not in self.handlers:
            return
        db = self._db()
        try:
            db.execute("INSERT OR IGNORE INTO inbox(id, kind, body) VALUES (?, ?, ?)",
                       (msg.get("id") or uuid.uuid4().hex, kind, json.dumps(msg)))
        finally:
            db.close()
        c = self.wake[kind in SLOW]
        with c:
            c.notify()

    def work(self, slow):
        marks = ",".join("?" * len(SLOW))
        where = f"kind {'IN' if slow else 'NOT IN'} ({marks})"
        c = self.wake[slow]
        db = self._db()
        while True:
            row = db.execute(f"SELECT seq, kind, body FROM inbox WHERE {where} ORDER BY seq LIMIT 1",
                             SLOW).fetchone()
            if row is None:
                with c:
                    c.wait(60)
                continue
            seq, kind, body = row
            try:
                self.handlers[kind](json.loads(body))
            except Exception as e:
                self.log(f"api {kind}: {e!r}")
            db.execute("DELETE FROM inbox WHERE seq = ?", (seq,))
