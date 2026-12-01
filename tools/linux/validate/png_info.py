#!/usr/bin/python3 -I
"""Reads a PNG without any library and prints facts that the checks use.

Usage:
  png_info.py size <file>                 prints "WIDTH HEIGHT"
  png_info.py xwd <xwd file> <png file>   converts an `xwd` screen dump
  png_info.py leftedge <file> Y X0 X1     prints the first X in X0..X1 on row Y
                                          whose pixel differs from the one at X0
  png_info.py run <file> Y X0 X1 INSIDE   the first pixel on row Y that differs from the
                                          one at X0, and the width of the border there
  png_info.py edge <file> X Y W H         prints the number of gray levels
                                          between the darkest and brightest
                                          pixel of the rows in the box: a
                                          sharp 1-pixel line has few
"""
import struct
import sys
import zlib


def read(path):
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit("not a PNG: %s" % path)
    pos, chunks = 8, []
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        chunks.append((kind, data[pos + 8:pos + 8 + length]))
        pos += 12 + length
    header = dict(chunks)[b"IHDR"]
    width, height, depth, color = struct.unpack(">IIBB", header[:10])
    return width, height, depth, color, b"".join(c for k, c in chunks if k == b"IDAT")


def pixels(path):
    width, height, depth, color, idat = read(path)
    channels = {0: 1, 2: 3, 4: 2, 6: 4}[color]
    raw = zlib.decompress(idat)
    stride = width * channels
    rows, previous = [], bytearray(stride)
    pos = 0
    for _ in range(height):
        kind = raw[pos]
        line = bytearray(raw[pos + 1:pos + 1 + stride])
        pos += 1 + stride
        for i in range(stride):
            a = line[i - channels] if i >= channels else 0
            b = previous[i]
            c = previous[i - channels] if i >= channels else 0
            if kind == 1:
                line[i] = (line[i] + a) & 255
            elif kind == 2:
                line[i] = (line[i] + b) & 255
            elif kind == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif kind == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        previous = line
    return width, height, channels, rows


def xwd_to_png(source, target):
    data = open(source, "rb").read()
    fields = struct.unpack(">25I", data[:100])
    header_size, width, height, bits_per_pixel = fields[0], fields[4], fields[5], fields[11]
    bytes_per_line, colors = fields[12], fields[19]
    byte_order = fields[7]
    step = bits_per_pixel // 8
    if step not in (3, 4):
        raise SystemExit("xwd: need 24 or 32 bits per pixel, got %d" % bits_per_pixel)
    start = header_size + colors * 12
    rows = []
    for y in range(height):
        line = data[start + y * bytes_per_line:start + y * bytes_per_line + width * step]
        out = bytearray(b"\0")
        for x in range(width):
            pixel = line[x * step:x * step + 3]
            b, g, r = pixel if byte_order == 0 else pixel[::-1]
            out += bytes((r, g, b))
        rows.append(bytes(out))
    raw = b"".join(rows)

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    open(target, "wb").write(png)


def main():
    command, path = sys.argv[1], sys.argv[2]
    if command == "xwd":
        xwd_to_png(path, sys.argv[3])
    elif command == "size":
        width, height, _, _, _ = read(path)
        print(width, height)
    elif command == "leftedge":
        y, x0, x1 = (int(v) for v in sys.argv[3:6])
        width, height, channels, rows = pixels(path)
        row = rows[y]
        base = row[x0 * channels:x0 * channels + 3]
        for x in range(x0, min(x1, width)):
            if any(abs(row[x * channels + i] - base[i]) > 8 for i in range(3)):
                print(x)
                break
        else:
            print(-1)
    elif command == "run":
        # the first pixel that differs from the background, and how many
        # pixels there are from it until the inside colour of the box begins
        # (taken 8 pixels in): the width of the border, anti-aliasing included
        y, x0, x1, inside = (int(v) for v in sys.argv[3:7])
        width, height, channels, rows = pixels(path)
        row = rows[y]

        def color(x):
            return row[x * channels:x * channels + 3]

        def differs(a, b):
            return any(abs(a[i] - b[i]) > 8 for i in range(3))

        base = color(x0)
        first = next((x for x in range(x0, min(x1, width)) if differs(color(x), base)), -1)
        if first < 0:
            print(-1, 0)
        else:
            core = color(first + inside)
            length = 0
            while first + length < width and differs(color(first + length), core):
                length += 1
            print(first, length)
    elif command == "edge":
        x, y, w, h = (int(v) for v in sys.argv[3:7])
        width, height, channels, rows = pixels(path)
        levels = set()
        for row in rows[y:y + h]:
            for col in range(x, min(x + w, width)):
                levels.add(row[col * channels + 1])
        print(len(levels))


main()
