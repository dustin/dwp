"""dwp-api's nudges over MQTT: when something the bot acts on changes,
publish dwp/api/<kind> (QoS 1) on the local broker, and bee1's bridge
carries it home to the bot (bot/matrix-bot), which then acts on it. Kinds:

    uploads  a phone or watch GPX came in (POST /v1/uploads)
    exports  an app asked for a data export (POST /v1/exports)
    people   a device claimed a name, or the bot changed one (/v1/people)
    live     a live session began, ended or carried a message
             (POST /v1/live), with the run's facts

QoS 1, so the broker acknowledges each publish and a failure is known rather
than assumed not to have landed. The client id is stable, which is what lets
the broker keep a session for us at all.

Publishing happens on its own thread, so a broker that's down never slows a
request: nudges for it are dropped. A nudge is a hint that something
changed, not the record of it — the bot still asks dwp-api for what it needs,
and the endpoints that answer are unchanged.
"""

import json
import queue
import socket
import struct
import threading
import time

TOPIC = "dwp/api/"
KINDS = ("uploads", "exports", "people", "live")
CLIENT = "dwp-api"  # stable: a session the broker can keep for us
KEEPALIVE = 60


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
            raise OSError("broker closed the connection")
        buf += chunk
    return buf


def connect_flags(clean=True):
    """MQTT 3.1.1 Connect Flags. Clean session is bit 6; with it clear the
    broker keeps a session for the client id, which is what queues for a
    subscriber that is away."""
    return 0x40 if clean else 0x00


class Nudger:
    """nudge(kind, facts) queues one; a thread publishes them, several
    waiting nudges of a kind going out as the latest."""

    def __init__(self, host, port=1883, log=print, client=CLIENT):
        self.host, self.port, self.log, self.client = host, port, log, client
        self.q = queue.Queue()
        threading.Thread(target=self.run, name="nudge", daemon=True).start()

    def nudge(self, kind, facts=None):
        self.q.put((kind, facts))

    def run(self):
        failed = 0.0
        while True:
            latest = {}
            kind, facts = self.q.get()
            latest[kind] = facts
            while not self.q.empty():
                kind, facts = self.q.get()
                latest[kind] = facts
            try:
                self.publish(latest)
                failed = 0.0
            except OSError as e:
                if time.time() - failed > 300:  # say so once in a while, not per nudge
                    self.log(f"nudge {', '.join(sorted(latest))} to {self.host}:{self.port} failed: {e}")
                    failed = time.time()

    def publish(self, latest):
        """One connection, each kind at QoS 1, each acknowledged before the
        next: a PUBACK is what makes the nudge worth sending."""
        pid = 0
        with socket.create_connection((self.host, self.port), timeout=5) as s:
            s.sendall(_packet(0x10, _str("MQTT") + bytes([4, connect_flags()])
                              + struct.pack(">H", KEEPALIVE) + _str(self.client)))
            if s.recv(4)[:1] != b"\x20":
                raise OSError("no CONNACK")
            for kind in sorted(latest):
                pid = pid % 0xFFFF + 1  # the packet identifier is never 0
                body = json.dumps({"t": round(time.time(), 3), **(latest[kind] or {})}).encode()
                s.sendall(_packet(0x32, _str(TOPIC + kind) + struct.pack(">H", pid) + body))
                ack = _read(s, 4)
                if ack[0] >> 4 != 4 or struct.unpack(">H", ack[2:4])[0] != pid:
                    raise OSError(f"no PUBACK for {kind}")
            s.sendall(b"\xe0\0")  # DISCONNECT


class Off:
    def nudge(self, kind, facts=None):
        pass