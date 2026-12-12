"""A durable MQTT 3.1.1 link between dwp-api and the bot (API.md, MQTT):
QoS 1 both ways, nothing lost while either side, or the broker
is down. Standard library only, like the rest of dwp's Python.

Sending: publish() puts the message in an outbox table in a SQLite file
first, and a row leaves the outbox only on the broker's PUBACK. Rows are
sent in order, resent after a reconnect, and the outbox outlives
restarts.

Receiving: the link connects with a stable client id and clean session
off, and subscribes at QoS 1, so the broker queues messages while we're
away. Each message is handed to on_message(topic, body) on the link's
thread, and acknowledged only once it returns: if the process dies first,
the broker sends it again. Receivers must take a message they've seen
before as done (every message carries an id for that).

A persistent session only holds what came after its first subscribe, so
on_connect(), if given, runs on every (re)connect, once subscribed: the
bot uses it to ask dwp-api for everything still open (hello).

    link = Link("localhost", 1883, "dwp-api", "/var/lib/dwp/events.sqlite",
                subscribe=["dwp/bot/+"], on_message=handle).start()
    link.publish("dwp/api/upload", {"id": ..., ...})
"""

import json
import socket
import sqlite3
import struct
import threading
import time

KEEPALIVE = 60
OUTBOX = """
CREATE TABLE IF NOT EXISTS mqtt_outbox(  -- messages not yet acknowledged by the broker (mqtt_link.py)
  id INTEGER PRIMARY KEY,
  topic TEXT NOT NULL,
  body BLOB NOT NULL,
  created REAL NOT NULL
);
"""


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


class Link:
    def __init__(self, host, port, client, outbox_path, subscribe=(), on_message=None, log=print,
                 on_connect=None):
        self.host, self.port, self.client = host, port, client
        self.path, self.topics, self.on_message, self.log = outbox_path, list(subscribe), on_message, log
        self.on_connect = on_connect
        self.wake = threading.Event()   # a new row in the outbox
        self.connected = threading.Event()
        self.stopping = threading.Event()
        self.sock = None
        db = self._db()
        db.executescript(OUTBOX)
        db.close()

    def _db(self):
        db = sqlite3.connect(self.path, timeout=10, isolation_level=None)
        db.execute("PRAGMA journal_mode=WAL")
        return db

    def start(self):
        self.thread = threading.Thread(target=self.run, name=f"mqtt-{self.client}", daemon=True)
        self.thread.start()
        return self

    def stop(self):
        """Drop the connection and stop (the broker keeps the session)."""
        self.stopping.set()
        if self.sock:
            try:
                self.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        self.thread.join(10)

    # -- sending

    def publish(self, topic, obj, db=None):
        """Queue obj (JSON) for topic. With db, in that connection (so in its
        transaction, if one is open); the row goes once the broker has it."""
        own = db is None
        db = db or self._db()
        try:
            db.execute("INSERT INTO mqtt_outbox(topic, body, created) VALUES (?, ?, ?)",
                       (topic, json.dumps(obj).encode(), time.time()))
        finally:
            if own:
                db.close()
        self.wake.set()

    def pending(self):
        db = self._db()
        try:
            return db.execute("SELECT count(*) FROM mqtt_outbox").fetchone()[0]
        finally:
            db.close()

    # -- the connection

    def run(self):
        backoff = 1
        while not self.stopping.is_set():
            began = time.time()
            try:
                self.session()
            except (OSError, ConnectionError, ValueError) as e:
                if self.stopping.is_set():
                    break
                if time.time() - began > 60:
                    backoff = 1  # it was working: retry soon
                self.log(f"mqtt {self.client} {self.host}:{self.port}: {e}; retrying in {backoff}s")
            self.connected.clear()
            self.stopping.wait(backoff)
            backoff = min(backoff * 2, 60)

    def session(self):
        s = self.sock = socket.create_connection((self.host, self.port), timeout=10)
        lock = threading.Lock()  # one writer at a time: the sender and the reader's acks
        inflight = {}  # packet id -> outbox row id
        dead = threading.Event()

        def send(data):
            with lock:
                s.sendall(data)

        try:
            send(_packet(0x10, _str("MQTT") + bytes([4, 0x00])  # clean session off: the broker keeps ours
                         + struct.pack(">H", KEEPALIVE) + _str(self.client)))
            kind, body = _next(s)
            if kind >> 4 != 2 or body[1] != 0:
                raise ConnectionError(f"connect refused ({body[1:2].hex()})")
            if self.topics:
                send(_packet(0x82, struct.pack(">H", 1) + b"".join(_str(t) + b"\1" for t in self.topics)))
            if self.on_connect:
                self.on_connect()  # after the subscribe: answers to it reach us
            self.connected.set()
            sender = threading.Thread(target=self.sender, args=(send, inflight, dead), daemon=True)
            sender.start()
            s.settimeout(KEEPALIVE / 2)
            heard = time.time()
            while True:
                try:
                    kind, body = _next(s)
                    heard = time.time()
                except socket.timeout:
                    if time.time() - heard > 2 * KEEPALIVE:
                        raise ConnectionError("broker stopped answering")
                    send(b"\xc0\0")  # PINGREQ
                    continue
                t = kind >> 4
                if t == 3:  # PUBLISH
                    n = struct.unpack(">H", body[:2])[0]
                    topic = body[2:2 + n].decode()
                    qos = (kind >> 1) & 3
                    pid = struct.unpack(">H", body[2 + n:4 + n])[0] if qos else 0
                    payload = body[2 + n + (2 if qos else 0):]
                    self.deliver(topic, payload)
                    if pid:  # only once handled: a crash before this means it comes again
                        send(_packet(0x40, struct.pack(">H", pid)))
                elif t == 4:  # PUBACK for one of ours
                    pid = struct.unpack(">H", body[:2])[0]
                    row = inflight.pop(pid, None)
                    if row is not None:
                        db = self._db()
                        try:
                            db.execute("DELETE FROM mqtt_outbox WHERE id = ?", (row,))
                        finally:
                            db.close()
                        self.wake.set()
        finally:
            dead.set()
            self.wake.set()
            s.close()

    def deliver(self, topic, payload):
        if not self.on_message:
            return
        try:
            obj = json.loads(payload)
        except ValueError:
            self.log(f"mqtt {self.client}: {topic}: not JSON, dropped")
            return
        try:
            self.on_message(topic, obj)
        except Exception as e:  # a message that can't be handled mustn't block the rest
            self.log(f"mqtt {self.client}: {topic} {obj.get('id') if isinstance(obj, dict) else ''}: {e!r}")

    def sender(self, send, inflight, dead):
        """Send outbox rows in order, at most WINDOW unacknowledged; after a
        reconnect, everything still in the outbox goes again."""
        sent, pid = set(), 0
        while not dead.is_set():
            self.wake.clear()
            db = self._db()
            try:
                rows = db.execute("SELECT id, topic, body FROM mqtt_outbox ORDER BY id LIMIT 100").fetchall()
            finally:
                db.close()
            for row, topic, body in rows:
                if row in sent or len(inflight) >= WINDOW:
                    continue
                pid = pid % 0xFFFF + 1
                inflight[pid] = row
                sent.add(row)
                send(_packet(0x32, _str(topic) + struct.pack(">H", pid) + body))
            sent &= set(inflight.values())
            self.wake.wait(5)


WINDOW = 20  # messages in flight at once
