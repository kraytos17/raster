#!/usr/bin/env python3
"""Pty regression check for the terminal presenter.

Runs `./raster --terminal [--gltf MODEL]` inside a real pty and verifies:
  * a full frame is written (no torn/truncated output on large writes),
  * wheel/arrow storms (SS3, CSI, SGR mouse) and split ESC [ A never quit,
  * resize triggers a full clear + redraw at the new grid size,
  * idle frames emit nothing,
  * a lone ESC quits and the terminal state is restored.

Usage: terminal_pty_check.py [MODEL.glb]   (default: the built-in OBJ sphere)
Exit status is non-zero if any check fails.
"""

import fcntl
import os
import pty
import select
import struct
import sys
import termios
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ansi_to_png import parse


def set_size(fd, rows, cols, xpixel, ypixel):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, xpixel, ypixel))


def drain(fd, seconds):
    out = b""
    end = time.time() + seconds
    while time.time() < end:
        readable, _, _ = select.select([fd], [], [], 0.05)
        if readable:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
    return out


def alive(pid):
    done, _ = os.waitpid(pid, os.WNOHANG)
    return done == 0


def main():
    model = sys.argv[1] if len(sys.argv) > 1 else None
    args = ["./raster", "--terminal"] + (["--gltf", model] if model else [])

    pid, fd = pty.fork()
    if pid == 0:
        os.execv(args[0], args)
    set_size(fd, 40, 120, 1200, 800)

    results = []

    def check(name, ok):
        results.append((name, bool(ok)))

    startup = drain(fd, 2.0)
    check("alt screen + mouse reporting enabled", b"\x1b[?1049h" in startup and b"\x1b[?1006h" in startup)
    cells, rows, cols = parse(startup.decode("utf-8", "replace"))
    check(f"full 120x39 cell frame written (got {cols}x{rows})", rows == 39 and cols == 120)
    check("every cell of the grid drawn", len(cells) == 120 * 39)

    # What scrolling produces: SS3 arrows, CSI arrows, SGR wheel events.
    os.write(
        fd,
        b"\x1bOA" * 6 + b"\x1bOB" * 3 + b"\x1b[A" * 2 + b"\x1b[<64;5;5M" * 4 + b"\x1b[<65;5;5M" * 2,
    )
    moved = drain(fd, 1.0)
    check("alive after wheel/arrow storm", alive(pid))
    check("redrew after movement", len(moved) > 0)

    os.write(fd, b"\x1b")
    time.sleep(0.02)
    os.write(fd, b"[A")
    drain(fd, 0.3)
    check("alive after split ESC [ A", alive(pid))

    os.write(fd, b"g")
    toggled = drain(fd, 0.6)
    check("glyph toggle redraws without quitting", alive(pid) and len(toggled) > 0)
    os.write(fd, b"g")
    drain(fd, 0.4)

    set_size(fd, 30, 80, 640, 540)
    resized = drain(fd, 1.0)
    check("resize clears the screen", b"\x1b[2J" in resized)
    _, rrows, rcols = parse(resized.decode("utf-8", "replace"))
    check(f"resize redraws full 80x29 grid (got {rcols}x{rrows})", rrows == 29 and rcols == 80)
    check("alive after resize", alive(pid))

    idle = drain(fd, 1.0)
    check(f"idle emits nothing (got {len(idle)} bytes)", len(idle) == 0)

    os.write(fd, b"\x1b")
    tail = drain(fd, 1.5)
    check("lone ESC exits", not alive(pid))
    check(
        "terminal state restored on exit",
        b"\x1b[?1049l" in tail and b"\x1b[?25h" in tail and b"\x1b[?1006l" in tail,
    )

    failed = 0
    for name, ok in results:
        print(("ok   " if ok else "FAIL ") + name)
        failed += 0 if ok else 1
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
