"""Tests for api_nudge.py's MQTT: python3 -m unittest live/test_api_nudge.py

A broker that speaks just enough MQTT to check what a nudger puts on the
wire — QoS 1, a stable client id, and a publish that waits for its PUBACK.
It does not stand in for mosquitto: the persistent session's clean-session
bit is only provable against a real one."""

import json
import socket
import struct
import threading
import time
import unittest

import api_nudge as an


def _read(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("closed")
        buf += chunk
    return buf


def _next(sock):
    """(fixed header byte, body) of the next packet."""
    kind = _read(sock, 1)[0]
    n, shift = 0, 0
    while True:
        digit = _read(sock, 1)[0]
        n += (digit & 0x7F) << shift
        shift += 7
        if not digit & 0x80:
            return kind, _read(sock, n)


def client_id(body):
    """The client id from a CONNECT body: past "MQTT", the level, the flags
    and the keepalive, then its own length prefix."""
    n = struct.unpack(">H", body[:2])[0]
    rest = body[2 + n + 4:]
    m = struct.unpack(">H", rest[:2])[0]
    return rest[2:2 + m].decode()


class Broker:
    """A CONNACK, a PUBACK per QoS 1 publish, and a record of both. With
    ack=False it hangs up instead, which is what a broker that won't take
    the publish looks like from here."""

    def __init__(self, ack=True):
        self.ack = ack
        self.sock = socket.socket()
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen(4)
        self.port = self.sock.getsockname()[1]
        self.connects, self.publishes = [], []
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        while True:
            try:
                conn, _ = self.sock.accept()
            except OSError:
                return
            threading.Thread(target=self.serve, args=(conn,), daemon=True).start()

    def serve(self, conn):
        try:
            with conn:
                while True:
                    kind, body = _next(conn)
                    if kind >> 4 == 1:  # CONNECT
                        self.connects.append(body)
                        conn.sendall(b"\x20\x02\x00\x00")
                    elif kind >> 4 == 3:  # PUBLISH
                        n = struct.unpack(">H", body[:2])[0]
                        qos = kind & 0x06
                        pid = struct.unpack(">H", body[2 + n:2 + n + 2])[0] if qos else None
                        self.publishes.append({"topic": body[2:2 + n].decode(), "qos": qos >> 1,
                                               "pid": pid,
                                               "body": json.loads(body[2 + n + (2 if qos else 0):])})
                        if not self.ack:
                            return  # hang up rather than acknowledge
                        if pid:
                            conn.sendall(b"\x40\x02" + struct.pack(">H", pid))
                    elif kind >> 4 == 14:  # DISCONNECT
                        return
        except (OSError, ConnectionError):
            pass

    def await_(self, count, timeout=5):
        for _ in range(timeout * 100):
            if len(self.publishes) >= count:
                return True
            time.sleep(0.01)
        return False

    def close(self):
        self.sock.close()


class NudgeTest(unittest.TestCase):
    def nudger(self, broker):
        return an.Nudger("127.0.0.1", broker.port, log=lambda m: None)

    def test_a_publish_is_qos_1_with_the_facts(self):
        b = Broker()
        try:
            self.nudger(b).publish([("live", {"event": "started", "rider": "dustin", "spot": "maliko"})])
            self.assertTrue(b.await_(1), "nothing was published")
            (p,) = b.publishes
            self.assertEqual((p["qos"], p["topic"]), (1, "dwp/api/live"))
            self.assertEqual((p["body"]["event"], p["body"]["rider"]), ("started", "dustin"))
            self.assertTrue(0 < p["pid"] <= 0xFFFF)  # the identifier is never 0
            self.assertIn("t", p["body"])
        finally:
            b.close()

    def test_the_client_id_is_stable(self):
        b = Broker()
        try:
            for _ in range(2):  # two connections, one id
                self.nudger(b).publish([("live", None)])
            self.assertTrue(b.await_(2))
            self.assertEqual({client_id(c) for c in b.connects}, {"dwp-api"})
        finally:
            b.close()

    def test_a_broker_that_won_t_acknowledge_is_a_failure(self):
        b = Broker(ack=False)
        try:
            with self.assertRaises(OSError):
                self.nudger(b).publish([("live", None)])
        finally:
            b.close()

    def test_a_batch_goes_out_on_one_connection_in_order(self):
        b = Broker()
        try:
            self.nudger(b).publish([("live", {"event": "started", "session": "A"}),
                                    ("live", {"event": "ended", "session": "B"}),
                                    ("people", None)])
            self.assertTrue(b.await_(3))
            self.assertEqual([p["topic"] for p in b.publishes],
                             ["dwp/api/live", "dwp/api/live", "dwp/api/people"])
            self.assertEqual([p["body"].get("session") for p in b.publishes[:2]], ["A", "B"])
            self.assertEqual(len(b.connects), 1)
            self.assertNotEqual(b.publishes[0]["pid"], b.publishes[1]["pid"])
        finally:
            b.close()

    def test_two_runs_in_one_drain_are_both_published(self):
        """The payload is the news now, so nothing may be coalesced away."""
        b = Broker()
        n = self.nudger(b)
        try:
            n.nudge("live", {"event": "started", "session": "A"})
            n.nudge("live", {"event": "started", "session": "B"})
            self.assertTrue(b.await_(2))
            self.assertEqual(sorted(p["body"].get("session") for p in b.publishes), ["A", "B"])
        finally:
            b.close()


if __name__ == "__main__":
    unittest.main()