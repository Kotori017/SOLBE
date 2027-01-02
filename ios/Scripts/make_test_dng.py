#!/usr/bin/env python3
"""Writes a 24-megapixel Bayer DNG with a generated picture, for speed tests: make_test_dng.py <file>"""
import struct
import sys
from array import array

W, H = 6000, 4000
rows = []
for band in range(40):  # 40 different pairs of rows are enough detail for a test
    pair = []
    for y in range(2):
        gains = (0.5, 1.0) if y == 0 else (1.0, 0.6)
        pair.append(array("H", (
            int(600 + gains[x & 1] * (3000 + 9000 * (x / W) * (1 - band / 50)
                                      + (4000 if (x // 300 + band // 5) % 3 == 0 else 0)
                                      + (x * 7919 + band * 104729) % 400))
            for x in range(W))))
    if sys.byteorder == "big":
        for row in pair:
            row.byteswap()
    rows.append(pair[0].tobytes() + pair[1].tobytes())

entries = []
def tag(number, kind, count, data):
    entries.append((number, kind, count, data))
short = lambda *v: struct.pack("<%dH" % len(v), *v)
long_ = lambda *v: struct.pack("<%dI" % len(v), *v)
def text(number, value):
    data = value.encode() + b"\0"
    tag(number, 2, len(data), data)

tag(254, 4, 1, long_(0))
tag(256, 4, 1, long_(W))
tag(257, 4, 1, long_(H))
tag(258, 3, 1, short(16))
tag(259, 3, 1, short(1))
tag(262, 3, 1, short(32803))
text(271, "SOLBE")
text(272, "Speed Test")
tag(273, 4, 1, None)
tag(274, 3, 1, short(1))
tag(277, 3, 1, short(1))
tag(278, 4, 1, long_(H))
tag(279, 4, 1, long_(W * H * 2))
tag(284, 3, 1, short(1))
tag(33421, 3, 2, short(2, 2))
tag(33422, 1, 4, bytes((0, 1, 1, 2)))
tag(50706, 1, 4, bytes((1, 4, 0, 0)))
tag(50707, 1, 4, bytes((1, 1, 0, 0)))
text(50708, "SOLBE Speed Test")
tag(50714, 4, 1, long_(512))
tag(50717, 4, 1, long_(16383))
matrix = (0.9, -0.3, -0.1, -0.5, 1.3, 0.2, -0.1, 0.2, 0.6)
tag(50721, 10, 9, b"".join(struct.pack("<ii", round(v * 10000), 10000) for v in matrix))
tag(50728, 5, 3, b"".join(struct.pack("<II", round(v * 10000), 10000) for v in (0.5, 1.0, 0.6)))
tag(50778, 3, 1, short(21))
entries.sort()

extra_at = 8 + 2 + 12 * len(entries) + 4
extra, directory = b"", b""
size = sum(len(d) + len(d) % 2 for _, _, _, d in entries if d is not None and len(d) > 4)
for number, kind, count, data in entries:
    if data is None:
        data = long_(extra_at + size)
    if len(data) > 4:
        value = long_(extra_at + len(extra))
        extra += data + b"\0" * (len(data) % 2)
    else:
        value = data.ljust(4, b"\0")
    directory += struct.pack("<HHI", number, kind, count) + value
with open(sys.argv[1], "wb") as out:
    out.write(b"II*\0" + long_(8) + short(len(entries)) + directory + long_(0) + extra)
    for y in range(H // 2):
        out.write(rows[y * 40 // (H // 2)])
