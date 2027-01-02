"""Room admins' commands for the apps' people (devices), through dwp-api
(live/API.md): who's been saying they're going, linking a
device to a rider, hiding one from the public counts.

    !people [days]               people with events, calls or changes in the
                                 last days (default 7)
    !people <rider> [days]       that rider's devices (default: all time),
                                 with when each last called and its build
    !link <device> <rider>       this device is that rider (approves a claim)
    !unlink <device>
    !refuse <device>             turn down the name it claimed
    !hide <device> [note]        leave it out of the counts everyone sees
    !unhide <device>
    !quiet <device>              its rider's runs and plans notify only people
                                 who get guests' (for test riders)
    !unquiet <device>
    !forget <device>             start the device again: no name, claim
                                 or notifications (its events stay)
    !end <who> [escort|run]      end their open live sessions now: escorts
                                 leave the map, runs show as ended, and the
                                 server takes no more from them (their apps
                                 keep recording)
    !ban <who> <time>            no live sharing from them for a while
                                 (30m, 2h, 1d; plain numbers are minutes);
                                 ends their open sessions too
    !unban <who>                 lift it early
    !bans                        who's banned, and until when
    !push [off|on]               phone and watch notifications for everyone:
                                 off stops them all at once (each one is
                                 posted here instead, never sent later);
                                 on starts them again
    !motion [on|off] [rider]     who may send watch motion captures (dwp
                                 #265): everyone, or a rider ("default"
                                 puts a rider back on everyone's setting);
                                 alone, says who may
    !admin <rider>               they get the admin controls in the apps
                                 (they need a linked device); from then on
                                 they can add other admins there too
    !unadmin <rider>
    !admins                      who has them

What an admin does in the apps is posted here as "<rider> (app): ...";
a link from the app is done here (admin_text, Requests.app_link).

<who> is a rider or a guest's name as the live map shows it (flying-ray-417).

<device> is 4 or more characters of the hash !people shows.

Link requests (Requests): each name an app claims is posted to the main
room as its own message, saying what the device is (its model, OS and the
app's version), how its rider heard about downwind.pro and the address the
ask came from. A refusal says to email support@downwind.pro. A room admin
replies with a rider to link it, "new <name>" to add a new rider, reacts ✅
to take the name asked for, or 👎 to refuse it. Adding a new rider asks once
more (a ✅ on the bot's ➕ question); requests expire after 24 h. The message
is edited to say how it ended. Claims arrive, and links and refusals go, over MQTT (api_link.py);
!people reads GET /backend/devices, which needs DWP_API_TOKEN_FILE (dwp-api's
bearer token); DWP_API is the server (default https://api.downwind.pro).
"""

import json
import os
import re
import time
from fnmatch import fnmatchcase
import urllib.error
import urllib.request
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

API = os.environ.get("DWP_API", "https://api.downwind.pro").rstrip("/")
ACTIONS = {"!link": "link", "!unlink": "unlink", "!refuse": "refuse", "!hide": "hide", "!unhide": "unhide", "!quiet": "quiet", "!unquiet": "unquiet", "!forget": "forget"}
USAGE = {"link": "!link <device> <rider>", "unlink": "!unlink <device>", "refuse": "!refuse <device>",
         "hide": "!hide <device> [note]", "unhide": "!unhide <device>",
         "quiet": "!quiet <device>", "unquiet": "!unquiet <device>",
         "forget": "!forget <device>"}


# Live sessions (live/API.md /backend/live/*): straight to dwp-api over
# HTTP with the token, so they don't need MQTT.
LIVE_COMMANDS = {"!end", "!ban", "!unban", "!bans", "!push", "!motion", "!admin", "!unadmin", "!admins"}
HST = ZoneInfo("Pacific/Honolulu")
DURATION = re.compile(r"^(\d+(?:\.\d+)?)\s*(m|min|h|hr|d)?$")


class Trouble(Exception):
    pass


def minutes_of(text):
    """Minutes in "30m", "2h", "1.5h", "1d" or a plain number; None if it isn't one."""
    m = DURATION.match(text.strip().lower())
    if not m:
        return None
    n = float(m.group(1)) * {"h": 60, "hr": 60, "d": 1440}.get(m.group(2) or "m", 1)
    return n if n > 0 else None


def _until(epoch, now=None):
    """HH:MM today in HST, or "Sat 2026-12-26 HH:MM" for another day."""
    t = datetime.fromtimestamp(epoch, HST)
    today = datetime.fromtimestamp(now if now is not None else time.time(), HST).date()
    return f"{t:%H:%M}" if t.date() == today else f"{t:%a %Y-%m-%d %H:%M}"


def _sessions(n):
    return f"{n} live session" + ("" if n == 1 else "s")


def live_text(cmd, words, call=None, sender=None):
    """!end, !ban, !unban, !bans, !push, !admin, !unadmin, !admins: the reply."""
    call = call or _call
    if cmd in ("!admin", "!unadmin", "!admins"):
        return admin_command(cmd, words, call, sender)
    if cmd == "!push":
        if len(words) > 1 or (words and words[0].lower() not in ("on", "off")):
            return "Use !push, !push off or !push on."
        r = call("/backend/push", {"off": words[0].lower() == "off"} if words else None)
        if r.get("off"):
            since = f" since {_until(r['since'])}" if r.get("since") else ""
            return (f"🔇 Notifications are off{since}: nobody's phone or watch is told anything, Need help "
                    "included. Each one is posted here instead. !push on starts them again.")
        return "🔔 Notifications are on."
    if cmd == "!motion":
        return motion_command(words, call, sender)
    if cmd == "!bans":
        bans = call("/backend/live/bans")["bans"]
        if not bans:
            return "Nobody is banned from live sharing."
        return "\n".join(f"🚫 {b['who']} until {_until(b['until'])}" for b in bans)
    if not words:
        return {"!end": "Use !end <who> [escort|run].", "!ban": "Use !ban <who> <time> (30m, 2h, 1d).",
                "!unban": "Use !unban <who>."}[cmd]
    who = words[0].lower()
    if cmd == "!end":
        kind = words[1].lower() if len(words) > 1 else None
        if kind not in (None, "escort", "run") or len(words) > 2:
            return "Use !end <who> [escort|run]."
        ended = call("/backend/live/end", {"who": who, **({"kind": kind} if kind else {})})["ended"]
        if not ended:
            return f"{who} has no open " + (f"{kind} " if kind else "") + "live session."
        return f"⏹ Ended {who}'s {_sessions(len(ended))}. Their app keeps recording; live sharing is off for those."
    if cmd == "!unban":
        call("/backend/live/ban", {"who": who, "minutes": 0})
        return f"✅ {who} can share live again."
    minutes = minutes_of(" ".join(words[1:])) if len(words) > 1 else None
    if minutes is None:
        return "Use !ban <who> <time> (30m, 2h, 1d; plain numbers are minutes)."
    r = call("/backend/live/ban", {"who": who, "minutes": minutes})
    ended = f" Ended {_sessions(len(r['ended']))}." if r.get("ended") else ""
    return f"🚫 No live sharing from {who} until {_until(r['until'])}.{ended}"


def admin_command(cmd, words, call, sender):
    """!admin <rider>, !unadmin <rider>, !admins: the reply."""
    if cmd == "!admins":
        if words:
            return "Use !admins."
    elif len(words) != 1:
        return f"Use {cmd} <rider>."
    if cmd == "!admins":
        admins = call("/backend/admins")["admins"]
    else:
        admins = call("/backend/admins", {"rider": words[0].lower(), "admin": cmd == "!admin",
                                          "by": sender or "the bot"})["admins"]
    names = ", ".join(a["rider"] for a in admins)
    if cmd == "!admin":
        return f"🛠 {words[0].lower()} has the admin controls in the apps. Admins: {names}."
    if cmd == "!unadmin":
        return f"🛠 {words[0].lower()} no longer has the admin controls. Admins: {names or 'nobody'}."
    return f"🛠 Admins in the apps: {names}." if names else "Nobody has the admin controls in the apps yet."


DEVICE_VERBS = {"hide": "hid {t} from the counts", "unhide": "counted {t} again",
                "quiet": "quieted {t} (notifies like a guest)", "unquiet": "un-quieted {t}",
                "refuse": "refused {t}'s claim"}


def motion_text(sw):
    """Who may send watch motion captures, from dwp-api's switch."""
    everyone = "on for everyone" if sw.get("everyone") else "off for everyone"
    others = sorted((sw.get("riders") or {}).items())
    but = [f"{r} {'on' if on else 'off'}" for r, on in others]
    return f"📈 Motion captures are {everyone}" + (f", except: {', '.join(but)}" if but else "") + "."


def motion_command(words, call, sender=None):
    """!motion, !motion on|off, !motion on|off|default <rider>."""
    if not words:
        return motion_text(call("/backend/motion-switch"))
    choice = words[0].lower()
    if len(words) > 2 or choice not in ("on", "off", "default") or (choice == "default" and len(words) < 2):
        return "Use !motion, !motion on|off (everyone) or !motion on|off|default <rider>."
    body = {"on": None if choice == "default" else choice == "on", "by": sender or "bot"}
    if len(words) == 2:
        body["rider"] = words[1].lower()
    return motion_text(call("/backend/motion-switch", body))


def admin_text(msg, now=None):
    """What an admin did from the app (dwp-api's admin message), for the
    admin room. A link is said by Requests.app_link instead."""
    op, by = msg.get("op"), msg.get("by", "?")
    t = (msg.get("target") or "")[:8]
    if op == "push":
        what = ("turned notifications off for everyone, Need help included; each is posted here instead"
                if msg.get("off") else "turned notifications on")
    elif op in DEVICE_VERBS:
        what = DEVICE_VERBS[op].format(t=t)
    elif op == "ban":
        ended = f"; ended {_sessions(len(msg['ended']))}" if msg.get("ended") else ""
        until = f" until {_until(msg['until'], now)}" if msg.get("until") else ""
        what = f"banned {msg.get('who')} from live sharing{until}{ended}"
    elif op == "unban":
        what = f"lifted {msg.get('who')}'s live sharing ban"
    elif op == "end":
        n = len(msg.get("ended") or [])
        what = f"ended {msg.get('who')}'s {_sessions(n)}" if n else f"tried to end {msg.get('who')}'s live sessions (none open)"
    elif op == "admin-add":
        what = f"made {msg.get('rider')} an admin"
    elif op == "admin-remove":
        what = f"removed {msg.get('rider')} as an admin"
    elif op == "crew-new":
        what = f"made the crew {msg.get('crew_name') or msg.get('name')}"
    elif op == "crew-rename":
        what = f"renamed a crew to {msg.get('crew_name') or msg.get('name')}"
    elif op == "crew-delete":
        what = f"deleted the crew {msg.get('crew_name', '?')}"
    elif op == "crew-add":
        what = f"added {msg.get('rider')} to the crew {msg.get('crew_name', '?')}"
    elif op == "crew-remove":
        what = f"removed {msg.get('rider')} from the crew {msg.get('crew_name', '?')}"
    elif op == "motion":
        state = "back to everyone's setting" if msg.get("on") is None else ("on" if msg.get("on") else "off")
        what = (f"turned motion captures {state} for {msg['rider']}" if msg.get("rider")
                else f"turned motion captures {'on' if msg.get('on') else 'off'} for everyone")
    else:
        what = f"did {op}"
    return f"🛠 {by} (app): {what}."


def _call(path, body=None):
    token_file = os.environ.get("DWP_API_TOKEN_FILE")
    if not token_file:
        raise Trouble("I don't have dwp-api's token (DWP_API_TOKEN_FILE).")
    token = open(token_file).read().strip()
    req = urllib.request.Request(API + path, json.dumps(body).encode() if body is not None else None,
                                 {"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
                                 method="POST" if body is not None else "GET")
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        try:
            raise Trouble(json.load(e).get("error", str(e))) from e
        except ValueError:
            raise Trouble(str(e)) from e
    except OSError as e:
        raise Trouble(f"can't reach dwp-api: {e}") from e


KINDS = {"browser": ("🌐", "Browser", "browser"), "cli": ("⌨️", "CLI", "CLI")}


def what(p):
    """(icon, Name, name) for what a device is: an app, or a browser or a
    command line client that signed in (dwp #97)."""
    return KINDS.get(p.get("kind") or "", ("📱", "Device", "device"))


def describe(p):
    """One line about a device."""
    bits = [p["device"][:8]] + ([what(p)[2]] if p.get("kind") else [])
    # a phone vouches for its watch, and links a browser or CLI by its code
    follows = "linked by" if p.get("kind") else "watch of"
    if p.get("rider"):
        bits.append(f"is {p['rider']}" + (f" ({follows} {p['vouched_by'][:8]})" if p.get("vouched_by") else ""))
    elif p.get("vouched_by"):
        bits.append(f"{follows} {p['vouched_by'][:8]}")
    if p.get("claim"):
        bits.append(f"asks to be \"{p['claim']}\"")
    elif p.get("refused"):
        bits.append(f"\"{p['refused']}\" refused")
    if p.get("hidden"):
        bits.append("hidden")
    if p.get("quiet"):
        bits.append("quiet")
    if p.get("test"):
        bits.append("🧪 test, forgotten after 14 days unused")
    if p.get("n") is not None:
        bits.append(f"{p['n']} events" + (f", last {p['last'][5:16].replace('T', ' ')}" if p.get("last") else ""))
    if p.get("seen"):
        bits.append(f"seen {p['seen'][:16].replace('T', ' ')}")
    on = short_agent(p.get("agent") or "") or " ".join(x for x in (p.get("ver"), p.get("model")) if x)
    if on:
        bits.append(f"on {on}")
    if p.get("runs"):
        runs = p["runs"].split(",")
        bits.append(", ".join(runs[:3]) + (f" +{len(runs) - 3}" if len(runs) > 3 else ""))
    if p.get("note"):
        bits.append(f"({p['note']})")
    return " · ".join(bits)


BROWSERS = (("Edg/", "Edge"), ("Firefox/", "Firefox"), ("Chrome/", "Chrome"), ("Version/", "Safari"))


def short_agent(ua):
    """A User-Agent cut down to what says which build: "DwpPhone/41" from
    iOS's "DwpPhone/41 CFNetwork/1568 Darwin/24.0.0", the Android apps' own
    "DownwindPro-phone/1.0.12341 (Android 14; Google Pixel 8)" as it is,
    "Safari 18.2 (Macintosh)" from a browser's."""
    ua = ua.strip()
    if not ua:
        return ""
    if " CFNetwork/" in ua:
        return ua.split(" ")[0]
    if ua.startswith("Mozilla/"):
        system = re.search(r"\(([^;)]*)", ua)
        for mark, name in BROWSERS:
            m = re.search(re.escape(mark) + r"([\d.]+)", ua)
            if m:
                return f"{name} {m.group(1)}" + (f" ({system.group(1)})" if system else "")
    return ua[:80]


def people_text(words):
    days, rider = None, None
    for w in words:
        try:
            days = float(w)
        except ValueError:
            rider = w.lower()
    if days is None:
        days = 0 if rider else 7  # 0: all time
    people = _call(f"/backend/devices?days={days:g}")["devices"]
    if rider:
        people = [p for p in people if rider in (p.get("rider"), p.get("claim"))]
    when = f"in the last {days:g} days" if days > 0 else "ever"
    if not people:
        return f"No devices for {rider} {when}." if rider else f"Nobody in the apps {when}."
    return "\n".join(describe(p) for p in people)


def change_text(cmd, words, riders, send, reply):
    """Run !link and friends: send(kind, body, on_result) the command to
    dwp-api, and reply(text) once it answers. Returns a reply now, or None."""
    action = ACTIONS[cmd]
    if not words or (action == "link" and len(words) != 2) or (action not in ("link", "hide") and len(words) != 1):
        return f"Use {USAGE[action]} (the device is 4+ characters of a hash from !people)."
    body = {"device": words[0], "action": action}
    if action == "link":
        rider = words[1].lower()
        if rider not in riders:
            return f"{rider} isn't a rider yet; add them to riders first."
        body["rider"] = rider
    if action == "hide" and len(words) > 1:
        body["note"] = " ".join(words[1:])
    done = {"link": f"now {body.get('rider')}", "unlink": "unlinked", "refuse": "claim refused",
            "hide": "hidden from the counts", "unhide": "counted again",
            "quiet": "quiet: notifies like a guest", "unquiet": "notifies as usual",
            "forget": "forgotten"}[action]

    def answered(r):
        if r.get("ok"):
            reply(f"✅ {r['value']['device'][:8]} {done}; the apps catch up within a minute.")
        else:
            reply(f"❌ {r.get('why')}")
    send("devices", body, answered)
    return None


def command(cmd, words, riders, send, reply, sender=None):
    """A people command: the reply now (or None), and later replies through
    reply(text). Problems are replies too. sender is the room admin, for
    what's logged."""
    try:
        if cmd in LIVE_COMMANDS:
            return live_text(cmd, words, sender=sender)
        return people_text(words) if cmd == "!people" else change_text(cmd, words, riders, send, reply)
    except Trouble as e:
        return f"❌ {e}"


# --- Link requests ---------------------------------------------------------

NAME = re.compile(r"^[a-z][a-z0-9-]{1,19}$")
DENY = {"👎", "❌", "🚫"}
SUPPORT = "They can email support@downwind.pro"
# Names a device gets at once when it asks for one, no admin needed: riders
# for testing the apps. Whole-name globs; such a rider is kept off the hub,
# versus, compare and together (matrix-bot add_rider).
TEST_RIDERS = ("test-user*", "testrider*", "testuser*", "test-rider*")
AUTO_BY = "auto-accept (test rider)"


def is_test_rider(name):
    return bool(name) and NAME.match(name) is not None and any(fnmatchcase(name, g) for g in TEST_RIDERS)


def enabled():
    return bool(os.environ.get("DWP_API_TOKEN_FILE"))


def _clock(iso):
    try:
        return datetime.fromisoformat(iso).strftime("%Y-%m-%d %H:%M")
    except (TypeError, ValueError):
        return "?"


def about(p):
    """What the device said about itself when it asked: the app it is, the
    hardware, and where the ask came from. Empty when an older app asked."""
    bits = []
    if p.get("model") or p.get("os") or p.get("ver"):
        hw = " ".join(b for b in (p.get("model"), p.get("os"), p.get("ver") and f"app {p['ver']}") if b)
        bits.append(hw)
    if p.get("via"):
        bits.append(f"heard via \"{p['via']}\"")
    if p.get("ip"):
        bits.append(f"from {p['ip']}")
    return "; ".join(bits)


def request_text(p):
    expires = None
    try:
        expires = (datetime.fromisoformat(p["claimed"]) + timedelta(hours=24)).strftime("%Y-%m-%d %H:%M")
    except (KeyError, TypeError, ValueError):
        pass
    seen = f"{p['n']} events" + (f", last {_clock(p['last'])}" if p.get("last") else "") if p.get("n") else "no events yet"
    who = about(p)
    icon, name, _ = what(p)
    return (f"{icon} {name} {p['device'][:8]} asks to be {p['claim']} ({seen}"
            + (f"; {who}" if who else "") + "). "
            "✅ to accept that name, reply with a rider to link it to, "
            "\"new <name>\" to add them under another name, or 👎 to refuse."
            + (f" Expires {expires}." if expires else ""))


def auto_text(p):
    """A test rider's claim, posted as it's accepted."""
    icon, name, _ = what(p)
    who = about(p)
    return (f"{icon} {name} {p['device'][:8]} asks to be {p['claim']}"
            + (f" ({who})" if who else "") + ". 🧪 A test rider: accepting it automatically.")


def outcome_text(req, p, by=None):
    """The request message once it's settled; None while it's still open."""
    icon, name, _ = what(req)
    head = f"{icon} {name} {req['device'][:8]} asked to be {req['claim']}"
    if p is None:
        return f"{head}. It's gone from the server."
    if p.get("claim") and p.get("claimed") == req["claimed"]:
        return None
    if p.get("rider"):
        return f"{head}. ✅ Linked to {p['rider']}" + (f" by {by}." if by else ".")
    if not p.get("claim") and not p.get("refused"):
        return f"{head}. 🗑 Forgotten."
    if p.get("why") == "expired" and p.get("refused") == req["claim"]:
        return f"{head}. ⌛ Expired: nobody answered in 24 h."
    if p.get("refused") == req["claim"]:
        return f"{head}. ❌ Refused" + (f" by {by}." if by else ".") + f" {SUPPORT} to sort it out."
    return f"{head}. It asked for another name since."


class Requests:
    """The open link requests: {message id: {device, claim, claimed}}, and
    new-rider questions waiting for a second ✅: {message id: {req, name}},
    kept in a state file so a restart doesn't post them again."""

    def __init__(self, path):
        self.path = path
        try:
            with open(path) as f:
                state = json.load(f)
        except (OSError, ValueError):
            state = {}
        # A state file written before the device rename names the key
        # "person"; those requests are dropped rather than crash a handler.
        self.open = {m: r for m, r in state.get("open", {}).items() if "device" in r}
        self.confirms = {q: c for q, c in state.get("confirms", {}).items() if c.get("req") in self.open}

    def save(self):
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"open": self.open, "confirms": self.confirms}, f)
        os.replace(tmp, self.path)

    def on_device(self, p, post, edit, accept=None):
        """A device as dwp-api now has it (its device message): post a new
        claim, settle a request it answers. post(text) returns the message
        id, edit(message id, text) rewrites it. A claim for a test rider's
        name is linked at once by accept(name, device), which adds the rider
        if need be and returns an error string or None."""
        for mid, req in list(self.open.items()):
            if req["device"] != p["device"]:
                continue
            text = outcome_text(req, p, req.get("by"))
            if text:
                edit(mid, text)
                del self.open[mid]
        self.confirms = {q: c for q, c in self.confirms.items() if c["req"] in self.open}
        asked = {(r["device"], r["claimed"]) for r in self.open.values()}
        if p.get("claim") and (p["device"], p["claimed"]) not in asked:
            auto = accept is not None and is_test_rider(p["claim"])
            mid = post(auto_text(p) if auto else request_text(p))
            if mid:
                self.open[mid] = {"device": p["device"], "claim": p["claim"], "claimed": p["claimed"],
                                  "kind": p.get("kind")}
                if auto:
                    trouble = accept(p["claim"], p["device"])
                    if trouble:
                        edit(mid, request_text(p) + f" (❌ couldn't accept it automatically: {trouble})")
                    else:
                        self.open[mid]["by"] = AUTO_BY
        self.save()

    def expire(self, edit, now=None):
        """Edit the requests past 24 h (dwp-api expires them too, by the
        same clock, the next time it's asked)."""
        now = now if now is not None else time.time()
        for mid, req in list(self.open.items()):
            try:
                ends = (datetime.fromisoformat(req["claimed"]) + timedelta(hours=24)).timestamp()
            except (KeyError, TypeError, ValueError):
                ends = 0
            if ends <= now:
                icon, name, _ = what(req)
                edit(mid, f"{icon} {name} {req['device'][:8]} asked to be {req['claim']}. ⌛ Expired: "
                          "nobody answered in 24 h.")
                del self.open[mid]
        self.confirms = {q: c for q, c in self.confirms.items() if c["req"] in self.open}
        self.save()

    def plan(self, mid, words, riders):
        """What a reply (or a ✅, as the name asked for) means:
        ("link", rider), ("new", name) to be confirmed, or ("say", text)."""
        req = self.open[mid]
        words = [w.lower() for w in words]
        if not words or len(words) > 2 or (len(words) == 2 and words[0] != "new"):
            return "say", "Reply with a rider's name, or \"new <name>\" (✅ for the name asked for, 👎 to refuse)."
        if words[0] == "new" or (len(words) == 1 and words[0] == req["claim"] and words[0] not in riders):
            name = words[1] if len(words) == 2 else req["claim"]
            if name in riders:
                return "say", f"{name} is already a rider; reply just {name} to link it."
            if not NAME.match(name):
                return "say", f"{name} won't do as a rider name: 2-20 letters, digits or -, starting with a letter."
            return "new", name
        if words[0] not in riders:
            return "say", f"{words[0]} isn't a rider; reply \"new {words[0]}\" to add them."
        return "link", words[0]

    def ask_new(self, mid, name, post):
        """Ask before adding a rider: post(text) returns the question's id."""
        qid = post(f"➕ {name} isn't a rider yet. ✅ this to add {name} as a new rider and link "
                   f"device {self.open[mid]['device'][:8]} to them, 👎 to drop it.")
        if qid:
            self.confirms[qid] = {"req": mid, "name": name}
            self.save()

    def link(self, mid, name, sender, send, add_rider=None):
        """Link request mid's device to rider name, adding the rider first
        when add_rider is given (it returns an error string or None).
        send(kind, body) sends dwp-api the command; the request is settled
        by the device message that follows. Returns the bot's reply."""
        req = self.open[mid]
        note = ""
        if add_rider:
            trouble = add_rider(name)
            if trouble:
                return f"❌ couldn't add {name}: {trouble}"
            note = f" Their page is {name}.downwind.pro after the next publish."
        send("devices", {"device": req["device"], "action": "link", "rider": name})
        req["by"] = sender
        self.save()
        return f"✅ {req['device'][:8]} is {name}." + note

    def app_link(self, msg, riders, send, add_rider):
        """An admin's link from the app (dwp-api's admin message, op link):
        the device to rider, adding the rider first when the app asked for a
        new one. Settles the device's request post like a reply would.
        Returns the room's note."""
        by, device, name = f"{msg.get('by', '?')} (app)", msg.get("target") or "", (msg.get("rider") or "").lower()
        head = f"🛠 {by}: link {device[:8]} to {name}"
        if name not in riders:
            if not msg.get("new"):
                return f"{head}: ❌ {name} isn't a rider, and the app didn't ask to add them."
            if not NAME.match(name):
                return f"{head}: ❌ {name} won't do as a rider name."
            trouble = add_rider(name)
            if trouble:
                return f"{head}: ❌ couldn't add {name}: {trouble}"
        for req in self.open.values():
            if req["device"] == device:
                req["by"] = by
        self.save()
        send("devices", {"device": device, "action": "link", "rider": name})
        added = f" (added {name} as a new rider; their page is {name}.downwind.pro after the next publish)" \
            if name not in riders else ""
        return f"{head}: ✅{added}."

    def deny(self, mid, sender, send):
        req = self.open[mid]
        send("devices", {"device": req["device"], "action": "refuse"})
        req["by"] = sender
        self.save()
        return None
