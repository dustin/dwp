"""dwp-api's side of the bot's MQTT link (API.md, MQTT; mqtt_link.py).

dwp-api tells the bot about everything it acts on as state messages on
dwp/api/<kind>, each the whole item as it now stands, so the bot never
asks and a repeat or a late one settles the same way:

    person  {id, person: {person, claim, claimed, rider, refused, why, hidden, note, n, last, ...}}
    upload  {id, upload: {id, person, rider, name, foil, board, state, taken, report, seq, done, run}}
    export  {id, export: {id, rider, state, requested, taken}}
    live    {id, event, session, rider, spot, started, ..., message?}   (feed.facts)
    result  {id, re, ok, why?, value?}   the outcome of a bot command

seq and done on an upload are its gear changes (gear_seq, gear_done): seq
past done on a done upload is gear the bot is yet to put on the run.

The bot sends commands on dwp/bot/<kind>, each answered with a result and,
when it changed something, the item's new state message:

    people  {id, person (4+ chars), action, rider?, note?}
    upload  {id, upload, state: importing|done|failed, report?}
            {id, upload, gear: seq, why?}
    export  {id, export, state: building|done|failed, url?, expires?, runs?, size?, why?}
    hello   {id}   the bot (re)connected: resync

At startup, and on the bot's hello, everything still open is sent again
(resync): open claims, uploads not yet done or with gear pending, exports
not yet finished.
"""

import json
import uuid

import app_exports
import app_uploads
import run_events
from run_events import Refused

API = "dwp/api/"
BOT = "dwp/bot/+"


def _id():
    return uuid.uuid4().hex


def person_row(db, person):
    for p in run_events.people(db):  # small table; the same shape as !people's
        if p["person"] == person:
            return p
    return None


def upload_row(db, uid):
    r = db.execute("SELECT * FROM uploads WHERE id = ?", (uid,)).fetchone()
    if r is None:
        return None
    report = json.loads(r["report"]) if r["report"] else None
    return {"id": r["id"], "person": r["person"], "rider": r["rider"], "name": r["name"], "foil": r["foil"],
            "board": r["board"], "state": r["state"], "received": r["received"], "taken": r["taken"],
            "report": report, "seq": r["gear_seq"], "done": r["gear_done"],
            "run": (report or {}).get("run")}


def export_row(db, eid):
    r = db.execute("SELECT * FROM exports WHERE id = ?", (eid,)).fetchone()
    return None if r is None else {k: r[k] for k in ("id", "rider", "state", "requested", "taken")}


class Off:
    """No MQTT: nothing is sent."""

    def send(self, kind, obj):
        pass

    def nudge(self, kind, facts=None):
        """feed.nudge_observer's call: a live run's facts, as `live`."""
        self.send(kind, facts or {})

    def person(self, db, person):
        pass

    def upload(self, db, uid):
        pass

    def export(self, db, eid):
        pass

    def resync(self, db):
        pass


class Bus(Off):
    def __init__(self, link, connect, log=print, people_changed=None, export_finished=None):
        """link: an mqtt_link.Link (its on_message is set here); connect():
        a fresh run_events connection for the link's thread; people_changed()
        and export_finished() tell the rest of dwp-api (the live feed's
        riders, the push sender)."""
        self.link, self.connect, self.log = link, connect, log
        self.people_changed = people_changed or (lambda: None)
        self.export_finished = export_finished or (lambda: None)
        self.db = None
        link.topics = [BOT]
        link.on_message = self.handle

    def send(self, kind, obj):
        self.link.publish(API + kind, {"id": _id(), **obj})

    def person(self, db, person):
        p = person_row(db, person)
        if p is not None:
            self.send("person", {"person": p})

    def upload(self, db, uid):
        u = upload_row(db, uid)
        if u is not None:
            self.send("upload", {"upload": u})

    def export(self, db, eid):
        e = export_row(db, eid)
        if e is not None:
            self.send("export", {"export": e})

    def resync(self, db):
        for p in run_events.people(db):
            if p["claim"]:
                self.send("person", {"person": p})
        for (uid,) in db.execute("SELECT id FROM uploads WHERE state IN ('queued', 'importing')"
                                 " OR (state = 'done' AND gear_seq > gear_done) ORDER BY received"):
            self.upload(db, uid)
        for (eid,) in db.execute("SELECT id FROM exports WHERE state IN ('queued', 'building') ORDER BY requested"):
            self.export(db, eid)

    # -- the bot's commands, on the link's thread

    def handle(self, topic, msg):
        if not isinstance(msg, dict):
            return
        kind = topic.rsplit("/", 1)[-1]
        if self.db is None:
            self.db = self.connect()
        try:
            value = self.apply(self.db, kind, msg)
            self.send("result", {"re": msg.get("id"), "ok": True, "value": value})
        except Refused as e:
            self.send("result", {"re": msg.get("id"), "ok": False, "why": str(e)})

    def apply(self, db, kind, msg):
        if kind == "people":
            p = run_events.change(db, str(msg.get("person") or ""), msg.get("action"), msg.get("rider"),
                                  msg.get("note"))
            self.person(db, p["person"])
            self.people_changed()
            return {"person": p["person"]}
        if kind == "upload":
            uid = str(msg.get("upload") or "")
            if "gear" in msg:
                app_uploads.geared(db, uid, msg["gear"], msg.get("why"))
            else:
                app_uploads.move(db, uid, msg.get("state"), msg.get("report"))
            self.upload(db, uid)
            return {"upload": uid}
        if kind == "export":
            eid = str(msg.get("export") or "")
            app_exports.move(db, eid, msg.get("state"), msg)
            self.export(db, eid)
            if msg.get("state") in ("done", "failed"):
                self.export_finished()
            return {"export": eid}
        if kind == "hello":
            self.resync(db)
            return {}
        raise Refused(f"no such command {kind}")
