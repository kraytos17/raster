"""Generate the bundled octahedral radiance environment for PBR image-based
lighting.

Writes the raw source environment plus a 16x16 cosine-convolved irradiance
map and a complete 64..1 GGX-prefiltered specular mip chain, all in the
octahedral mapping sampled by the renderer (see pbr::octahedral_encode).
The manifest is pbr_env.ibl. Deterministic: committed bytes are the runtime
artifact; the generator runs only offline.
"""

from __future__ import annotations

import argparse
import math
import struct
import sys
from pathlib import Path

SIZE = 64
IRRADIANCE_SIZE = 16
SPECULAR_SIZES = (64, 32, 16, 8, 4, 2, 1)
DIFFUSE_SAMPLES = 96
SPECULAR_SAMPLES = 64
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


def radical_inverse_vdc(bits: int) -> float:
    bits = ((bits << 16) | (bits >> 16)) & 0xFFFFFFFF
    bits = (((bits & 0x55555555) << 1) | ((bits & 0xAAAAAAAA) >> 1)) & 0xFFFFFFFF
    bits = (((bits & 0x33333333) << 2) | ((bits & 0xCCCCCCCC) >> 2)) & 0xFFFFFFFF
    bits = (((bits & 0x0F0F0F0F) << 4) | ((bits & 0xF0F0F0F0) >> 4)) & 0xFFFFFFFF
    bits = (((bits & 0x00FF00FF) << 8) | ((bits & 0xFF00FF00) >> 8)) & 0xFFFFFFFF
    return bits * 2.3283064365386963e-10


def hammersley(index: int, count: int) -> tuple[float, float]:
    return ((index + 0.5) / count, radical_inverse_vdc(index))


def dot(a: tuple[float, float, float], b: tuple[float, float, float]) -> float:
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def local_to_world(
    normal: tuple[float, float, float],
    local: tuple[float, float, float],
) -> tuple[float, float, float]:
    helper = (0.0, 0.0, 1.0) if abs(normal[2]) < 0.999 else (0.0, 1.0, 0.0)
    tangent = normalize((
        helper[1] * normal[2] - helper[2] * normal[1],
        helper[2] * normal[0] - helper[0] * normal[2],
        helper[0] * normal[1] - helper[1] * normal[0],
    ))
    bitangent = (
        normal[1] * tangent[2] - normal[2] * tangent[1],
        normal[2] * tangent[0] - normal[0] * tangent[2],
        normal[0] * tangent[1] - normal[1] * tangent[0],
    )
    return normalize((
        tangent[0] * local[0] + bitangent[0] * local[1] + normal[0] * local[2],
        tangent[1] * local[0] + bitangent[1] * local[1] + normal[1] * local[2],
        tangent[2] * local[0] + bitangent[2] * local[1] + normal[2] * local[2],
    ))


def sample_raw(direction: tuple[float, float, float]) -> tuple[float, float, float]:
    u, v = octa_encode(direction)
    x = min(SIZE - 1, max(0, int(u * SIZE)))
    y = min(SIZE - 1, max(0, int(v * SIZE)))
    return radiance(inv_octa((x + 0.5) / SIZE, (y + 0.5) / SIZE))


def octa_encode(direction: tuple[float, float, float]) -> tuple[float, float]:
    x, y, z = normalize(direction)
    denominator = abs(x) + abs(y) + abs(z)
    x, y, z = x / denominator, y / denominator, z / denominator
    if z < 0.0:
        sx = 1.0 if x >= 0.0 else -1.0
        sy = 1.0 if y >= 0.0 else -1.0
        x, y = (1.0 - abs(y)) * sx, (1.0 - abs(x)) * sy
    return (x * 0.5 + 0.5, y * 0.5 + 0.5)


def diffuse_irradiance(direction: tuple[float, float, float]) -> tuple[float, float, float]:
    # Cosine-weighted hemisphere samples estimate E/pi directly: under the
    # cosine PDF the Lambertian irradiance divided by pi is the radiance mean.
    accumulated = [0.0, 0.0, 0.0]
    for index in range(DIFFUSE_SAMPLES):
        xi_x, xi_y = hammersley(index, DIFFUSE_SAMPLES)
        radius = math.sqrt(xi_x)
        phi = 2.0 * math.pi * xi_y
        local = (radius * math.cos(phi), radius * math.sin(phi), math.sqrt(1.0 - xi_x))
        incoming = sample_raw(local_to_world(direction, local))
        for channel in range(3):
            accumulated[channel] += incoming[channel]
    return tuple(value / DIFFUSE_SAMPLES for value in accumulated)


def prefiltered_specular(
    reflection: tuple[float, float, float], roughness: float
) -> tuple[float, float, float]:
    if roughness <= 0.0:
        return sample_raw(reflection)
    accumulated = [0.0, 0.0, 0.0]
    total_weight = 0.0
    normal = normalize(reflection)
    view = normal  # split-sum prefilter convention: V=N=R
    alpha = roughness * roughness
    alpha2 = alpha * alpha
    for index in range(SPECULAR_SAMPLES):
        xi_x, xi_y = hammersley(index, SPECULAR_SAMPLES)
        phi = 2.0 * math.pi * xi_x
        cos_theta = math.sqrt((1.0 - xi_y) / (1.0 + (alpha2 - 1.0) * xi_y))
        sin_theta = math.sqrt(max(0.0, 1.0 - cos_theta * cos_theta))
        half_local = (sin_theta * math.cos(phi), sin_theta * math.sin(phi), cos_theta)
        half_vector = local_to_world(normal, half_local)
        view_half = max(0.0, dot(view, half_vector))
        light = normalize((
            2.0 * view_half * half_vector[0] - view[0],
            2.0 * view_half * half_vector[1] - view[1],
            2.0 * view_half * half_vector[2] - view[2],
        ))
        weight = max(0.0, dot(normal, light))
        if weight == 0.0:
            continue
        incoming = sample_raw(light)
        for channel in range(3):
            accumulated[channel] += incoming[channel] * weight
        total_weight += weight
    if total_weight == 0.0:
        return (0.0, 0.0, 0.0)
    return tuple(value / total_weight for value in accumulated)


def write_tga(path: Path, size: int, sample) -> None:
    pixels = bytearray()
    for row in range(size):
        v = (row + 0.5) / size
        for column in range(size):
            u = (column + 0.5) / size
            red, green, blue = sample(inv_octa(u, v))
            pixels += struct.pack("BBBB", encode(blue), encode(green), encode(red), 255)
    header = struct.pack(
        "<BBBHHBHHHHBB", 0, 0, 2, 0, 0, 0, 0, 0, size, size, 32, 0x08
    )
    path.write_bytes(header + pixels)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path(__file__).resolve().parent.parent / "assets" / "textures",
        help="directory receiving source and prepared TGA maps plus pbr_env.ibl",
    )
    root = parser.parse_args().output_dir
    root.mkdir(parents=True, exist_ok=True)
    write_tga(root / "pbr_env.tga", SIZE, radiance)
    write_tga(root / "pbr_env_irradiance.tga", 16, diffuse_irradiance)
    manifest = ["# Prepared octahedral image-based-lighting maps.",
                "irradiance pbr_env_irradiance.tga"]
    for level, size in enumerate(SPECULAR_SIZES):
        roughness = level / (len(SPECULAR_SIZES) - 1)
        path = root / f"pbr_env_specular_{level}.tga"
        write_tga(path, size, lambda direction, r=roughness: prefiltered_specular(direction, r))
        manifest.append(f"specular_mip {path.name}")
        print(f"wrote {path.name} ({size}x{size}, roughness={roughness:.3f})")
    manifest_path = root / "pbr_env.ibl"
    manifest_path.write_text("\n".join(manifest) + "\n", encoding="utf-8")
    print(f"wrote {root / 'pbr_env_irradiance.tga'} ({IRRADIANCE_SIZE}x{IRRADIANCE_SIZE})")
    print(f"wrote {manifest_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
