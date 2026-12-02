"""Tells the rooms when someone starts a run with live tracking on (the
watch app, live/app_live.py), with a link to follow them on
downwind.pro/live.html. Rooms with "live" on get it.

Needs DWP_API_TOKEN_FILE, like app_people.py.
"""

import json
import os
import time

from app_people import Trouble, _call
from common import escape, log

FOLLOW = "https://downwind.pro/live.html"
SPOTS = {"kihei": "Kīhei", "maliko": "Maliko"}
FIRST_LOOK = 15 * 60  # on a fresh start, runs that started this recently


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

    def save(self):
        with open(self.path + ".tmp", "w") as f:
            json.dump({"since": self.since, "seen": sorted(self.seen)[-200:]}, f)
        os.replace(self.path + ".tmp", self.path)

    def check(self, broadcast):
        """Announce runs started since the last look; broadcast(content)."""
        try:
            started = _call(f"/v1/live/started?since={self.since - 600:.0f}")["started"]
        except Trouble as e:
            log(f"live runs: {e}")
            return
        changed = False
        for s in started:
            if s["session"] in self.seen:
                continue
            self.seen.add(s["session"])
            self.since = max(self.since, s["started"])
            changed = True
            broadcast(message(s))
        if changed:
            self.save()


def message(s):
    who = s["rider"].title()
    where = f" at {SPOTS[s['spot']]}" if s.get("spot") in SPOTS else ""
    url = f"{FOLLOW}?riders={s['rider']}"
    return {"msgtype": "m.notice", "body": f"🟢 {who} started a run{where}. Follow live: {url}",
            "format": "org.matrix.custom.html",
            "formatted_body": f"🟢 {escape(who)} started a run{escape(where)}. <a href=\"{escape(url)}\">Follow live</a>"}
