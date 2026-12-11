"""feed.py: the live feed in memory, with the request path reduced to
applying a batch and telling the observers. dwp-api serves /v1/live from it.

The shape:

    Feed      the state, and the only thing a request touches. apply()
              changes structures and returns the edges that came true. It
              never waits on an observer, so a slow one cannot slow a
              batch, and a batch cannot block one.
    Edge      something that became true: a session started, ended, went
              quiet, carried a message, changed destination, or came due
              for its went.
    Effects   one thread that owns the observers. It drains the edges the
              requests posted, and on each tick re-checks the conditions
              that are true of the state rather than of a moment.
    the observers
              persist   write what's pending to SQLite, and prune
              went      the run event a recorded run adds (run_events.went)
              nudge     the bot's live messages over MQTT (api_bus)

Everything that changes a live session comes through apply(): the apps'
signed batches, and dwp-live-replay's (POST /backend/live/replay). The log is
written behind the feed and read only at startup, so a writer that went
straight to SQLite would never be seen.

Went belongs to an observer and not to a request: the request path
shouldn't have to know that a ten-minute run at a spot counts as went.

Reads never leave here either: snapshot(), escorts(), eta() and near() are
the same shapes app_live computes from SQLite, from these structures.

An ack means "in memory", not "on disk"; the log follows within a tick.
"""

import json
import math
import queue
import threading
import time
from collections import defaultdict
from datetime import datetime

from app_live import (ACTIVE, ESCORT_ICON, ESCORT_TAIL, ETA_WINDOW, FINISH_SHOWN,
                      HELP_SHOWN, LIVE_KEEP, MESSAGE_SHOWN, NEAR_M, TRAIL,
                      _metres, guest_name)
from run_events import HST, Refused, WENT_AFTER

STARTED, ENDED, MESSAGE, DESTINATION = "started", "ended", "message", "destination"
WENT_DUE, QUIET, PERSIST = "went-due", "quiet", "persist"


class Tick:
    """What the observers see on a tick with no session attached: the turn
    of the loop, where the level conditions and the write get their chance."""
    kind, sid, rider, person, spot, t, message, escort = (PERSIST,) + (None,) * 7


class Edge:
    """Something that became true, for the observers. rider, spot and escort
    are carried so an observer needn't go back to the feed for them."""
    __slots__ = ("kind", "sid", "rider", "person", "spot", "t", "message", "escort")

    def __init__(self, kind, ses, t=None, message=None):
        self.kind, self.sid, self.t, self.message = kind, ses.id, t if t is not None else time.time(), message
        self.rider, self.person, self.spot = ses.rider, ses.person, ses.spot
        self.escort = ses.escort

    def __repr__(self):
        return f"<Edge {self.kind} {self.sid}>"


class Session:
    """One live_sessions row."""
    __slots__ = ("id", "person", "rider", "spot", "started", "last", "ended", "went",
                 "replay_of", "replay_started", "foil", "board",
                 "dest", "dest_lat", "dest_lon", "dest_seq", "dest_at",
                 "escort", "escort_label", "escort_for")


class Message:
    __slots__ = ("id", "t", "text", "urgent", "received")

    def __init__(self, mid, t, text, urgent, received):
        self.id, self.t, self.text, self.urgent, self.received = mid, t, text, urgent, received


class Feed:
    """The live feed. One lock covers it: batches arrive every 10 s per
    active rider and the snapshot is read on every poll, so the critical
    section is short and there is no reason to shard it."""

    def __init__(self, now=None):
        self.lock = threading.RLock()
        self.sessions = {}      # sid -> Session
        self.points = {}        # sid -> {t: (lat, lon, spd, hr)}
        self.msgs = {}        # sid -> {mid: Message}; not "messages", which is a method
        self.person_rider = {}  # person -> rider, from the people table
        self.pending = {}       # sid -> what a session has taken but not written
        self.quiet = set()      # sids already told went quiet; cleared when they speak again
        self.seq = 0            # counts batches applied: what a stream has seen (snapshot seq=)
        self.seqs = {}          # sid -> {t: the seq that brought the point}; loaded points are 0
        self.changed = threading.Condition(self.lock)  # notified on each batch, for the streams

    # -- boot ----------------------------------------------------------

    def load(self, db, now=None):
        """Rebuild from SQLite: everything the log still keeps, which is
        LIVE_KEEP of sessions and their points. The bot asks /v1/live/started
        for as much as a day back (bot/live_runs.py keeps an announced run
        that long), so a narrower window would answer it with sessions it is
        still waiting on. snapshot() needs far less of this — FINISH_SHOWN,
        or an urgent message within HELP_SHOWN — but the rest is what the
        database holds anyway, and holding it here keeps the log off the
        read path entirely."""
        now = now if now is not None else time.time()
        edge = now - LIVE_KEEP
        with self.lock:
            for s in db.execute("SELECT * FROM live_sessions WHERE coalesce(last, started) >= ?"
                                " OR EXISTS (SELECT 1 FROM live_messages m WHERE m.session = live_sessions.id"
                                "             AND m.urgent = 1 AND m.received >= ?)", (edge, edge)):
                ses = Session()
                for k in Session.__slots__:
                    setattr(ses, k, s[k] if k in s.keys() else None)
                self.sessions[ses.id] = ses
                self.points[ses.id] = {p["t"]: (p["lat"], p["lon"], p["spd"], p["hr"]) for p in
                                       db.execute("SELECT t, lat, lon, spd, hr FROM live_points"
                                                  " WHERE session = ? ORDER BY t", (ses.id,))}
                self.seqs[ses.id] = dict.fromkeys(self.points[ses.id], 0)
                self.msgs[ses.id] = {m["id"]: Message(m["id"], m["t"], m["text"], m["urgent"], m["received"])
                                         for m in db.execute("SELECT * FROM live_messages WHERE session = ?"
                                                              " AND received >= ?", (ses.id, edge))}
                if ses.ended is None and ses.last is not None and now - ses.last >= FINISH_SHOWN:
                    self.quiet.add(ses.id)  # long gone: no news to the bot after a restart
        self.load_riders(db)

    def load_riders(self, db):
        """person -> rider from the people table. dwp-api calls this after
        anything that can change a link (a claim, a pairing, the bot's
        !link), so a new session gets the right name without a restart."""
        riders = {p["person"]: p["rider"] for p in
                  db.execute("SELECT person, rider FROM people WHERE rider IS NOT NULL")}
        with self.lock:
            self.person_rider = riders

    def set_rider(self, person, rider):
        """The people path calls this when a claim or a link changes."""
        with self.lock:
            if rider:
                self.person_rider[person] = rider
            else:
                self.person_rider.pop(person, None)

    def rider_for(self, person):
        with self.lock:
            return self.person_rider.get(person) or guest_name(person)

    # -- the write path -------------------------------------------------

    def apply(self, batch, rider, now=None, replay=None):
        """Apply a parsed batch and return (session, the edges it made).
        Mirrors app_live.accept's refusals and dedup. Nothing here acts on
        the edges: the observers do, on their own thread. replay is
        (of, started) for a session dwp-live-replay begins, set before the
        started edge goes out so every observer sees it as a replay."""
        now = now if now is not None else batch.now
        sid, person = batch.sid, batch.person
        with self.lock:
            ses = self.sessions.get(sid)
            if ses and ses.person != person:
                raise Refused("that session is taken")
            escorting = batch.escort is not None
            if ses and (ses.escort is None) != (batch.escort is None):
                raise Refused("a run can't become an escort, or an escort a run")
            edges = []
            begun = not ses
            if not ses:
                ses = Session()
                for k in Session.__slots__:
                    setattr(ses, k, None)
                ses.id, ses.person, ses.rider = sid, person, rider
                ses.spot, ses.started = batch.spot, batch.started
                if replay:
                    ses.replay_of, ses.replay_started = replay
                self.sessions[sid] = ses
                self.points[sid] = {}
                self.seqs[sid] = {}
                self.msgs[sid] = {}
            if escorting:  # before the edges, so an edge carries it
                icon, label, who = batch.escort
                ses.escort, ses.escort_label, ses.escort_for = icon, label, who
            if begun:
                edges.append(Edge(STARTED, ses, now))
            pts = self.points[sid]
            added = [r for r in batch.rows if r[0] not in pts]  # INSERT OR IGNORE
            self.seq += 1
            seqs = self.seqs[sid]
            for r in added:
                pts[r[0]] = r[1:]
                seqs[r[0]] = self.seq
            if added:
                self.quiet.discard(sid)  # it spoke again: it may go quiet twice
            store = self.msgs[sid]
            new = []
            for mid, t, text, urgent in batch.msgs:  # _message's tuple
                if mid in store:
                    continue
                m = Message(mid, t, text, urgent, now)
                store[mid] = m
                new.append(m)
                edges.append(Edge(MESSAGE, ses, t, m))
            if pts:
                ses.last = max(pts)
            if batch.spot is not None:
                ses.spot = batch.spot
            if batch.ended and ses.ended is None:
                ses.ended = now
                edges.append(Edge(ENDED, ses, now))
            # A destination changed *during* a run counts up; the first batch
            # that names one doesn't (app_live.accept's dest_seq).
            extras = batch.extras
            had_dest = ses.dest
            changed = bool(extras.get("dest")) and had_dest is not None and extras["dest"] != had_dest
            if extras:
                extras = dict(extras, dest_at=now)
                if changed:
                    extras["dest_seq"] = (ses.dest_seq or 0) + 1
            for k, v in extras.items():
                setattr(ses, k, v)
            if changed:
                edges.append(Edge(DESTINATION, ses, now))

            pend = self.pending.setdefault(sid, {"points": {}, "messages": {}, "session": False})
            pend["session"] = True  # the row carries gear, destination and escort too
            for r in added:
                pend["points"][r[0]] = r[1:]
            for m in new:
                pend["messages"][m.id] = m
            self.changed.notify_all()
            return ses, edges

    def wait(self, seq, timeout):
        """Block until a batch after seq is applied, or timeout; the seq now."""
        with self.changed:
            self.changed.wait_for(lambda: self.seq != seq, timeout)
            return self.seq

    # -- conditions of the state, re-checked each tick ------------------

    def due(self, now=None):
        """Went is a condition that stays true until it is acted on, so it is
        found again every tick. Quiet is reported once — it would otherwise
        hold for as long as the session sits quiet, and an observer that turns
        it into a post would post every tick. A session that speaks again is
        marked quiet afresh."""
        now = now if now is not None else time.time()
        with self.lock:
            out = []
            for ses in self.sessions.values():
                if ses.escort is not None:
                    continue
                if ses.went is None and ses.replay_of is None and ses.spot and (ses.last or 0) - ses.started >= WENT_AFTER:
                    out.append(Edge(WENT_DUE, ses, now))
                if (ses.ended is None and ses.last is not None and ses.id not in self.quiet
                        and now - ses.last >= ACTIVE):
                    out.append(Edge(QUIET, ses, now))
                    self.quiet.add(ses.id)
            return out

    def mark_went(self, ses, event_id):
        with self.lock:
            ses.went = event_id

    def prune(self, now=None):
        """Forget sessions nobody has heard from for LIVE_KEEP, in memory
        and in what's pending. The database's own _prune runs with them."""
        now = now if now is not None else time.time()
        with self.lock:
            for sid in [s.id for s in self.sessions.values() if (s.last or s.started) < now - LIVE_KEEP]:
                self.sessions.pop(sid, None)
                self.points.pop(sid, None)
                self.seqs.pop(sid, None)
                self.msgs.pop(sid, None)
                self.pending.pop(sid, None)
                self.quiet.discard(sid)

    # -- the read path --------------------------------------------------

    def snapshot(self, riders=None, after=0.0, now=None, seq=None):
        """GET /v1/live and the `near` half of a batch, from memory. With
        seq (GET /v1/live/stream), the points that came in batches after
        seq instead of those timed after `after`, so a batch that catches up
        on older points is sent too; seq 0 is everything, thinned as for a
        full poll. Every rider shown is listed whatever the points, so the
        list is complete either way."""
        now = now if now is not None else time.time()
        with self.lock:
            out = []
            for ses in sorted(self.sessions.values(), key=lambda s: (s.rider, -(s.last or s.started))):
                if ses.escort is not None:
                    continue
                if out and out[-1]["rider"] == ses.rider:
                    continue  # a rider's latest session only
                if not (max(ses.last or 0, ses.ended or 0) >= now - FINISH_SHOWN
                        or self._urgent_since(ses.id, now - HELP_SHOWN)):
                    continue
                if riders and ses.rider not in riders:
                    continue
                out.append(self._row(ses, after, now, seq))
            snap = {"now": now, "riders": out,
                    "escorts": self.escorts(0.0 if seq is not None else after, now)}
            if seq is not None:
                snap["seq"] = self.seq
            return snap

    def _urgent_since(self, sid, edge):
        return any(m.urgent and m.received >= edge for m in self.msgs.get(sid, {}).values())

    def _row(self, ses, after, now, seq=None):
        own, seqs = self.points[ses.id], self.seqs.get(ses.id, {})
        if seq is None:
            pts = [[t, *own[t]] for t in sorted(own) if t > after]
            full = not after
        else:
            pts = [[t, *own[t]] for t in sorted(own) if not seq or seqs.get(t, 0) > seq]
            full = not seq
        if full and len(pts) > TRAIL:
            step = math.ceil(len(pts) / TRAIL)
            pts = pts[::step] + ([pts[-1]] if (len(pts) - 1) % step else [])
        dest = {"name": ses.dest, "lat": ses.dest_lat, "lon": ses.dest_lon} if ses.dest else None
        state = "ended" if ses.ended is not None else "live" if (ses.last or 0) >= now - ACTIVE else "quiet"
        return {"rider": ses.rider, "session": ses.id, "spot": ses.spot, "started": ses.started,
                "last": ses.last, "ended": ses.ended, "state": state,
                "replay": {"of": ses.replay_of, "started": ses.replay_started} if ses.replay_of else None,
                "message": self._latest(ses.id, now), "foil": ses.foil, "board": ses.board,
                "destination": dest,
                "eta": self.eta(ses.id, dest, now) if dest and state == "live" else None,
                "points": pts}

    def _latest(self, sid, now):
        store = self.msgs.get(sid)
        if not store:
            return None
        m = max(store.values(), key=lambda m: (m.t, m.received))
        if not m.urgent and m.t < now - MESSAGE_SHOWN:
            return None
        return {"id": m.id, "t": m.t, "text": m.text, "urgent": bool(m.urgent)}

    def escorts(self, after=0.0, now=None, latest_too=False):
        now = now if now is not None else time.time()
        with self.lock:
            out, seen = [], set()
            for ses in sorted(self.sessions.values(), key=lambda s: -(s.last or 0)):
                if ses.escort is None or ses.ended is not None or (ses.last or 0) < now - ACTIVE:
                    continue
                if ses.person in seen:
                    continue
                seen.add(ses.person)
                pts = [[t, *self.points[ses.id][t][:4]] for t in
                       sorted(self.points[ses.id]) if t > (after or ses.last - ESCORT_TAIL)]
                if not pts and latest_too and self.points[ses.id]:
                    t = max(self.points[ses.id])
                    pts = [[t, *self.points[ses.id][t][:4]]]
                out.append({"name": ses.rider, "session": ses.id, "label": ses.escort_label,
                            "icon": ses.escort if ses.escort != "escort" else ESCORT_ICON,
                            "for": json.loads(ses.escort_for) if ses.escort_for else [],
                            "last": ses.last, "points": pts})
            return sorted(out, key=lambda e: (e["label"] or e["name"]).lower())

    def eta(self, sid, dest, now=None, window=None):
        now = now if now is not None else time.time()
        with self.lock:
            pts = self.points.get(sid)
            if not pts:
                return None
            t = max(pts)
            lat, lon = pts[t][0], pts[t][1]
            first = min((k for k in pts if k >= t - (window or ETA_WINDOW)), default=None)
            to_go = _metres({"lat": lat, "lon": lon}, {"lat": dest["lat"], "lon": dest["lon"]})
            out = {"km": round(to_go / 1000, 2), "kmh": None, "minutes": None}
            if first is not None and t - first >= 15:
                f = pts[first]
                closing = (_metres({"lat": f[0], "lon": f[1]},
                                   {"lat": dest["lat"], "lon": dest["lon"]}) - to_go) / (t - first)
                out["kmh"] = round(closing * 3.6, 1)
                if closing > 0.3:
                    out["minutes"] = round(to_go / closing / 60)
            return out

    def near(self, sid, after, now=None):
        """The `near` a batch asked for: the others within NEAR_M of this
        session's latest point. Same shapes as snapshot()."""
        now = now if now is not None else time.time()
        with self.lock:
            pts = self.points.get(sid)
            if not pts:
                return {"now": now, "riders": [], "escorts": []}
            t = max(pts)
            me = {"rider": self.sessions[sid].rider, "lat": pts[t][0], "lon": pts[t][1]}
            out = []
            for r in self.snapshot(after=after, now=now)["riders"]:
                if r["rider"] == me["rider"]:
                    continue
                if not (r["state"] == "live" or (r["message"] or {}).get("urgent")):
                    continue
                if not r["points"]:
                    own = self.points.get(r["session"])
                    if not own:
                        continue
                    lt = max(own)
                    r["points"] = [[lt, *own[lt]]]
                last = r["points"][-1]
                if _metres(me, {"lat": last[1], "lon": last[2]}) <= NEAR_M:
                    out.append(r)
            close = [e for e in self.escorts(after, now, latest_too=True)
                     if e["session"] != sid and e["points"]
                     and _metres(me, {"lat": e["points"][-1][1], "lon": e["points"][-1][2]}) <= NEAR_M]
            return {"now": now, "riders": out, "escorts": close}

    # -- what the bot asks for -------------------------------------------

    def km(self, sid):
        """How far the run has gone, the length of its track."""
        pts = [self.points[sid][t] for t in sorted(self.points.get(sid, {}))]
        return round(sum(_metres({"lat": p[0], "lon": p[1]}, {"lat": q[0], "lon": q[1]})
                         for p, q in zip(pts, pts[1:])) / 1000, 2)

    def position(self, sid, t):
        """{lat, lon} of the point nearest before t (else the first after),
        or nulls: where the rider was when they sent a message."""
        pts = self.points.get(sid)
        if not pts:
            return {"lat": None, "lon": None}
        before = [k for k in pts if k <= t]
        p = pts[max(before) if before else min(pts)]
        return {"lat": p[0], "lon": p[1]}

    def after_urgent(self, sid, t, mid):
        """Whether the message before (t, mid) in this session was urgent:
        a quick one answering a help request."""
        earlier = [m for m in self.msgs.get(sid, {}).values()
                   if m.t < t or (m.t == t and m.id != mid)]
        return bool(earlier) and bool(max(earlier, key=lambda m: m.t).urgent)

    def started(self, since):
        """Sessions that started, or were last heard from, after `since`
        (epoch s), for the bot's "started a run" and "finished" posts."""
        with self.lock:
            out = []
            for ses in sorted(self.sessions.values(), key=lambda s: s.started):
                if ses.escort is not None:
                    continue
                heard = ses.ended if ses.ended is not None else ses.last
                if not (ses.started > since or (heard is not None and heard > since)):
                    continue
                out.append({"rider": ses.rider, "session": ses.id, "spot": ses.spot,
                            "started": ses.started, "last": ses.last, "ended": ses.ended,
                            "km": self.km(ses.id),
                            "replay": {"of": ses.replay_of, "started": ses.replay_started}
                            if ses.replay_of else None})
            return out

    def messages(self, since):
        """Quick messages received after `since` (server clock), oldest
        first, for the bot's posts."""
        with self.lock:
            found = []
            for sid, store in self.msgs.items():
                ses = self.sessions.get(sid)
                if ses is None:
                    continue
                for m in store.values():
                    if m.received > since:
                        found.append((m.received, m.t, sid, ses, m))
            found.sort(key=lambda f: (f[0], f[1]))
            return [{"rider": ses.rider, "session": sid, "spot": ses.spot, "id": m.id, "t": m.t,
                     "text": m.text, "urgent": bool(m.urgent), "received": m.received,
                     **self.position(sid, m.t),
                     "replay": {"of": ses.replay_of, "started": ses.replay_started}
                     if ses.replay_of else None,
                     "after_urgent": self.after_urgent(sid, m.t, m.id)}
                    for _, _, sid, ses, m in found]

    def facts(self, edge):
        with self.lock:
            ses = self.sessions.get(edge.sid)
            if ses is None:
                return {"event": edge.kind, "session": edge.sid}
            replay = ({"of": ses.replay_of, "started": ses.replay_started}
                      if ses.replay_of else None)
            out = {"event": edge.kind, "session": ses.id, "rider": ses.rider, "spot": ses.spot,
                   "started": ses.started, "last": ses.last, "ended": ses.ended,
                   "km": self.km(ses.id), "replay": replay}
            if edge.message is not None:
                out["message"] = {"rider": ses.rider, "session": ses.id, "spot": ses.spot,
                                  "id": edge.message.id, "t": edge.message.t,
                                  "text": edge.message.text, "urgent": bool(edge.message.urgent),
                                  "received": edge.message.received, "replay": replay,
                                  **self.position(ses.id, edge.message.t)}
            return out

    # -- what a session has taken but not written -----------------------

    def take(self):
        """What's pending, handed over and cleared in one step, with each
        session's row as it stands: [(sid, row or None, pend)]. A batch
        applied while the write runs lands in a fresh pending of its own,
        so nothing is cleared that wasn't written."""
        with self.lock:
            if not self.pending:
                return []
            out = []
            for sid, pend in self.pending.items():
                ses = self.sessions.get(sid)
                row = tuple(getattr(ses, k) for k in SESSION_COLUMNS) if ses is not None else None
                out.append((sid, row, pend))
            self.pending = {}
            return out

    def untake(self, sid, pend):
        """Put back what a failed write took, under anything newer."""
        with self.lock:
            now = self.pending.setdefault(sid, {"points": {}, "messages": {}, "session": False})
            now["points"] = {**pend["points"], **now["points"]}
            now["messages"] = {**pend["messages"], **now["messages"]}
            now["session"] = now["session"] or pend["session"]




class Effects:
    """The observers, on one thread. Requests post edges and move on; this
    drains them, and re-checks the conditions that are true of the state
    rather than of a moment each tick."""

    def __init__(self, feed, every=1.0, log=print):
        self.feed, self.every, self.log = feed, every, log
        self.q = queue.Queue()
        self.stop = threading.Event()
        self.subs = defaultdict(list)
        self.thread = threading.Thread(target=self.run, name="effects", daemon=True)

    def on(self, kind, fn):
        self.subs[kind].append(fn)
        return fn

    def post(self, edges):
        """From the request path. Never blocks: a full queue means the
        observer is behind."""
        for e in edges:
            self.q.put(e)

    def run(self):
        while not self.stop.is_set():
            try:
                self._dispatch(self.q.get(timeout=self.every))
            except queue.Empty:
                pass
            except Exception as e:
                self.log(f"effect failed: {e!r}")
            for e in self.feed.due():
                self._dispatch(e)
            self._dispatch(Tick())  # and the write, whether or not a batch came
        self._drain()

    def _drain(self):
        while True:
            try:
                self._dispatch(self.q.get_nowait())
            except queue.Empty:
                return

    def _dispatch(self, edge):
        for fn in self.subs.get(edge.kind, ()):
            try:
                fn(self.feed, edge)
            except Exception as e:
                self.log(f"{edge.kind} observer failed: {e!r}")

    def start(self):
        self.thread.start()

    def halt(self):
        """Stop, finishing what's queued — so a clean stop loses nothing."""
        self.stop.set()
        self.thread.join(timeout=30)


SESSION_COLUMNS = ("id", "person", "rider", "spot", "started", "last", "ended", "went",
                   "replay_of", "replay_started", "foil", "board",
                   "dest", "dest_lat", "dest_lon", "dest_seq", "dest_at",
                   "escort", "escort_label", "escort_for")

_INSERT_SESSION = ("INSERT OR REPLACE INTO live_sessions"
                   "(id, person, rider, spot, started, last, ended, went,"
                   " replay_of, replay_started, foil, board,"
                   " dest, dest_lat, dest_lon, dest_seq, dest_at,"
                   " escort, escort_label, escort_for)"
                   " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")


PRUNE_EVERY = 600  # seconds between prunes of the feed and the log


def persist(db_path, prune_every=PRUNE_EVERY, written=None):
    """An observer that writes what's pending, on the POSTs that made it.
    Idempotent on the same primary keys the request path deduped on, so a
    failure can be retried in full. A tick with nothing pending touches
    nothing: the connection is opened once, on the first write. Every
    prune_every it also forgets what's older than LIVE_KEEP, in the feed
    and in the log (what app_live.accept's _prune did on every batch).
    written() is called after a tick that wrote anything: push's Waker,
    which reads the log, so it never looks before the rows are there."""
    import app_live
    import run_events
    state = {"db": None, "pruned": time.time()}

    def conn():
        if state["db"] is None:
            state["db"] = run_events.connect(db_path)
        return state["db"]

    def observer(feed, edge):
        if edge.kind != PERSIST:
            return
        now = time.time()
        if now - state["pruned"] >= prune_every:
            state["pruned"] = now
            feed.prune(now)
            db = conn()
            with db:
                db.execute("BEGIN IMMEDIATE")
                app_live._prune(db, now)
        taken = feed.take()
        for i, (sid, row, pend) in enumerate(taken):
            if row is None:
                continue  # pruned since
            try:
                db = conn()
                with db:
                    db.execute("BEGIN IMMEDIATE")
                    if pend["session"]:
                        db.execute(_INSERT_SESSION, row)
                    if pend["points"]:
                        db.executemany("INSERT OR IGNORE INTO live_points(session, t, lat, lon, spd, hr)"
                                       " VALUES (?, ?, ?, ?, ?, ?)",
                                       [(sid, t, *p) for t, p in pend["points"].items()])
                    if pend["messages"]:
                        db.executemany("INSERT OR IGNORE INTO live_messages(session, id, t, text, urgent, received)"
                                       " VALUES (?, ?, ?, ?, ?, ?)",
                                       [(sid, m.id, m.t, m.text, int(m.urgent), m.received)
                                        for m in pend["messages"].values()])
            except Exception:
                if i and written:
                    written()
                for s, _, p in taken[i:]:  # the rest goes again next tick
                    feed.untake(s, p)
                if state["db"] is not None:
                    state["db"].close()
                    state["db"] = None
                raise
        if taken and written:
            written()

    return observer


def nudge_observer(nudger):
    """The bot's post about a run. An escort posts nothing."""
    def observer(feed, edge):
        if edge.escort is None:
            nudger.nudge("live", feed.facts(edge))
    return observer


def went_observer(db_path):
    """The run event a recorded run adds (#71). Level-triggered, so a miss
    is found again on the next tick; run_events.went wants its own
    transaction, and the sync consumes the events table by id."""
    import run_events

    def observer(feed, edge):
        if edge.kind != WENT_DUE:
            return
        ses = feed.sessions.get(edge.sid)
        if ses is None or ses.went is not None:
            return
        db = run_events.connect(db_path)  # rare: once per run
        try:
            with db:
                db.execute("BEGIN IMMEDIATE")
                gone = run_events.went(db, ses.person, ses.spot, ses.started,
                                       datetime.fromtimestamp(ses.started, HST))
                db.execute("UPDATE live_sessions SET went = ? WHERE id = ?", (gone or 0, ses.id))
            feed.mark_went(ses, gone or 0)
        finally:
            db.close()

    return observer