#!/usr/bin/env python3
"""Pty regression check for the terminal presenter.

Runs `./bin/raster --terminal [--gltf MODEL]` inside a real pty per protocol
scenario (unicode fallback, kitty, sixel, iterm2 — forced via
RASTER_TERM_PROTOCOL) and verifies:
  * protocol framing bytes are emitted (APC image / DCS sixel / OSC 1337),
    and glyph cells are absent in image modes,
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
    try:
        done, _ = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        return False
    return done == 0


def wait_exit(pid, seconds):
    """The pty closes slightly before the child can be reaped."""
    end = time.time() + seconds
    while time.time() < end:
        if not alive(pid):
            return True
        time.sleep(0.01)
    return False


def run_scenario(label, protocol, model, results):
    def check(name, ok):
        results.append((f"{label}: {name}", bool(ok)))

    args = ["./bin/raster", "--terminal"] + (["--gltf", model] if model else [])
    os.environ["RASTER_TERM_PROTOCOL"] = protocol
    try:
        pid, fd = pty.fork()
        if pid == 0:
            os.execv(args[0], args)
        set_size(fd, 40, 120, 1200, 800)

        startup = drain(fd, 2.0)
        check("alt screen + mouse reporting enabled", b"\x1b[?1049h" in startup and b"\x1b[?1006h" in startup)
        if protocol == "unicode":
            text = startup.decode("utf-8", "replace")
            cells, rows, cols = parse(text)
            check(f"full 120x39 cell frame written (got {cols}x{rows})", rows == 39 and cols == 120)
            check("every cell of the grid drawn", len(cells) == 120 * 39)
        elif protocol == "kitty":
            check("kitty APC image emitted", b"\x1b_Ga=T" in startup)
            check("no glyph cells in kitty mode", "▀".encode() not in startup and "▘".encode() not in startup)
        elif protocol == "sixel":
            check("sixel DCS emitted", b"\x1bPq" in startup and b";2;" in startup)
            check("no glyph cells in sixel mode", "▀".encode() not in startup)
        elif protocol == "iterm2":
            check("iterm2 OSC image emitted", b"\x1b]1337;File=" in startup)
            check("no glyph cells in iterm2 mode", "▀".encode() not in startup)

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

        if protocol == "unicode":
            os.write(fd, b"g")
            toggled = drain(fd, 0.6)
            check("glyph toggle redraws without quitting", alive(pid) and len(toggled) > 0)
            os.write(fd, b"g")
            drain(fd, 0.4)

        set_size(fd, 30, 80, 640, 540)
        resized = drain(fd, 1.0)
        check("resize clears the screen", b"\x1b[2J" in resized)
        if protocol == "unicode":
            _, rrows, rcols = parse(resized.decode("utf-8", "replace"))
            check(f"resize redraws full 80x29 grid (got {rcols}x{rrows})", rrows == 29 and rcols == 80)
        elif protocol == "kitty":
            check("resize redraws kitty image", b"\x1b_Ga=T" in resized)
        elif protocol == "sixel":
            check("resize redraws sixel image", b"\x1bPq" in resized)
        elif protocol == "iterm2":
            check("resize redraws iterm2 image", b"\x1b]1337;File=" in resized)
        check("alive after resize", alive(pid))

        idle = drain(fd, 1.0)
        check(f"idle emits nothing (got {len(idle)} bytes)", len(idle) == 0)

        os.write(fd, b"\x1b")
        tail = drain(fd, 1.5)
        exited = wait_exit(pid, 2.0)
        check("lone ESC exits", exited)
        restored = b"\x1b[?1049l" in tail and b"\x1b[?25h" in tail and b"\x1b[?1006l" in tail
        if protocol == "kitty":
            restored = restored and b"\x1b_Ga=d" in tail
        check("terminal state restored on exit", restored)
        if not exited:
            os.kill(pid, 9)
            os.waitpid(pid, 0)
    finally:
        del os.environ["RASTER_TERM_PROTOCOL"]


def main():
    model = sys.argv[1] if len(sys.argv) > 1 else None
    results = []
    for protocol in ("unicode", "kitty", "sixel", "iterm2"):
        run_scenario(protocol, protocol, model, results)

    failed = 0
    for name, ok in results:
        print(("ok   " if ok else "FAIL ") + name)
        failed += 0 if ok else 1
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
