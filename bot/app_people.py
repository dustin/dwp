"""Room admins' commands for the apps' people (devices), through dwp-api
(live/dwp-api, /v1/people): who's been saying they're going, linking a
device to a rider, hiding one from the public counts.

    !people [days]               people with events or changes in the last
                                 days (default 7)
    !link <person> <rider>       this device is that rider (approves a claim)
    !unlink <person>
    !refuse <person>             turn down the name it claimed
    !hide <person> [note]        leave it out of the counts everyone sees
    !unhide <person>

<person> is 4 or more characters of the hash !people shows.

Link requests (Requests): each name an app claims is posted to the main
room as its own message. A room admin replies with a rider to link it,
"new" (or "new <name>") to add a new rider and link it, reacts ✅ to take
the name asked for (a new rider if there's none), or 👎 to refuse it; dwp-api expires it after 24 h. The message is edited to say how
it ended. Needs
DWP_API_TOKEN_FILE (dwp-api's bearer token); DWP_API is the server
(default https://api.downwind.pro, or the tailnet reads listener).
"""

import json
import os
import re
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta

API = os.environ.get("DWP_API", "https://api.downwind.pro").rstrip("/")
ACTIONS = {"!link": "link", "!unlink": "unlink", "!refuse": "refuse", "!hide": "hide", "!unhide": "unhide"}
USAGE = {"link": "!link <person> <rider>", "unlink": "!unlink <person>", "refuse": "!refuse <person>",
         "hide": "!hide <person> [note]", "unhide": "!unhide <person>"}


class Trouble(Exception):
    pass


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


def describe(p):
    """One line about a person."""
    bits = [p["person"][:8]]
    if p.get("rider"):
        bits.append(f"is {p['rider']}" + (f" (watch of {p['vouched_by'][:8]})" if p.get("vouched_by") else ""))
    elif p.get("vouched_by"):
        bits.append(f"watch of {p['vouched_by'][:8]}")
    if p.get("claim"):
        bits.append(f"asks to be \"{p['claim']}\"")
    elif p.get("refused"):
        bits.append(f"\"{p['refused']}\" refused")
    if p.get("hidden"):
        bits.append("hidden")
    if p.get("n") is not None:
        bits.append(f"{p['n']} events" + (f", last {p['last'][5:16].replace('T', ' ')}" if p.get("last") else ""))
    if p.get("runs"):
        runs = p["runs"].split(",")
        bits.append(", ".join(runs[:3]) + (f" +{len(runs) - 3}" if len(runs) > 3 else ""))
    if p.get("note"):
        bits.append(f"({p['note']})")
    return " · ".join(bits)


def people_text(words):
    try:
        days = float(words[0]) if words else 7
    except ValueError:
        return "!people takes a number of days, like !people 30"
    people = _call(f"/v1/people?days={days:g}")["people"]
    if not people:
        return f"Nobody in the apps in the last {days:g} days."
    return "\n".join(describe(p) for p in people)


def change_text(cmd, words, riders):
    """Run !link and friends; returns the reply."""
    action = ACTIONS[cmd]
    if not words or (action == "link" and len(words) != 2) or (action not in ("link", "hide") and len(words) != 1):
        return f"Use {USAGE[action]} (the person is 4+ characters of a hash from !people)."
    body = {"person": words[0], "action": action}
    if action == "link":
        rider = words[1].lower()
        if rider not in riders:
            return f"{rider} isn't a rider yet; add them to riders first."
        body["rider"] = rider
    if action == "hide" and len(words) > 1:
        body["note"] = " ".join(words[1:])
    p = _call("/v1/people", body)
    done = {"link": f"now {p['rider']}", "unlink": "unlinked", "refuse": "claim refused",
            "hide": "hidden from the counts", "unhide": "counted again"}[action]
    return f"✅ {p['person'][:8]} {done}; the apps catch up within a minute.\n{describe(p)}"


def command(cmd, words, riders):
    """The reply to a people command, problems included."""
    try:
        return people_text(words) if cmd == "!people" else change_text(cmd, words, riders)
    except Trouble as e:
        return f"❌ {e}"


# --- Link requests ---------------------------------------------------------

REQUESTS_EVERY = 60  # seconds between looks for new claims
NAME = re.compile(r"^[a-z][a-z0-9-]{1,19}$")
DENY = {"👎", "❌", "🚫"}


def enabled():
    return bool(os.environ.get("DWP_API_TOKEN_FILE"))


def _clock(iso):
    try:
        return datetime.fromisoformat(iso).strftime("%Y-%m-%d %H:%M")
    except (TypeError, ValueError):
        return "?"


def request_text(p):
    expires = None
    try:
        expires = (datetime.fromisoformat(p["claimed"]) + timedelta(hours=24)).strftime("%Y-%m-%d %H:%M")
    except (KeyError, TypeError, ValueError):
        pass
    seen = f"{p['n']} events" + (f", last {_clock(p['last'])}" if p.get("last") else "") if p.get("n") else "no events yet"
    return (f"📱 Device {p['person'][:8]} asks to be {p['claim']} ({seen}). "
            "✅ to accept that name (a new rider if there's none), reply with a rider "
            "to link it to, \"new <name>\" to add them under another name, or 👎 to refuse."
            + (f" Expires {expires}." if expires else ""))


def outcome_text(req, p, by=None):
    """The request message once it's settled; None while it's still open."""
    head = f"📱 Device {req['person'][:8]} asked to be {req['claim']}"
    if p is None:
        return f"{head}. It's gone from the server."
    if p.get("claim") and p.get("claimed") == req["claimed"]:
        return None
    if p.get("rider"):
        return f"{head}. ✅ Linked to {p['rider']}" + (f" by {by}." if by else ".")
    if p.get("why") == "expired" and p.get("refused") == req["claim"]:
        return f"{head}. ⌛ Expired: nobody answered in 24 h."
    if p.get("refused") == req["claim"]:
        return f"{head}. ❌ Refused" + (f" by {by}." if by else ".")
    return f"{head}. It asked for another name since."


class Requests:
    """The open link requests: {message id: {person, claim, claimed}},
    kept in a state file so a restart doesn't post them again."""

    def __init__(self, path):
        self.path = path
        try:
            with open(path) as f:
                self.open = json.load(f)
        except (OSError, ValueError):
            self.open = {}
        self.at = -REQUESTS_EVERY

    def save(self):
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(self.open, f)
        os.replace(tmp, self.path)

    def check(self, post, edit):
        """Post new claims and settle finished ones; post(text) returns the
        message id, edit(message id, text) rewrites it. At most every
        REQUESTS_EVERY seconds."""
        if time.monotonic() - self.at < REQUESTS_EVERY:
            return
        self.at = time.monotonic()
        people = {p["person"]: p for p in _call("/v1/people?days=3")["people"]}
        for mid, req in list(self.open.items()):
            text = outcome_text(req, people.get(req["person"]), req.get("by"))
            if text:
                edit(mid, text)
                del self.open[mid]
        asked = {(r["person"], r["claimed"]) for r in self.open.values()}
        for p in people.values():
            if p.get("claim") and (p["person"], p["claimed"]) not in asked:
                mid = post(request_text(p))
                if mid:
                    self.open[mid] = {"person": p["person"], "claim": p["claim"], "claimed": p["claimed"]}
        self.save()

    def answer(self, mid, words, sender, riders, add_rider):
        """A room admin's reply to request mid: a rider, "new" or "new
        <name>". Returns the bot's reply. add_rider(name) adds a riders row
        and returns an error string or None."""
        req = self.open[mid]
        words = [w.lower() for w in words]
        if not words or len(words) > 2 or (len(words) == 2 and words[0] != "new"):
            return "Reply with a rider's name, \"new\", or \"new <name>\" (👎 to refuse)."
        if words[0] == "new":
            name = words[1] if len(words) == 2 else req["claim"]
            if name in riders:
                return f"{name} is already a rider; reply just {name} to link it."
            if not NAME.match(name):
                return f"{name} won't do as a rider name: 2-20 letters, digits or -, starting with a letter."
            trouble = add_rider(name)
            if trouble:
                return f"❌ couldn't add {name}: {trouble}"
            note = (f" Their site needs \"{name}\" in dwpRiders (nixos-configs "
                    f"hosts/aws1/configuration.nix) and an aws1 switch for {name}.downwind.pro.")
        else:
            name, note = words[0], ""
            if name not in riders:
                return f"{name} isn't a rider; reply \"new {name}\" to add them."
        try:
            _call("/v1/people", {"person": req["person"], "action": "link", "rider": name})
        except Trouble as e:
            return f"❌ {e}"
        req["by"] = sender
        self.at = -REQUESTS_EVERY  # settle it on the next look
        self.save()
        return f"✅ {req['person'][:8]} is {name}." + note

    def deny(self, mid, sender):
        req = self.open[mid]
        try:
            _call("/v1/people", {"person": req["person"], "action": "refuse"})
        except Trouble as e:
            return f"❌ {e}"
        req["by"] = sender
        self.at = -REQUESTS_EVERY
        self.save()
        return None
