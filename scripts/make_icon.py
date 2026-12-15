#!/usr/bin/env python3
"""Erzeugt ein 1024x1024 App-Icon (PNG) ohne Abhängigkeiten."""
import struct, sys, zlib
N = 1024
def px(x, y):
    c = (N - 1) / 2; d = ((x - c) ** 2 + (y - c) ** 2) ** .5
    # abgerundetes Quadrat (macOS-Stil)
    r = N * 0.22; m = N * 0.06
    ax = max(abs(x - c) - (c - m - r), 0); ay = max(abs(y - c) - (c - m - r), 0)
    if (ax * ax + ay * ay) ** .5 > r: return (0, 0, 0, 0)
    if abs(d - N * 0.27) < N * 0.05 or d < N * 0.075: return (255, 255, 255, 255)
    t = y / N
    return (int(79 - 25 * t), int(70 - 20 * t), int(229 - 30 * t), 255)
raw = b"".join(b"\x00" + b"".join(bytes(px(x, y)) for x in range(N)) for y in range(N))
def chunk(t, d):
    x = struct.pack(">I", len(d)) + t + d
    return x + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", N, N, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))
