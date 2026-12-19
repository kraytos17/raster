#!/usr/bin/env python3
"""Decode raster-odin terminal-presenter ANSI output to a PNG.

Parses true-color half-block cells (ESC[38;2;R;G;Bm foreground = top pixel,
ESC[48;2;R;G;Bm background = bottom pixel, U+2580) and writes a nearest-
neighbor scaled PNG. Usage: ansi_to_png.py INPUT.ansi OUTPUT.png [SCALE]
"""

import re
import struct
import sys
import zlib

ESC_RE = re.compile(r"\x1b\[([0-9;?]*)([A-Za-z])")


def parse(text):
    cells = {}  # (row, col) -> (top_rgb, bot_rgb)
    fg = (0, 0, 0)
    bg = (0, 0, 0)
    row = col = 0
    max_row = max_col = 0
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == "\x1b":
            m = ESC_RE.match(text, i)
            if not m:
                i += 1
                continue
            params, final = m.group(1), m.group(2)
            if final == "m" and params.startswith("38;2;"):
                parts = params.split(";")
                fg = (int(parts[2]), int(parts[3]), int(parts[4]))
            elif final == "m" and params.startswith("48;2;"):
                parts = params.split(";")
                bg = (int(parts[2]), int(parts[3]), int(parts[4]))
            elif final == "m" and params in ("0", ""):
                pass
            elif final == "H":
                parts = params.split(";")
                if len(parts) == 2 and parts[0].isdigit() and parts[1].isdigit():
                    row = int(parts[0]) - 1
                    col = int(parts[1]) - 1
                else:
                    row = col = 0
            i = m.end()
            continue
        if ch == "\r":
            col = 0
            i += 1
            continue
        if ch == "\n":
            row += 1
            col = 0
            i += 1
            continue
        if ch == "▀":
            cells[(row, col)] = (fg, bg)
            max_row = max(max_row, row)
            max_col = max(max_col, col)
            col += 1
            i += 1
            continue
        i += 1
    return cells, max_row + 1, max_col + 1


def write_png(path, rows_px, width, height):
    def chunk(tag, data):
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    raw = b"".join(b"\x00" + row for row in rows_px)
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def main():
    if len(sys.argv) < 3:
        raise SystemExit("usage: ansi_to_png.py INPUT.ansi OUTPUT.png [SCALE]")
    scale = int(sys.argv[3]) if len(sys.argv) > 3 else 6
    text = open(sys.argv[1], "rb").read().decode("utf-8", "replace")
    cells, rows, cols = parse(text)
    width, height = cols * scale, rows * 2 * scale
    pixels = [[(0, 0, 0)] * width for _ in range(height)]
    for (r, c), (top, bot) in cells.items():
        for dy in range(2 * scale):
            color = top if dy < scale else bot
            y = r * 2 * scale + dy
            for dx in range(scale):
                pixels[y][c * scale + dx] = color
    rows_px = [b"".join(bytes(px) for px in row) for row in pixels]
    write_png(sys.argv[2], rows_px, width, height)
    print(f"{sys.argv[2]}: {cols}x{rows} cells -> {width}x{height}px")


if __name__ == "__main__":
    main()
