#!/usr/bin/env python3
"""Diptych desktop host for Linux (X11) and Windows. Experimental.

Captures a screen region with FFmpeg, encodes low-latency H.264 and sends it to
the Diptych Android app. Protocol: TCP, 4-byte big-endian length + one Annex B
access unit per frame.

A second (extended) screen needs a virtual monitor provided by the OS; this
script captures whatever region you point it at.
"""
import argparse
import hashlib
import hmac
import os
import re
import socket
import struct
import subprocess
import sys

START = b"\x00\x00\x01"
AUD, SEI = 9, 6
CODE = re.compile(b"\x00\x00\x01")


def capture_args(args):
    width, height = args.size.split("x")
    if args.test:
        return ["-re", "-f", "lavfi", "-i", f"testsrc2=size={args.size}:rate={args.fps}"]
    x, y = args.offset.split(",")
    if sys.platform.startswith("win"):
        return ["-f", "gdigrab", "-framerate", str(args.fps), "-offset_x", x,
                "-offset_y", y, "-video_size", f"{width}x{height}", "-i", "desktop"]
    return ["-f", "x11grab", "-framerate", str(args.fps), "-video_size",
            f"{width}x{height}", "-i", f"{args.display}+{x},{y}"]


def ffmpeg_command(args):
    return ["ffmpeg", "-loglevel", "error", "-fflags", "nobuffer", *capture_args(args),
            "-an", "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
            "-profile:v", "baseline", "-pix_fmt", "yuv420p", "-g", str(args.fps * 2),
            "-b:v", args.bitrate, "-maxrate", args.bitrate, "-bufsize", "1M",
            "-x264-params", "aud=1:repeat-headers=1",
            "-f", "h264", "-flush_packets", "1", "pipe:1"]


def access_units(stream):
    """Split an Annex B stream on access unit delimiters."""
    buf = bytearray()
    unit = []
    while True:
        chunk = stream.read1(65536)
        if not chunk:
            return
        buf += chunk
        marks = [m.start() for m in CODE.finditer(buf)]
        if len(marks) < 2:
            continue
        for begin, end in zip(marks, marks[1:]):
            nal = bytes(buf[begin + 3:end]).rstrip(b"\x00")
            kind = nal[0] & 0x1F
            if kind == AUD:
                if unit:
                    yield b"".join(unit)
                    unit = []
            elif kind != SEI:
                unit.append(b"\x00" + START + nal)
        del buf[:marks[-1]]


def authenticate(sock, pin):
    """Wi-Fi only: prove we know the tablet's PIN and check that it does too."""
    def proof(text):
        return hmac.new(pin.encode(), text.encode(), hashlib.sha256).hexdigest()

    lines = sock.makefile("rb")
    tag, theirs = lines.readline().decode().split()
    ours = os.urandom(16).hex()
    body = b"H" + ours.encode() + proof("mac" + theirs + ours).encode()
    sock.sendall(struct.pack(">I", len(body)) + body)
    reply = lines.readline().decode().split()
    if tag != "A" or reply != ["K", proof("tab" + ours + theirs)]:
        sys.exit("Wrong PIN")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("host", help="tablet IP, or 'usb' to use adb forward")
    parser.add_argument("--pin", help="PIN shown on the tablet (Wi-Fi only)")
    parser.add_argument("--size", default="1920x1200")
    parser.add_argument("--offset", default="0,0", help="top-left corner of the region, X,Y")
    parser.add_argument("--display", default=":0.0", help="X11 display (Linux)")
    parser.add_argument("--fps", type=int, default=60)
    parser.add_argument("--bitrate", default="12M")
    parser.add_argument("--port", type=int, default=9000)
    parser.add_argument("--test", action="store_true", help="send a test pattern")
    args = parser.parse_args()

    host = args.host
    wired = host == "usb"
    if not wired and not args.pin:
        parser.error("--pin is required over Wi-Fi")
    if host == "usb":
        forward = f"tcp:{args.port}"
        subprocess.run(["adb", "forward", forward, forward], check=True)
        subprocess.run(["adb", "shell", "am", "start", "-n",
                        "app.diptych.android/.MainActivity", "--es", "mode", "usb"], check=True)
        host = "127.0.0.1"

    with socket.create_connection((host, args.port), timeout=10) as sock:
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        if not wired:
            authenticate(sock, args.pin)
        proc = subprocess.Popen(ffmpeg_command(args), stdout=subprocess.PIPE)
        print(f"Streaming to {host}:{args.port}. Press Ctrl+C to stop.")
        try:
            for frame in access_units(proc.stdout):
                sock.sendall(struct.pack(">I", len(frame)) + frame)
        except KeyboardInterrupt:
            pass
        finally:
            proc.kill()


if __name__ == "__main__":
    main()
