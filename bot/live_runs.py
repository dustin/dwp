"""Tells the rooms when someone starts a run with live tracking on (the
watch app, dwp-api's api/src/API/Live.hs), with a link to follow them on
downwind.pro/live.html, and again when it ends: the watch said so, or
nothing came for QUIET. Rooms with "live" on get both, and each quick
message a rider sends from the run ("Going to be a while", "Need help"),
and when a rider goes off the route they picked and comes back on it
(dwp #170), and each message an escort sends its riders (dwp #171).
dwp-api sends each as a live message over MQTT (api_link.py).
"""

import json
import os
import time
from datetime import datetime, timedelta, timezone

from common import escape, log

HST = timezone(timedelta(hours=-10))
FOLLOW = "https://downwind.pro/live.html"
SPOTS = {"kihei": "Kīhei", "maliko": "Maliko"}
FIRST_LOOK = 15 * 60  # on a fresh start, messages received this recently
QUIET = 15 * 60       # nothing for this long: the run is over (dwp-api's active)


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
        self.seen = set(s.get("seen", []))
        self.open = s.get("open", {})  # announced, not yet ended: session -> started
        self.msg_since = s.get("msg_since", time.time() - FIRST_LOOK)  # received time of the last message posted
        self.off = set(s.get("off", []))  # open runs said to be off their route
        self.hints = s.get("hints", [])  # escort messages posted, latest last

    def save(self):
        with open(self.path + ".tmp", "w") as f:
            json.dump({"seen": sorted(self.seen)[-200:], "open": self.open,
                       "msg_since": self.msg_since, "off": sorted(self.off & set(self.open)),
                       "hints": self.hints[-200:]}, f)
        os.replace(self.path + ".tmp", self.path)

    def on(self, fact, broadcast, now=None):
        """Announce what a live message from dwp-api says (api_link.py):
        a start, an end, a quiet end, a quick message; broadcast(content)."""
        now = now if now is not None else time.time()
        changed = self._say(fact, broadcast, now)
        for sid in [k for k, t in self.open.items() if now - t > 86400]:
            del self.open[sid]  # an end we never heard of
            changed = True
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
        if fact.get("event") == "escort-message":
            h = fact.get("hint") or {}
            if not h.get("id") or h["id"] in self.hints:
                return False  # QoS 1 and a kept session: it can arrive twice
            self.hints.append(h["id"])
            broadcast(escorted(fact))
            return True
        sid = fact["session"]
        if fact.get("event") == "started":
            if sid in self.seen:
                return False
            self.seen.add(sid)
            if fact.get("ended") is None and now - (fact.get("last") or fact["started"]) < QUIET:
                self.open[sid] = fact["started"]
                broadcast(message(fact))
                return True
            return False
        if fact.get("event") in ("off-route", "on-route"):
            off = fact["event"] == "off-route"
            if sid not in self.open or fact.get("replay") or off == (sid in self.off):
                return False
            (self.off.add if off else self.off.discard)(sid)
            broadcast(strayed(fact) if off else back(fact))
            return True
        if fact.get("event") not in ("ended", "quiet"):
            return False
        self.seen.add(sid)  # ended, or went quiet: the run is over either way
        self.off.discard(sid)
        if sid not in self.open:
            return False
        del self.open[sid]
        broadcast(ended(fact))
        return True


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


def distance(m):
    return f"{m / 1000:.1f} km" if m >= 1000 else f"{round(m)} m"


def strayed(s):
    """A rider gone off the route they picked: which, how far, which side."""
    who = s["rider"].title()
    r = s.get("route") or {}
    side = f" {r['side']}" if r.get("side") in ("left", "right") else ""
    far = f", {distance(r['edge_m'])}{side} of it" if r.get("edge_m") is not None else ""
    name = f" ({r['name']})" if r.get("name") else ""
    text = f"⚠️ {who} is off course{name}{far}."
    url = f"{FOLLOW}?riders={s['rider']}"
    return {"msgtype": "m.notice", "body": f"{text} Map: {url}",
            "format": "org.matrix.custom.html",
            "formatted_body": f"{escape(text)} <a href=\"{escape(url)}\">Map</a>"}


def back(s):
    r = s.get("route") or {}
    name = f" ({r['name']})" if r.get("name") else ""
    return {"msgtype": "m.notice", "body": f"✅ {s['rider'].title()} is back on course{name}."}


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


def escorted(fact):
    """An escort's message to its riders: "🛥️ Ka'a boat → Dustin: ✋ STOP (16:40)." """
    h = fact["hint"]
    e = fact.get("escort") or {}
    name = e.get("label") or f"Escort · {fact['rider']}"
    to = h.get("to") or e.get("for") or []
    whom = ", ".join(r.title() for r in to) or "everyone"
    when = datetime.fromtimestamp(h["t"], HST).strftime("%H:%M")
    words = h.get("text") or {"wider": "Go wider", "in": "Come in", "hazard": "Hazard", "here": "Head here",
                              "boat": "Come to the boat", "wait": "Wait / regroup"}.get(h.get("kind"), "Message")
    emoji = h.get("emoji")
    text = f"{e.get('icon') or '🛥️'} {name} → {whom}: {emoji + ' ' if emoji else ''}{words} ({when})"
    if h.get("lat") is not None:
        text += f", at {h['lat']:.5f}, {h['lon']:.5f}"
    text += ", asks for an acknowledgement." if h.get("ack") else "."
    url = f"{FOLLOW}?riders={','.join(to)}" if to else FOLLOW
    return {"msgtype": "m.notice", "body": f"{text} Map: {url}", "format": "org.matrix.custom.html",
            "formatted_body": f"{escape(text)} <a href=\"{escape(url)}\">Map</a>"}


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
