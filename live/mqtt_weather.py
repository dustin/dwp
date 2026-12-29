"""Live wind from the weather/+ MQTT feed, for matrix-bot.

The database's wind table is filled about every half hour; the station feed on
the LAN broker is a reading a minute or so. Weather.start() subscribes to
weather/+ in a background thread and keeps each station's last few hours,
so !conditions and the bot's status can say what it's doing right now.

A message looks like (avg/gust/lull in knots, stamp Hawaii local time):

    weather/kihei {"avg":9.56,"gust":13.9,"lull":5.21,"dir_card":"N",
                   "dir_deg":7,"stamp":"2026-10-11T19:52:35","label":"Kihei",
                   "aux1":"","aux2":"0952L0.6~1524H1.7","shortLabel":"kihei"}

A bare MQTT 3.1.1 client (QoS 0, subscribe only), since dwp's Python sticks to the
Python standard library.
"""

import json
import queue
import re
import socket
import struct
import sys
import threading
import time
from collections import deque
from datetime import datetime
from zoneinfo import ZoneInfo

HST = ZoneInfo("Pacific/Honolulu")
KEEP = 24 * 3600  # seconds of readings kept per station (the live object's span)
KEEPALIVE = 60
# Stable, so the broker can keep a session for us. Each program needs its
# own: two connections with one client id on one broker take the session
# from each other, each connect closing the other's (live-wind and rating
# on aws1 both used this one until 2026-12-28 and lost the feed).
CLIENT = "dwp-matrix-bot"
CLIENT_FLAGS = 0x00  # MQTT 3.1.1 Connect Flags: clean session (bit 6) off
TIDE = re.compile(r"(\d{2})(\d{2})([HL])(-?[\d.]+)")


def log(msg):
    print(f"{time.strftime('%F %T')} mqtt: {msg}", file=sys.stderr, flush=True)


def _str(s):
    b = s.encode()
    return struct.pack(">H", len(b)) + b


def _packet(kind, body):
    n, length = len(body), b""
    while True:
        n, digit = divmod(n, 128)
        length += bytes([digit | (0x80 if n else 0)])
        if not n:
            return bytes([kind]) + length + body


def _read(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("broker closed the connection")
        buf += chunk
    return buf


def _next(sock):
    """(packet type byte, body) of the next packet."""
    kind = _read(sock, 1)[0]
    n, shift = 0, 0
    while True:
        digit = _read(sock, 1)[0]
        n += (digit & 0x7F) << shift
        shift += 7
        if not digit & 0x80:
            return kind, _read(sock, n)


def tides(aux):
    """[(epoch, 'H' or 'L', feet)] from an aux string like 0952L0.6~1524H1.7,
    each time today in Hawaii."""
    today = datetime.now(HST).date()
    out = []
    for hh, mm, hl, ft in TIDE.findall(aux or ""):
        t = datetime(today.year, today.month, today.day, int(hh), int(mm), tzinfo=HST)
        out.append((t.timestamp(), hl, float(ft)))
    return out


# Node-RED's run rating (run-recs/node-red-rating.md), retained:
# {"stamp": ISO UTC, "rec": "Kīhei" | "north shore" | "either; ..." | "no can",
#  "kihei": 0-4, "ns": 0-4, "dark": true when it's dark (scores 0, no rating)}. Under weather/ too, in case it moves there.
RATING_TOPICS = ("conditions/rating", "weather/conditions/rating")
# Node-RED's read of a cam frame by a vision model, per site (no stamp; the
# time it arrives is when it was read): weather/conditions/wailea →
# {"description": "...", "sea": "glassy" | "light ripples" | "textured" |
#  "scattered whitecaps" | "many whitecaps", "shorebreak": "none" | "small" |
#  "big", "daylight": true, "image": optional URL of the frame}
CAM_TOPICS = ("weather/conditions/+",)
# dwp-api's messages to the bot have their own client now (bot/api_link.py);
# this one dropped them, and unsubscribes the session it kept for them.
OLD_TOPICS = ("dwp/api/+",)
TOPICS = ("weather/+",) + RATING_TOPICS + CAM_TOPICS  # Weather's default
GO, TIE = 1.5, 0.4  # the rec node's: a side worth going, and too close to call


def _score(v):
    """A side's 0-4: a number, or jev's answer object {score, level, ...}."""
    return float(v["score"] if isinstance(v, dict) else v)


def _rec(kihei, ns):
    """The rec node's pick, for ratings published without one."""
    if max(kihei, ns) < GO:
        return "no can"
    if abs(kihei - ns) < TIE:
        better = "Kīhei" if kihei >= ns else "north shore"
        return f"either; {better} slightly better"
    return "Kīhei" if kihei > ns else "north shore"


class Weather:
    def __init__(self, host, port=1883, topics=TOPICS, client=CLIENT):
        self.host, self.port, self.topics, self.client = host, port, topics, client
        self.ratings = queue.Queue()  # rating dicts, for the bot's main loop
        self.lock = threading.Lock()
        self.readings = {}  # site -> deque of reading dicts, oldest first
        self.extra = {}  # site -> the latest message's label, aux1, aux2
        self.changed = threading.Event()  # set by each new reading or rating
        self.rating = None  # the latest rating message, as published
        self.cams = {}  # site -> the latest cam reading, with "t" when it arrived
        self.motion = {}  # site -> the latest cam water-motion reading, likewise

    def start(self):
        threading.Thread(target=self.run, name="mqtt", daemon=True).start()
        return self

    def run(self):
        backoff = 5
        while True:
            began = time.time()
            try:
                self.listen()
            except (OSError, ConnectionError, ValueError) as e:
                if time.time() - began > 300:
                    backoff = 5  # it was working: retry soon
                log(f"{self.host}:{self.port}: {e}; retrying in {backoff}s")
            time.sleep(backoff)
            backoff = min(backoff * 2, 300)

    def listen(self):
        with socket.create_connection((self.host, self.port), timeout=KEEPALIVE / 2) as s:
            # Clean session off and a stable client id: the broker keeps our
            # subscriptions and queues QoS 1 messages for us while away.
            s.sendall(_packet(0x10, _str("MQTT") + bytes([4, CLIENT_FLAGS]) +
                              struct.pack(">H", KEEPALIVE) + _str(self.client)))
            kind, body = _next(s)
            if kind >> 4 != 2 or body[1] != 0:
                raise ConnectionError(f"connect refused ({body[1:2].hex()})")
            s.sendall(_packet(0x82, struct.pack(">H", 1) +
                              b"".join(_str(t) + b"\1" for t in self.topics)))
            s.sendall(_packet(0xA2, struct.pack(">H", 2) + b"".join(_str(t) for t in OLD_TOPICS)))
            log(f"subscribed to {', '.join(self.topics)} on {self.host} as {self.client}")
            heard = time.time()
            while True:
                try:
                    kind, body = _next(s)
                    heard = time.time()
                except socket.timeout:
                    if time.time() - heard > 2 * KEEPALIVE:
                        raise ConnectionError("broker stopped answering")
                    s.sendall(b"\xc0\0")  # PINGREQ, answered with PINGRESP
                    continue
                if kind >> 4 == 3:
                    n = struct.unpack(">H", body[:2])[0]
                    topic = body[2:2 + n].decode()
                    # QoS 1 carries a packet identifier we must acknowledge,
                    # or the broker sends it again.
                    pid = struct.unpack(">H", body[2 + n:2 + n + 2])[0] if kind & 0x06 else 0
                    rest = body[2 + n + (2 if kind & 0x06 else 0):]
                    if pid:
                        s.sendall(_packet(0x40, struct.pack(">H", pid)))
                    self.take(topic, rest)

    def take(self, topic, payload):
        if topic.startswith("dwp/api/"):
            return  # queued for the old subscription before it went
        if topic in RATING_TOPICS:
            try:
                m = json.loads(payload)
                kihei, ns = _score(m["kihei"]), _score(m["ns"])
                r = {"t": datetime.fromisoformat(m["stamp"].replace("Z", "+00:00")).timestamp(),
                     "rec": str(m.get("rec") or _rec(kihei, ns)), "kihei": kihei, "ns": ns,
                     "dark": bool(m.get("dark"))}
            except (ValueError, KeyError, TypeError) as e:
                log(f"skipping {topic}: {e}")
                return
            self.ratings.put(r)
            with self.lock:
                if self.rating is None or r["t"] > self.rating["t"]:
                    self.rating = r
            self.changed.set()
            return
        if topic.endswith("_motion"):  # weather/conditions/<site>_motion: wailea_motion
            try:
                m = json.loads(payload)
                # When it was measured: a retained one arrives on every reconnect.
                t = (datetime.fromisoformat(m["stamp"].replace("Z", "+00:00")).timestamp()
                     if m.get("stamp") else time.time())
                mo = {"t": t, "skipped": m.get("skipped"),
                      "dx": None if m.get("dx") is None else float(m["dx"]),
                      "left": float(m.get("left") or 0),
                      "whitecaps": m.get("whitecaps")}
            except (ValueError, TypeError) as e:
                log(f"skipping {topic}: {e}")
                return
            with self.lock:
                site = topic.rsplit("/", 1)[-1][:-len("_motion")]
                self.motion[site] = with_last_good(mo, self.motion.get(site))
            self.changed.set()
            return
        if topic.startswith("weather/conditions/"):
            try:
                m = json.loads(payload)
                cam = {"t": time.time(), "sea": str(m["sea"]),
                       "shorebreak": str(m.get("shorebreak", "")),
                       "daylight": bool(m.get("daylight", True)),
                       "description": str(m.get("description", "")),
                       "image": str(m.get("image") or "")}
            except (ValueError, KeyError, TypeError) as e:
                log(f"skipping {topic}: {e}")
                return
            with self.lock:
                self.cams[topic.rsplit("/", 1)[-1]] = cam
            self.changed.set()
            return
        try:
            m = json.loads(payload)
            site = m.get("shortLabel") or topic.rsplit("/", 1)[-1]
            t = datetime.fromisoformat(m["stamp"]).replace(tzinfo=HST).timestamp()
            num = lambda k: None if m.get(k) is None else float(m[k])  # noqa: E731
            # Only avg is required: Wailea has no lull, and sends null gust
            # or direction at times.
            r = {"t": t, "wavg": float(m["avg"]), "wgust": num("gust"), "wlull": num("lull"),
                 "wdir": num("dir_deg"), "live": True}
        except (ValueError, KeyError, TypeError) as e:
            log(f"skipping {topic}: {e}")
            return
        with self.lock:
            q = self.readings.setdefault(site, deque())
            if q and q[-1]["t"] >= t:
                return
            q.append(r)
            while q and q[0]["t"] < t - KEEP:
                q.popleft()
            self.extra[site] = {k: m.get(k, "") for k in ("label", "aux1", "aux2")}
        self.changed.set()

    def seed(self, site, rows):
        """Older readings (from the database) under whatever the feed has."""
        cutoff = time.time() - KEEP
        with self.lock:
            q = self.readings.setdefault(site, deque())
            first = q[0]["t"] if q else float("inf")
            q.extendleft(reversed([r for r in rows if cutoff <= r["t"] < first]))

    def recent(self):
        """site -> list of readings, oldest first."""
        with self.lock:
            return {site: list(q) for site, q in self.readings.items()}

    def snapshot(self):
        """The live object: every station's last 24 hours, compactly, and
        Node-RED's latest run rating (or None)."""
        with self.lock:
            stations = {
                site: {"label": self.extra.get(site, {}).get("label") or site,
                       "cols": ["ts", "avg", "gust", "lull", "dir"],
                       "readings": [[datetime.fromtimestamp(r["t"], HST).isoformat(timespec="seconds"),
                                     r["wavg"], r["wgust"], r["wlull"],
                                     None if r["wdir"] is None else round(r["wdir"])] for r in q]}
                for site, q in self.readings.items() if q}
            aux = {site: e for site, e in self.extra.items()}
            r = self.rating
            cams = {site: {"stamp": datetime.fromtimestamp(c["t"], HST).isoformat(timespec="seconds"),
                           **{k: c[k] for k in ("sea", "shorebreak", "daylight", "description")}}
                    for site, c in self.cams.items()}
        rating = r and {"stamp": datetime.fromtimestamp(r["t"], HST).isoformat(timespec="seconds"),
                        "rec": r["rec"], "kihei": r["kihei"], "ns": r["ns"], "dark": r.get("dark", False)}
        newest = max((q["readings"][-1][0] for q in stations.values()), default=None)
        return {"updated": newest, "stations": stations, "rating": rating,
                "cams": cams,
                "tides": {site: e["aux2"] for site, e in aux.items() if tides(e.get("aux2"))}}

    def cam(self, site):
        """The site's latest cam reading, or None."""
        with self.lock:
            return dict(self.cams[site]) if site in self.cams else None

    def water_motion(self, site):
        """The site's latest cam water-motion reading, or None."""
        with self.lock:
            return dict(self.motion[site]) if site in self.motion else None

    def info(self, site):
        with self.lock:
            return dict(self.extra.get(site, {}))


def with_last_good(mo, prev):
    """A cam reading, and when it says the cam is down (a skip that isn't
    for light wind, such as "cam stream broken"), the last measured reading
    as "good" and when the cam went down as "down_since", so the apps can
    show that reading with its age beside the outage. A light-wind skip
    replaces the older reading on purpose, so it carries neither."""
    if not mo.get("skipped") or mo["skipped"].endswith(" light") or not prev:
        return mo
    if prev.get("skipped"):
        good, since = prev.get("good"), prev.get("down_since") or mo["t"]
        if prev["skipped"].endswith(" light"):
            good, since = None, mo["t"]
    else:
        good, since = prev, mo["t"]
    return {**mo, "good": good, "down_since": since}
