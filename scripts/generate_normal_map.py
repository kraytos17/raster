"""Generate the bundled tangent-space normal map for the PBR demo material.

Writes assets/textures/pbr_normal.tga: a 64x64 uncompressed 32-bit TGA whose
RGB channels encode a smooth hammered relief (two superimposed sine bats, so
minified mip levels stay interesting) as N = normalize(-dh/du, -dh/dv, 1)
mapped from [-1, 1] to [0, 255]. Alpha is opaque. Deterministic: the committed
bytes are the artifact; re-running only needs to agree if someone diffs a
regeneration on the same toolchain.
"""

from __future__ import annotations

import math
import struct
import sys
from pathlib import Path

SIZE = 64
# Relief frequencies (cycles across the texture) and relative amplitudes.
# Analytic derivatives keep every texel exact; the steepest slope stays
# near 30 degrees so shading varies without aliasing into hard steps.
WAVES = ((4.0, 1.0, 0.0), (9.0, 0.45, 1.3))


def relief(u: float, v: float) -> tuple[float, float]:
    """Return (dh/du, dh/dv) of the relief height at UV in [0, 1)."""
    du = 0.0
    dv = 0.0
    for frequency, amplitude, phase in WAVES:
        angle_u = 2.0 * math.pi * frequency * u + phase
        angle_v = 2.0 * math.pi * frequency * v
        scale = amplitude * 2.0 * math.pi * frequency
        du += scale * math.cos(angle_u) * math.sin(angle_v)
        dv += scale * math.sin(angle_u) * math.cos(angle_v)
    # Per-texel gradient: du spans SIZE texels.
    return du / SIZE, dv / SIZE


def encode(value: float) -> int:
    """Map a [-1, 1] normal component to a byte with round-half-up."""
    clamped = min(1.0, max(-1.0, value))
    return min(255, math.floor(clamped * 127.5 + 128.0))


def main() -> int:
    root = Path(__file__).resolve().parent.parent / "assets" / "textures"
    pixels = bytearray()
    for row in range(SIZE):
        # Bottom-left origin rows, matching the existing bundled TGAs.
        v = (row + 0.5) / SIZE
        for column in range(SIZE):
            u = (column + 0.5) / SIZE
            slope_u, slope_v = relief(u, v)
            length = math.sqrt(slope_u * slope_u + slope_v * slope_v + 1.0)
            nx = -slope_u / length
            ny = -slope_v / length
            nz = 1.0 / length
            pixels += struct.pack(
                "BBBB", encode(nz), encode(ny), encode(nx), 255
            )
    header = struct.pack(
        "<BBBHHBHHHHBB",
        0,  # id length
        0,  # color map type: none
        2,  # image type: uncompressed true-color
        0,  # color map origin
        0,  # color map length
        0,  # color map entry size
        0,  # x origin
        0,  # y origin
        SIZE,  # width
        SIZE,  # height
        32,  # bits per pixel
        0x08,  # descriptor: bottom-left origin, 8 attribute bits
    )
    path = root / "pbr_normal.tga"
    path.write_bytes(header + bytes(pixels))
    print(f"wrote {path} ({SIZE}x{SIZE} RGBA)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
