"""dwp-api's nudges over MQTT: when something the bot acts on changes, publish
dwp/api/<kind> (QoS 0, not retained) on the local broker, and bee1's bridge
carries it home to the bot (bot/matrix-bot), which then asks dwp-api what's
new instead of polling it. Kinds:

    uploads  a phone or watch GPX came in (POST /v1/uploads)
    exports  an app asked for a data export (POST /v1/exports)
    people   a device claimed a name, or the bot changed one (/v1/people)
    live     a live session started or ended, or a rider sent a quick
             message (POST /v1/live)

The payload is {"t": epoch seconds}; the topic says it all. Publishing
happens on its own thread, so a broker that's down never slows a request:
nudges for it are dropped, and the bot catches up whenever its own
connection comes back.
"""

import json
import queue
import socket
import struct
import threading
import time

TOPIC = "dwp/api/"
KINDS = ("uploads", "exports", "people", "live")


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


class Nudger:
    """nudge(kind) queues one; a thread publishes them, several waiting
    nudges of a kind going out as one."""

    def __init__(self, host, port=1883, log=print):
        self.host, self.port, self.log = host, port, log
        self.q = queue.Queue()
        threading.Thread(target=self.run, name="nudge", daemon=True).start()

    def nudge(self, kind):
        self.q.put(kind)

    def run(self):
        failed = 0.0
        while True:
            kinds = {self.q.get()}
            while not self.q.empty():
                kinds.add(self.q.get())
            try:
                self.publish(sorted(kinds))
                failed = 0.0
            except OSError as e:
                if time.time() - failed > 300:  # say so once in a while, not per nudge
                    self.log(f"nudge {', '.join(sorted(kinds))} to {self.host}:{self.port} failed: {e}")
                    failed = time.time()

    def publish(self, kinds):
        payload = json.dumps({"t": round(time.time(), 3)}).encode()
        with socket.create_connection((self.host, self.port), timeout=5) as s:
            s.sendall(_packet(0x10, _str("MQTT") + bytes([4, 0x02]) + struct.pack(">H", 60)
                              + _str(f"dwp-api-{time.time_ns()}")))
            if s.recv(4)[:1] != b"\x20":
                raise OSError("no CONNACK")
            for kind in kinds:
                s.sendall(_packet(0x30, _str(TOPIC + kind) + payload))
            s.sendall(b"\xe0\0")  # DISCONNECT


class Off:
    def nudge(self, kind):
        pass
