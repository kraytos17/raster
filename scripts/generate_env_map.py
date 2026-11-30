"""Generate the bundled octahedral radiance environment for PBR image-based
lighting.

Writes assets/textures/pbr_env.tga: a 64x64 uncompressed 32-bit TGA in the
octahedral mapping the renderer samples (see pbr::octahedral_encode), holding
linear RGB radiance: a sky gradient with a sun disk aligned to the scene
sun direction, over a dark ground. Deterministic: the committed bytes are
the artifact; re-running only needs to agree on the same toolchain.
"""

from __future__ import annotations

import math
import struct
import sys
from pathlib import Path

SIZE = 64
SUN = (0.0, 0.6, 0.8)
ZENITH = (0.22, 0.32, 0.48)
HORIZON = (0.50, 0.55, 0.60)
GROUND = (0.07, 0.07, 0.09)


def normalize(vector: tuple[float, float, float]) -> tuple[float, float, float]:
    length = math.sqrt(vector[0] * vector[0] + vector[1] * vector[1] + vector[2] * vector[2])
    if length == 0.0:
        return (0.0, 0.0, 0.0)
    return (vector[0] / length, vector[1] / length, vector[2] / length)


def inv_octa(u: float, v: float) -> tuple[float, float, float]:
    """Inverse octahedral mapping: texel center UV to unit direction."""
    ox = u * 2.0 - 1.0
    oy = v * 2.0 - 1.0
    oz = 1.0 - abs(ox) - abs(oy)
    if oz < 0.0:
        sx = 1.0 if ox >= 0.0 else -1.0
        sy = 1.0 if oy >= 0.0 else -1.0
        ox, oy = (1.0 - abs(oy)) * sx, (1.0 - abs(ox)) * sy
    return normalize((ox, oy, oz))


def radiance(direction: tuple[float, float, float]) -> tuple[float, float, float]:
    x, y, z = direction
    sun_dot = max(0.0, x * SUN[0] + y * SUN[1] + z * SUN[2])
    if y >= 0.0:
        sky = y**0.6
        base = (
            HORIZON[0] + (ZENITH[0] - HORIZON[0]) * sky,
            HORIZON[1] + (ZENITH[1] - HORIZON[1]) * sky,
            HORIZON[2] + (ZENITH[2] - HORIZON[2]) * sky,
        )
    else:
        ground = min(1.0, -y * 2.0)
        base = (
            HORIZON[0] + (GROUND[0] - HORIZON[0]) * ground,
            HORIZON[1] + (GROUND[1] - HORIZON[1]) * ground,
            HORIZON[2] + (GROUND[2] - HORIZON[2]) * ground,
        )
    disk = 1.0 if sun_dot >= 0.99863 else 0.0
    glow = max(0.0, sun_dot) ** 350.0 * 0.8
    return (
        min(1.0, base[0] + disk + glow),
        min(1.0, base[1] + disk + glow),
        min(1.0, base[2] + disk + glow),
    )


def encode(value: float) -> int:
    return min(255, math.floor(max(0.0, min(1.0, value)) * 255.0 + 0.5))


def main() -> int:
    root = Path(__file__).resolve().parent.parent / "assets" / "textures"
    pixels = bytearray()
    for row in range(SIZE):
        # Bottom-left origin rows, matching the bundled TGAs.
        v = (row + 0.5) / SIZE
        for column in range(SIZE):
            u = (column + 0.5) / SIZE
            r, g, b = radiance(inv_octa(u, v))
            pixels += struct.pack("BBBB", encode(b), encode(g), encode(r), 255)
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
    path = root / "pbr_env.tga"
    path.write_bytes(header + bytes(pixels))
    print(f"wrote {path} ({SIZE}x{SIZE} RGBA)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
