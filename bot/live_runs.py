"""Tells the rooms when someone starts a run with live tracking on (the
watch app, live/app_live.py), with a link to follow them on
downwind.pro/live.html, and again when it ends: the watch said so, or
nothing came for QUIET. Rooms with "live" on get both, and each quick
message a rider sends from the run ("Going to be a while", "Need help").

Needs DWP_API_TOKEN_FILE, like app_people.py.
"""

import json
import os
import time
from datetime import datetime, timedelta, timezone

from app_people import Trouble, _call
from common import escape, log

HST = timezone(timedelta(hours=-10))
FOLLOW = "https://downwind.pro/live.html"
SPOTS = {"kihei": "Kīhei", "maliko": "Maliko"}
FIRST_LOOK = 15 * 60  # on a fresh start, runs that started this recently
QUIET = 15 * 60       # nothing for this long: the run is over (app_live.ACTIVE)


class Starts:
    """Which runs have been announced, kept in a small state file so a
    restart doesn't announce them again."""

    def __init__(self, path):
        self.path = path
        try:
            with open(path) as f:
                s = json.load(f)
        except (OSError, ValueError):
            s = {}
        self.since = s.get("since", time.time() - FIRST_LOOK)
        self.seen = set(s.get("seen", []))
        self.open = s.get("open", {})  # announced, not yet ended: session -> started
        self.msg_since = s.get("msg_since", time.time() - FIRST_LOOK)  # received time of the last message posted
        self.lasts = {}  # open session -> its last point, as of the last look

    def save(self):
        with open(self.path + ".tmp", "w") as f:
            json.dump({"since": self.since, "seen": sorted(self.seen)[-200:], "open": self.open,
                       "msg_since": self.msg_since}, f)
        os.replace(self.path + ".tmp", self.path)

    def check(self, broadcast, now=None):
        """Announce runs started and ended since the last look;
        broadcast(content)."""
        now = now if now is not None else time.time()
        since = min([self.since, *self.open.values()]) - 600
        try:
            sessions = _call(f"/v1/live/started?since={since:.0f}")["started"]
        except Trouble as e:
            log(f"live runs: {e}")
            return
        changed = False
        heard = set()
        for s in sessions:
            sid = s["session"]
            heard.add(sid)
            if sid not in self.seen:
                self.seen.add(sid)
                self.since = max(self.since, s["started"])
                changed = True
                if s.get("ended") is None and now - (s.get("last") or s["started"]) < QUIET:
                    self.open[sid] = s["started"]
                    self.lasts[sid] = s.get("last") or s["started"]
                    broadcast(message(s))
                continue
            if sid in self.open and (s.get("ended") is not None or now - (s.get("last") or s["started"]) >= QUIET):
                del self.open[sid]
                self.lasts.pop(sid, None)
                changed = True
                broadcast(ended(s))
                continue
            if sid in self.open:
                self.lasts[sid] = s.get("last") or s["started"]
        for sid in self.open.keys() - heard:
            self.lasts[sid] = float("inf")  # not on the server: no quiet end to wait for
        for sid in [k for k, t in self.open.items() if k not in heard and now - t > 86400]:
            del self.open[sid]  # gone from the server
            changed = True
        try:
            msgs = _call(f"/v1/live/messages?since={self.msg_since}")["messages"]
        except Trouble as e:
            log(f"live messages: {e}")
            msgs = []
        for m in msgs:
            self.msg_since = max(self.msg_since, m["received"])
            changed = True
            if not m.get("replay"):
                broadcast(said(m))
        if changed:
            self.save()

    def apply(self, facts, broadcast, now=None):
        """Announce what these nudges carry. A nudge that carried none — the
        hourly sweep, a restart — means dwp-api has something it hasn't said,
        so ask for it."""
        now = now if now is not None else time.time()
        told = [f for f in facts if f]
        changed = False
        for f in told:
            if self._say(f, broadcast, now):
                changed = True
        if len(told) != len(facts):
            self.check(broadcast, now)
        if changed:
            self.save()

    def _say(self, fact, broadcast, now):
        if fact.get("event") == "message":
            m = fact["message"]
            if m["received"] <= self.msg_since:
                return False  # QoS 1 and a kept session: it can arrive twice
            self.msg_since = m["received"]
            if m.get("replay"):
                return False
            broadcast(said(m))
            return True
        sid = fact["session"]
        if fact.get("event") == "started":
            if sid in self.seen:
                return False
            self.seen.add(sid)
            self.since = max(self.since, fact["started"])
            if fact.get("ended") is None and now - (fact.get("last") or fact["started"]) < QUIET:
                self.open[sid] = fact["started"]
                self.lasts[sid] = fact.get("last") or fact["started"]
                broadcast(message(fact))
                return True
            return False
        self.seen.add(sid)  # ended, or went quiet: the run is over either way
        if sid not in self.open:
            return False
        del self.open[sid]
        self.lasts.pop(sid, None)
        broadcast(ended(fact))
        return True

    def due(self):
        """When an open run would have gone quiet for QUIET, so the bot looks
        then; inf with none open."""
        return min((self.lasts.get(sid, 0) + QUIET + 30 for sid in self.open), default=float("inf"))


def replayed(s):
    """For a replay, " from 2026-12-02 14:05": when the run it plays was."""
    r = s.get("replay") or {}
    when = r.get("started")
    return f" from {datetime.fromtimestamp(when, HST):%Y-%m-%d %H:%M}" if when else ""


def message(s):
    who = s["rider"].title()
    where = f" at {SPOTS[s['spot']]}" if s.get("spot") in SPOTS else ""
    url = f"{FOLLOW}?riders={s['rider']}"
    if s.get("replay"):
        text = f"▶️ Replay: {who}'s run{where}{replayed(s)} is playing again."
        link = "Watch the replay"
    else:
        text, link = f"🟢 {who} started a run{where}.", "Follow live"
    return {"msgtype": "m.notice", "body": f"{text} {link}: {url}",
            "format": "org.matrix.custom.html",
            "formatted_body": f"{escape(text)} <a href=\"{escape(url)}\">{escape(link)}</a>"}


def ended(s):
    """The end of a run: the watch stopped it, or its signal went quiet."""
    who = s["rider"].title()
    where = f" at {SPOTS[s['spot']]}" if s.get("spot") in SPOTS else ""
    end = s.get("ended") or s.get("last") or s["started"]
    mins = max(0, round((min(end, s.get("last") or end) - s["started"]) / 60))
    took = f"{mins // 60} h {mins % 60:02d} min" if mins >= 60 else f"{mins} min"
    km = f", {s['km']:.1f} km" if s.get("km") else ""
    if s.get("replay"):
        body = f"⏹️ Replay of {who}'s run{where}{replayed(s)} ended ({took}{km})."
    elif s.get("ended") is not None:
        body = f"🏁 {who} finished a run{where} ({took}{km})."
    else:
        body = f"🏁 {who}'s run{where} went quiet, no signal for 15 min ({took}{km})."
    return {"msgtype": "m.notice", "body": body, "format": "org.matrix.custom.html", "formatted_body": escape(body)}


def said(m):
    """A quick message from a live run; an urgent one with where they were."""
    who = m["rider"].title()
    url = f"{FOLLOW}?riders={m['rider']}"
    when = datetime.fromtimestamp(m["t"], HST).strftime("%H:%M")
    if m.get("urgent"):
        text = f"🆘 {who}: {m['text']} ({when})."
        if m.get("lat") is not None:
            text += f" Last position {m['lat']:.5f}, {m['lon']:.5f}."
    else:
        text = f"💬 {who}: {m['text']} ({when})."
    return {"msgtype": "m.text" if m.get("urgent") else "m.notice", "body": f"{text} Map: {url}",
            "format": "org.matrix.custom.html",
            "formatted_body": f"{escape(text)} <a href=\"{escape(url)}\">Map</a>"}
