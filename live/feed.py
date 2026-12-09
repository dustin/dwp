"""feed.py: the live feed in memory, with the request path reduced to
applying a batch and telling the observers. Sketch — nothing imports this.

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
              persist   write what's pending to SQLite
              went      the run event a recorded run adds (run_events.went)
              push      hand notifications to app_push's own thread
              nudge     the MQTT nudges for the bot (api_nudge)

Went, quiet and pruned are level-triggered: they are conditions of the
state, so an observer that misses one finds it again on the next tick,
including after a restart. Started, ended, message and destination are
edges: they happened, and a missed one is missed. That difference is why
went belongs to an observer and not to a request — the request path
shouldn't have to know that a ten-minute run at a spot counts as went.

Reads never leave here either: snapshot(), escorts(), eta() and near() are
the same shapes app_live computes from SQLite, from these structures.

An ack now means "in memory", not "on disk" — dwp-api's docstring says
otherwise, and the apps drop from their outbox on the ack.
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

# Edges. The first four are moments; WENT_DUE and QUIET are conditions of
# the state, re-found each tick; PERSIST is the tick itself.
STARTED, ENDED, MESSAGE, DESTINATION = "started", "ended", "message", "destination"
WENT_DUE, QUIET, PERSIST = "went-due", "quiet", "persist"


class Tick:
    """What the observers see on a tick with no session attached: the turn
    of the loop, where the level conditions and the write get their chance."""
    kind, sid, rider, person, spot, t, message = PERSIST, None, None, None, None, None, None


class Edge:
    """Something that became true, for the observers. rider and spot are
    carried so an observer needn't go back to the feed for them."""
    __slots__ = ("kind", "sid", "rider", "person", "spot", "t", "message")

    def __init__(self, kind, ses, t=None, message=None):
        self.kind, self.sid, self.t, self.message = kind, ses.id, t if t is not None else time.time(), message
        self.rider, self.person, self.spot = ses.rider, ses.person, ses.spot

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
        self.messages = {}      # sid -> {mid: Message}
        self.person_rider = {}  # person -> rider, from the people table
        self.pending = {}       # sid -> what a session has taken but not written
        self.now = now

    # -- boot ----------------------------------------------------------

    def load(self, db, now=None):
        """Rebuild from SQLite. Only the window either endpoint can serve
        from: sessions heard from within HELP_SHOWN, or carrying an urgent
        message in it. The rest of the log stays in the database."""
        now = now if now is not None else time.time()
        edge = now - max(FINISH_SHOWN, HELP_SHOWN)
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
                self.messages[ses.id] = {m["id"]: Message(m["id"], m["t"], m["text"], m["urgent"], m["received"])
                                         for m in db.execute("SELECT * FROM live_messages WHERE session = ?"
                                                              " AND received >= ?", (ses.id, edge))}
                # Anything taken but not written when we last went down.
                self.pending[ses.id] = {"points": {}, "messages": {}, "session": True}
            for p in db.execute("SELECT person, rider FROM people WHERE rider IS NOT NULL"):
                self.person_rider[p["person"]] = p["rider"]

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

    def apply(self, batch, rider, now=None):
        """Apply a parsed batch and return (session, the edges it made).
        Mirrors app_live.accept's refusals and dedup. Nothing here acts on
        the edges: the observers do, on their own thread."""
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
            if not ses:
                ses = Session()
                for k in Session.__slots__:
                    setattr(ses, k, None)
                ses.id, ses.person, ses.rider = sid, person, rider
                ses.spot, ses.started = batch.spot, batch.started
                self.sessions[sid] = ses
                self.points[sid] = {}
                self.messages[sid] = {}
                edges.append(Edge(STARTED, ses, now))
            if escorting:
                icon, label, who = batch.escort
                ses.escort, ses.escort_label, ses.escort_for = icon, label, who
            pts = self.points[sid]
            added = [r for r in batch.rows if r[0] not in pts]  # INSERT OR IGNORE
            for r in added:
                pts[r[0]] = r[1:]
            store = self.messages[sid]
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
            return ses, edges

    # -- conditions of the state, re-checked each tick ------------------

    def due(self, now=None):
        """Sessions an observer should look at: one whose run has gone on
        long enough to count as went, and one that has gone quiet. Both are
        conditions of the state, so calling this again finds them again."""
        now = now if now is not None else time.time()
        with self.lock:
            out = []
            for ses in self.sessions.values():
                if ses.escort is not None:
                    continue
                if ses.went is None and ses.spot and (ses.last or 0) - ses.started >= WENT_AFTER:
                    out.append(Edge(WENT_DUE, ses, now))
                if ses.ended is None and ses.last is not None and now - ses.last >= ACTIVE:
                    out.append(Edge(QUIET, ses, now))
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
                self.messages.pop(sid, None)
                self.pending.pop(sid, None)

    # -- the read path --------------------------------------------------

    def snapshot(self, riders=None, after=0.0, now=None):
        """GET /v1/live and the `near` half of a batch, from memory."""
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
                out.append(self._row(ses, after, now))
            return {"now": now, "riders": out, "escorts": self.escorts(after, now)}

    def _urgent_since(self, sid, edge):
        return any(m.urgent and m.received >= edge for m in self.messages.get(sid, {}).values())

    def _row(self, ses, after, now):
        pts = [[t, *self.points[ses.id][t]] for t in sorted(self.points[ses.id]) if t > after]
        if not after and len(pts) > TRAIL:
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
        store = self.messages.get(sid)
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

    # -- what a session has taken but not written -----------------------

    def dirty(self):
        with self.lock:
            return list(self.pending.items())

    def written(self, sid, pend):
        """Called by the persistence observer once the rows are in."""
        with self.lock:
            pend["points"].clear()
            pend["messages"].clear()
            pend["session"] = False
            if not any(pend.values()):
                self.pending.pop(sid, None)




class Effects:
    """The observers, on one thread. Requests post edges and move on; this
    drains them, and re-checks the level conditions each tick so an observer
    that was down finds its work again."""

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
        observer is behind, and the level conditions will find the work
        again on the next tick."""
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
            for e in self.feed.due():  # level: re-found every tick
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


def persist(db_path):
    """An observer that writes what's pending, on the POSTs that made it.
    Idempotent on the same primary keys the request path deduped on, so a
    failure can be retried in full. Bound to the log at construction."""
    import run_events

    def observer(feed, edge):
        if edge.kind != PERSIST:
            return
        db = run_events.connect(db_path)
        try:
            for sid, pend in feed.dirty():
                ses = feed.sessions.get(sid)
                if ses is None:
                    feed.pending.pop(sid, None)
                    continue
                with db:
                    db.execute("BEGIN IMMEDIATE")
                    if pend["session"]:
                        db.execute(_INSERT_SESSION, tuple(getattr(ses, k) for k in SESSION_COLUMNS))
                    if pend["points"]:
                        db.executemany("INSERT OR IGNORE INTO live_points(session, t, lat, lon, spd, hr)"
                                       " VALUES (?, ?, ?, ?, ?, ?)",
                                       [(sid, t, *row) for t, row in pend["points"].items()])
                    if pend["messages"]:
                        db.executemany("INSERT OR IGNORE INTO live_messages(session, id, t, text, urgent, received)"
                                       " VALUES (?, ?, ?, ?, ?, ?)",
                                       [(sid, m.id, m.t, m.text, int(m.urgent), m.received)
                                        for m in pend["messages"].values()])
                feed.written(sid, pend)
        finally:
            db.close()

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
        db = run_events.connect(db_path)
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