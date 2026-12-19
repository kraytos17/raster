#!/usr/bin/env python3
"""Decode raster-odin terminal-presenter ANSI output to a PNG.

Understands true-color SGR (ESC[38;2;R;G;Bm / ESC[48;2;R;G;Bm), absolute
cursor moves (ESC[row;colH), screen clears (ESC[2J), and the quadrant-block
glyphs the presenter emits (space, U+2580 and U+2596..U+259F subset). Each
cell is drawn as a 2x2 subpixel block; subpixels are SCALE wide and 2*SCALE
tall (standard 1:2 cells). Usage: ansi_to_png.py INPUT.ansi OUTPUT.png [SCALE]
"""

import re
import struct
import sys
import zlib

ESC_RE = re.compile(r"\x1b\[([0-9;?<]*)([A-Za-z])")

# glyph -> foreground mask over (TL=1, TR=2, BL=4, BR=8)
GLYPH_MASKS = {
    " ": 0,
    "▘": 1,
    "▝": 2,
    "▀": 3,
    "▖": 4,
    "▌": 5,
    "▞": 6,
    "▛": 7,
    "▗": 8,
    "▚": 9,
    "▐": 10,
    "▜": 11,
    "▄": 12,
    "▙": 13,
    "▟": 14,
    "█": 15,
}


def parse(text):
    cells = {}  # (row, col) -> (mask, fg_rgb, bg_rgb)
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
            elif final == "H":
                parts = params.split(";")
                if len(parts) == 2 and parts[0].isdigit() and parts[1].isdigit():
                    row, col = int(parts[0]) - 1, int(parts[1]) - 1
                else:
                    row = col = 0
            elif final == "J" and params == "2":
                cells.clear()
            i = m.end()
            continue
        if ch == "\r":
            col = 0
        elif ch == "\n":
            row += 1
            col = 0
        elif ch in GLYPH_MASKS:
            cells[(row, col)] = (GLYPH_MASKS[ch], fg, bg)
            max_row = max(max_row, row)
            max_col = max(max_col, col)
            col += 1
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
    scale = int(sys.argv[3]) if len(sys.argv) > 3 else 4
    text = open(sys.argv[1], "rb").read().decode("utf-8", "replace")
    cells, rows, cols = parse(text)
    sub_w, sub_h = scale, 2 * scale
    width, height = cols * 2 * sub_w, rows * 2 * sub_h
    pixels = [[(0, 0, 0)] * width for _ in range(height)]
    for (r, c), (mask, fg, bg) in cells.items():
        for sub in range(4):
            color = fg if (mask >> sub) & 1 else bg
            sx = c * 2 * sub_w + (sub & 1) * sub_w
            sy = r * 2 * sub_h + (sub >> 1) * sub_h
            for dy in range(sub_h):
                row_px = pixels[sy + dy]
                for dx in range(sub_w):
                    row_px[sx + dx] = color
    rows_px = [b"".join(bytes(px) for px in row) for row in pixels]
    write_png(sys.argv[2], rows_px, width, height)
    print(f"{sys.argv[2]}: {cols}x{rows} cells -> {width}x{height}px")


if __name__ == "__main__":
    main()
