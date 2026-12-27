#!/usr/bin/env python3
"""Fake iPhone sender for PocketPad.

Lets you test PocketPadReceiver on the Mac before the iOS app is running.
Wire format matches Packet.swift (32 bytes, little-endian).

Usage:
    python3 tools/fake_iphone.py --host 127.0.0.1 demo
    python3 tools/fake_iphone.py --host 192.168.1.20 ping
"""
import argparse
import socket
import struct
import sys
import time

MAGIC = b"PPAD"
VERSION = 1
T_POINTER, T_BUTTON, T_SCROLL, T_PING, T_PONG, T_GESTURE, T_CONFIG, T_AUTH, T_AUTH_ACK, T_STATE = (
    1, 2, 3, 4, 5, 6, 7, 8, 9, 10
)

GESTURES = {
    1: "Mission Control",
    2: "App Expose",
    3: "Previous space",
    4: "Next space",
    5: "Show Desktop",
    6: "Launchpad / Apps",
    7: "Look Up",
    8: "Pinch zoom (value = log scale delta)",
    9: "Rotate (value = radians delta)",
    10: "Page back",
    11: "Page forward",
    13: "Smart zoom",
}


def build(ptype, a=0.0, b=0.0, c=0.0, seq=0, t0=0, fingers=0, buttons=0):
    header = struct.pack("<4sBBBB", MAGIC, VERSION, ptype, fingers, buttons)
    body = struct.pack("<IQfff", seq & 0xFFFFFFFF, t0 & 0xFFFFFFFFFFFFFFFF, a, b, c)
    return header + body


def now_us():
    return time.monotonic_ns() // 1000


class Sender:
    def __init__(self, host, port):
        self.addr = (host, port)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.settimeout(1.0)
        self.seq = 0
        self.buttons = 0

    def send(self, ptype, **kwargs):
        self.seq += 1
        self.sock.sendto(build(ptype, seq=self.seq, **kwargs), self.addr)

    def pair(self, code, timeout=2.0):
        """Send the pairing code shown on the Mac and wait for the authAck."""
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.sock.sendto(build(T_AUTH, a=float(code), seq=self.seq + 1), self.addr)
            self.seq += 1
            try:
                data, _ = self.sock.recvfrom(1024)
            except socket.timeout:
                continue
            if len(data) >= 32 and data[:4] == MAGIC and data[5] == T_AUTH_ACK:
                accepted = struct.unpack_from("<f", data, 20)[0]
                return accepted != 0.0
        return None

    def pointer(self, dx, dy, fingers=1):
        self.send(T_POINTER, a=dx, b=dy, fingers=fingers, buttons=self.buttons)

    def button(self, button_id, down):
        bit = 1 << button_id
        self.buttons = (self.buttons | bit) if down else (self.buttons & ~bit & 0xFF)
        self.send(T_BUTTON, a=float(button_id), b=1.0 if down else 0.0, buttons=self.buttons)

    def click(self, button_id=0, hold=0.03):
        self.button(button_id, True)
        time.sleep(hold)
        self.button(button_id, False)

    def scroll(self, dx, dy, phase):
        self.send(T_SCROLL, a=dx, b=dy, c=float(phase), fingers=2)

    def gesture(self, code, value=0.0, phase=0.0, fingers=3):
        self.send(T_GESTURE, a=float(code), b=float(value), c=float(phase), fingers=fingers)

    def zoom(self, delta, steps=10, interval=0.016):
        """delta > 0 zooms in; total scale change is exp(delta * steps)."""
        for i in range(steps):
            phase = 1 if i == 0 else (3 if i == steps - 1 else 2)
            self.gesture(8, delta, phase, fingers=2)
            time.sleep(interval)

    def rotate(self, delta, steps=12, interval=0.016):
        """delta in radians per step, positive = clockwise."""
        for i in range(steps):
            phase = 1 if i == 0 else (3 if i == steps - 1 else 2)
            self.gesture(9, delta, phase, fingers=2)
            time.sleep(interval)

    def config(self, key, on):
        self.send(T_CONFIG, a=float(key), b=1.0 if on else 0.0)

    def ping(self, timeout=1.0):
        t0 = now_us()
        self.sock.sendto(build(T_PING, t0=t0), self.addr)
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                data, _ = self.sock.recvfrom(1024)
            except socket.timeout:
                break
            if len(data) >= 32 and data[:4] == MAGIC and data[5] == T_PONG:
                echoed = struct.unpack_from("<Q", data, 12)[0]
                if echoed == t0:
                    return (now_us() - t0) / 1000.0
        return None


def scenario_demo(s):
    print("move: 240 pt right, then 80 pt down")
    for _ in range(40):
        s.pointer(6.0, 0.0)
        time.sleep(0.008)
    for _ in range(20):
        s.pointer(0.0, 4.0)
        time.sleep(0.008)
    time.sleep(0.2)

    print("click: left")
    s.click(0)
    time.sleep(0.3)

    print("scroll: 30 steps, finger moving up (content should move up under natural scrolling)")
    s.scroll(0.0, 0.0, 1)
    for _ in range(30):
        s.scroll(0.0, -8.0, 2)
        time.sleep(0.016)
    s.scroll(0.0, 0.0, 3)
    time.sleep(0.4)

    print("click: right")
    s.click(1)
    time.sleep(0.2)


def scenario_ping(s):
    rtts = []
    for _ in range(5):
        rtt = s.ping()
        print("RTT:", "timeout" if rtt is None else f"{rtt:.2f} ms")
        if rtt is not None:
            rtts.append(rtt)
        time.sleep(0.2)
    if rtts:
        print(f"avg: {sum(rtts) / len(rtts):.2f} ms")


def scenario_gesture(s):
    for code, name in GESTURES.items():
        print(f"gesture: {code} ({name})")
        s.gesture(code)
        time.sleep(0.8)


def scenario_transform(s):
    print("zoom in (pinch open), 0.04 x 10 steps")
    s.zoom(0.04, steps=10)
    time.sleep(0.8)
    print("zoom out (pinch close), -0.04 x 10 steps")
    s.zoom(-0.04, steps=10)
    time.sleep(0.8)
    print("rotate clockwise, 0.1 rad x 12 steps")
    s.rotate(0.1, steps=12)
    time.sleep(0.8)


def scenario_config(s):
    print("natural scroll off, then on")
    s.config(1, False)
    time.sleep(0.3)
    s.config(1, True)
    time.sleep(0.3)
    print("momentum off, then on")
    s.config(2, False)
    time.sleep(0.3)
    s.config(2, True)


def scenario_stress(s, seconds=5.0, rate=120.0):
    print(f"pointer stress: {rate:.0f} Hz for {seconds:.0f}s")
    interval = 1.0 / rate
    end = time.monotonic() + seconds
    i = 0
    while time.monotonic() < end:
        dx = 6.0 if (i // 60) % 2 == 0 else -6.0
        s.pointer(dx, 0.0)
        i += 1
        time.sleep(interval)
    print("sent", i, "pointer packets")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=49200)
    parser.add_argument("scenario", nargs="?", default="demo",
                        choices=["demo", "ping", "stress", "click", "scroll", "move", "gesture", "transform", "config"])
    parser.add_argument("--seconds", type=float, default=5.0)
    parser.add_argument("--rate", type=float, default=120.0)
    parser.add_argument("--code", type=int, default=None,
                        help="6-digit pairing code shown in the Mac status panel")
    args = parser.parse_args()

    s = Sender(args.host, args.port)
    if args.code is not None:
        result = s.pair(args.code)
        if result is None:
            print("pairing: no reply from receiver")
            return 1
        if not result:
            print("pairing: wrong code")
            return 1
        print("pairing: ok")
    if args.scenario == "demo":
        scenario_demo(s)
    elif args.scenario == "ping":
        scenario_ping(s)
    elif args.scenario == "stress":
        scenario_stress(s, args.seconds, args.rate)
    elif args.scenario == "click":
        s.click(0)
    elif args.scenario == "scroll":
        s.scroll(0.0, 0.0, 1)
        for _ in range(20):
            s.scroll(0.0, -10.0, 2)
            time.sleep(0.016)
        s.scroll(0.0, 0.0, 3)
    elif args.scenario == "gesture":
        scenario_gesture(s)
    elif args.scenario == "transform":
        scenario_transform(s)
    elif args.scenario == "config":
        scenario_config(s)
    elif args.scenario == "move":
        for _ in range(30):
            s.pointer(5.0, 2.0)
            time.sleep(0.01)
    print("done")


if __name__ == "__main__":
    sys.exit(main())
