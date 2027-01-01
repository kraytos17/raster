#!/usr/bin/env python3
"""Regenerate fuzzing seeds under fuzz/seeds (gitignored).

Usage: fuzz-seeds.py [--force]

Skips work when bin/fuzz/seeds.stamp is newer than all source inputs.
Draco and KTX2 seeds require draco_encoder and basisu on PATH.
"""

from __future__ import annotations

import argparse
import fcntl
import os
import random
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from collections.abc import Iterable, Sequence
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
FINAL_DIR = REPO_ROOT / "fuzz/seeds"
STAMP_PATH = REPO_ROOT / "bin/fuzz/seeds.stamp"
STAGING_DIR = REPO_ROOT / "bin/fuzz/seeds.new"
MAX_SEED_BYTES = 16_384

SOURCES: tuple[str, ...] = (
    "scripts/fuzz-seeds.py",
    "assets/materials",
    "assets/textures",
    "assets/models/raster_milestone.obj",
    "assets/models/catalogue.txt",
    "assets/panoramas.txt",
    "src/gltf",
    "src/images",
    "src/mesh/obj_test.odin",
    "src/term/input/input_test.odin",
    "fuzz/raster",
    "fuzz/encoders",
    "fuzz/render",
    "fuzz/lod",
    "fuzz/meshprep",
    "fuzz/openness",
)

BYTE_ARRAY_RE = re.compile(r"0x[0-9a-fA-F]+|\b\d+\b")
ODIN_STR_RE = re.compile(r'`([^`]*)`|"((?:\\.|[^"\\\n])*)"')


def newest_mtime(rel_path: str) -> float:
    path = REPO_ROOT / rel_path
    if not path.exists():
        return 0.0
    candidates = [path] if path.is_file() else path.rglob("*")
    latest = 0.0
    for item in candidates:
        try:
            latest = max(latest, item.stat().st_mtime)
        except OSError:
            continue
    return latest


def is_up_to_date() -> bool:
    if not (FINAL_DIR.is_dir() and STAMP_PATH.is_file()):
        return False
    stamp_mtime = STAMP_PATH.stat().st_mtime
    return stamp_mtime >= max((newest_mtime(src) for src in SOURCES), default=0.0)


def write_seed(target: str, name: str, data: bytes) -> None:
    if len(data) > MAX_SEED_BYTES:
        raise ValueError(f"Seed {target}/{name} exceeds {MAX_SEED_BYTES} bytes ({len(data)})")
    out_dir = STAGING_DIR / target
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / name).write_bytes(data)


def parse_odin_byte_array(path: str, name: str) -> bytes:
    text = (REPO_ROOT / path).read_text(encoding="utf-8")
    idx = text.index(f"{name} := [?]u8")
    start = text.index("{", idx)
    end = text.index("}", start)
    return bytes(int(tok, 0) for tok in BYTE_ARRAY_RE.findall(text[start + 1 : end]))


def odin_unquote(literal: str) -> bytes:
    if "\\" not in literal:
        return literal.encode("utf-8")
    return literal.encode("utf-8").decode("unicode_escape").encode("latin-1", errors="ignore")


def strings_in(path: str) -> list[bytes]:
    text = (REPO_ROOT / path).read_text(encoding="utf-8")
    out: list[bytes] = []
    for match in ODIN_STR_RE.finditer(text):
        raw, quoted = match.groups()
        out.append(raw.encode("utf-8") if raw is not None else odin_unquote(quoted))
    return out


def make_tga(width: int, height: int, bpp: int, desc: int, pixels: bytes) -> bytes:
    header = bytes(12) + struct.pack("<HH", width, height) + bytes((bpp, desc))
    return header + pixels


def make_hdr(width: int, height: int, body: bytes) -> bytes:
    header = (
        f"#?RADIANCE\nFORMAT=32-bit_rle_rgbe\nEXPOSURE=1.0\n\n-Y {height} +X {width}\n"
    ).encode("ascii")
    return header + body


def make_png(width: int, height: int, channels: int, depth: int = 8) -> bytes:
    color_type = {1: 0, 2: 4, 3: 2, 4: 6}[channels]
    samples_per_pixel = channels * (depth // 8)
    rows = bytearray()
    for y in range(height):
        rows.append(0)  # filter type 0 (None)
        for x in range(width):
            for c in range(samples_per_pixel):
                rows.append((x * 37 + y * 11 + c) & 0xFF)

    def chunk(chunk_type: bytes, payload: bytes) -> bytes:
        crc = zlib.crc32(chunk_type + payload) & 0xFFFFFFFF
        return struct.pack(">I", len(payload)) + chunk_type + payload + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, depth, color_type, 0, 0, 0)
    idat = zlib.compress(bytes(rows))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def make_lod_cache(levels: Sequence[tuple[Sequence[int], float]], vertex_count: int) -> bytes:
    table = b"".join(struct.pack("<If", len(ix), err) for ix, err in levels)
    body = table + b"".join(struct.pack(f"<{len(ix)}I", *ix) for ix, _ in levels)
    data = struct.pack("<IIQ", 0x31444F4C, len(levels), 0) + body + struct.pack("<H", vertex_count)
    if len(data) % 2:
        data += b"\0"
    return data


def write_text_seeds(selector: int, items: Iterable[bytes], prefix: str) -> None:
    tag = bytes([ord("0") + selector])
    for i, item in enumerate(items):
        if 0 < len(item) < 4000:
            write_seed("text", f"{prefix}{i:03d}", tag + item)


def run_cmd(command: Sequence[str]) -> None:
    # The GLB seeds come out of the unit tests. A failing test must not stop the
    # fuzzing that would help explain it: keep what was written.
    is_test = tuple(command[1:2]) == ("test",)
    try:
        subprocess.run(command, cwd=REPO_ROOT, check=True, capture_output=True, text=True)
    except FileNotFoundError as exc:
        raise SystemExit(f"fuzz-seeds: missing executable {command[0]!r}") from exc
    except subprocess.CalledProcessError as exc:
        if is_test:
            print(f"fuzz-seeds: tests fail in {command[2]}, seeds may be incomplete", file=sys.stderr)
            return
        raise SystemExit(
            f"fuzz-seeds: {' '.join(command)} failed:\n{exc.stdout}{exc.stderr}"
        ) from exc


def generate_seeds() -> None:
    shutil.rmtree(STAGING_DIR, ignore_errors=True)
    STAGING_DIR.mkdir(parents=True, exist_ok=True)

    # meshopt
    fx = "src/gltf/meshopt/fixtures_test.odin"
    write_seed("meshopt", "small", bytes([0, 3]) + struct.pack("<H", 3) + parse_odin_byte_array(fx, "fx_small_enc"))
    write_seed("meshopt", "large", bytes([0, 15]) + struct.pack("<H", 300) + parse_odin_byte_array(fx, "fx_large_enc"))

    # obj
    obj_bytes = (REPO_ROOT / "assets/models/raster_milestone.obj").read_bytes()
    write_seed("obj", "milestone", obj_bytes[:16_000].rsplit(b"\n", 1)[0] + b"\n")
    obj_cases = [s for s in strings_in("src/mesh/obj_test.odin") if s.startswith((b"v ", b"f ")) or b"\nf " in s]
    for i, case in enumerate(obj_cases):
        write_seed("obj", f"case{i:02d}", case)
    write_seed("obj", "triangle", b"v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 0 1\nvn 0 0 1\nf 1/1/1 2/2/1 3/3/1\n")
    write_seed("obj", "quad", b"v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nvt 0 0\nvn 0 0 1\nf -4/1/1 -3/1/1 -2/1/1 -1/1/1\n")

    # tga
    for name, desc in (("bottom", 0), ("top", 0x20), ("right", 0x10), ("topright", 0x30)):
        write_seed("tga", name, make_tga(2, 2, 24, desc, bytes(range(12))))
    write_seed("tga", "rgba", make_tga(2, 2, 32, 8, bytes(range(16))))

    # hdr
    write_seed("hdr", "flat", make_hdr(4, 2, bytes([128, 64, 32, 136]) * 8))
    rle_row = bytes([2, 2, 0, 8]) + b"".join(bytes([128 + 8, v]) for v in (128, 64, 32, 136))
    write_seed("hdr", "rle", make_hdr(8, 4, rle_row * 4))
    lit_row = bytes([2, 2, 0, 8]) + b"".join(bytes([8]) + bytes(range(v, v + 8)) for v in (10, 20, 30, 130))
    write_seed("hdr", "literal", make_hdr(8, 2, lit_row * 2))

    # images (PNG, JPEG, WebP)
    for ch in (1, 2, 3, 4):
        write_seed("images", f"c{ch}.png", make_png(8, 8, ch))
    write_seed("images", "deep.png", make_png(8, 8, 3, depth=16))
    write_seed("images", "cmyk.jpg", (REPO_ROOT / "src/images/testdata_cmyk.jpg").read_bytes())
    write_seed("images", "lossless.webp", parse_odin_byte_array("src/images/images_test.odin", "WEBP"))

    # lod_cache
    write_seed("lod_cache", "one", make_lod_cache([([0, 1, 2], 0.5)], 3))
    write_seed("lod_cache", "two", make_lod_cache([([0, 1, 2, 2, 1, 3], 0.1), ([0, 1, 2], 0.9)], 4))

    # rmat
    materials_dir = REPO_ROOT / "assets/materials"
    for mat_path in sorted(materials_dir.glob("*.rmat")):
        mat_text = re.sub(r"(_texture) \S+", r"\1 a.png", mat_path.read_text(encoding="utf-8"))
        mat_text = re.sub(r"ibl_manifest \S+", "ibl_manifest a.ibl", mat_text)
        write_seed("rmat", f"m_{mat_path.stem}", b"0" + mat_text.encode("utf-8"))
    write_seed("rmat", "tga_and_env", b"0base_color 1 0.5 0.25\nmetallic_roughness_texture a.tga\nibl_manifest a.ibl\n")
    write_seed("rmat", "ibl_hdr", b"1irradiance a.hdr\nspecular_mip a.hdr\n")
    write_seed("rmat", "ibl_tga", b"1irradiance a.tga\nspecular_mip a.tga\n")

    # input literals
    literals = [
        s for s in strings_in("src/term/input/input_test.odin")
        if s and (s.startswith(b"\x1b") or len(s) <= 6) and len(s) <= 128
    ]
    for i, lit in enumerate(dict.fromkeys(literals)):
        write_seed("input", f"i{i:03d}", lit)
    write_seed("input", "storm", b"\x1bOA\x1bOB\x1b[A\x1b[B\x1b[<64;5;5M\x1b[<65;5;5M")

    # text seeds
    catalogue = (REPO_ROOT / "assets/models/catalogue.txt").read_bytes()[:3500]
    panoramas = (REPO_ROOT / "assets/panoramas.txt").read_bytes()[:3500]
    write_text_seeds(0, [b"info", b"warn", b"sdl=off , info, render = warn", b"gltf=debug,load=trace"], "log")
    write_text_seeds(
        1,
        [
            (b"# c\n[First]\n> About.\nDuck | 4,212 | CC0 | | A duck\n"
            b"Hall | 9 | CC0 | distance=0.4 yaw=90 at=0,-0.5,1 | In\n\n"
            b"[Charts]\nGrid | 1 | CC0 | yaw=0 zoom=2 | A grid\n"),
            catalogue,
        ],
        "cat",
    )
    write_text_seeds(2, [b"sky | 1 | 2 | note\n", panoramas, b"x|nan|2|n"], "pano")
    write_text_seeds(3, [b"# c\nquality sharp\nfloor off\nbackdrop sky\nfly_speed 1.5\nsize 1280 720\n"], "prefs")
    write_text_seeds(4, [b"\x1b[38;2;1;2;3m\x1b[48;2;4;5;6m\xe2\x96\x80\x1b[0m\xe2\x96\x80\x1b[2J\x1b[1;1H\xe2\x96\x88\r\n \xe2\xa3\xbf"], "dec")
    write_text_seeds(
        5,
        [
            b"--terminal\x00--fps\x0030\x00--glyphs\x00half",
            b"--gltf\x00a.glb\x00--size\x00640x480\x00--frames\x001",
            b"--log\x00info\x00--log-path\x00x\x00--term-protocol\x00sixel",
        ],
        "cli",
    )
    write_text_seeds(6, [b"\x1b_Gi=7;OK\x1b\\", b"\x1b[?62;c"], "kitty")
    write_text_seeds(7, [b"kitty", b"\x05\x02"], "caps")

    # raster: bytes the harness reads as three triangles' positions and attrs.
    # Each float is encoded the way Reader.f32_value reads it: a u32 unit.
    def fv(unit: float) -> bytes:
        return struct.pack("<I", int(unit * 0xFFFFFFFF))

    def tri(verts: list[tuple[tuple[float, float, float, float], float]]) -> bytes:
        out = b""
        for (x, y, z, w), attr in verts:
            out += fv((x + 3) / 6) + fv((y + 3) / 6) + fv((z + 1) / 3) + fv((w + 1) / 4)
            out += fv((attr + 2) / 4) * 24
        return out

    def guarded(payload: bytes, guard: float) -> bytes:
        # guard_band is read after the three vertices
        return payload + fv((guard - 1) / 7)

    inside = [((0.0, 0.0, 0.0, 1.0), 0.0), ((0.5, 0.1, 0.2, 1.0), 0.5), ((-0.4, 0.3, -0.2, 1.0), -0.5)]
    crossing = [((0.0, 0.0, 0.0, 0.4), 0.0), ((0.9, 0.2, 0.5, 1.0), 1.0), ((-0.9, -0.2, -0.5, 1.0), -1.0)]
    behind = [((0.0, 0.0, 0.0, -1.0), 0.0), ((0.5, 0.0, 0.0, -1.0), 0.0), ((0.0, 0.5, 0.0, -1.0), 0.0)]
    write_seed("raster", "inside", guarded(tri(inside), 2.0))
    write_seed("raster", "crossing", guarded(tri(crossing), 4.0))
    write_seed("raster", "behind", guarded(tri(behind), 1.0))

    # encoders: one input per branch of the selector.
    write_seed("encoders", "cells", bytes([0]) + bytes(range(64)))
    write_seed("encoders", "sixel", bytes([1]) + struct.pack("<II", 8, 8) + bytes(range(192)))
    write_seed("encoders", "kitty", bytes([2]) + struct.pack("<I", 3000) + bytes((i * 7) % 251 for i in range(3000)))
    # The later targets read their scenes out of the input bytes.
    rng = random.Random(42)
    for name, size in (("render", 8192), ("lod", 4096), ("meshprep", 4096), ("openness", 16384)):
        for n in range(3):
            write_seed(name, f"random{n}", rng.randbytes(size))

    # Parallel external encoders + Odin glTF seed test
    (STAGING_DIR / "draco").mkdir(parents=True, exist_ok=True)
    (STAGING_DIR / "gltf").mkdir(parents=True, exist_ok=True)
    odin_bin = os.environ.get("ODIN_BIN", "odin")

    for tool in ("draco_encoder", "basisu"):
        if shutil.which(tool) is None:
            raise SystemExit(f"fuzz-seeds: required tool {tool!r} not found in PATH")

    with tempfile.TemporaryDirectory() as tmp_dir, ThreadPoolExecutor() as pool:
        quad_obj = Path(tmp_dir, "quad.obj")
        quad_obj.write_text(
            "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 1 1 0\nvn 0 0 1\nvt 0 0\nf 1/1/1 2/1/1 3/1/1\nf 2/1/1 4/1/1 3/1/1\n",
            encoding="utf-8",
        )
        # Byte colours, so one attribute is stored as integers.
        color_ply = Path(tmp_dir, "color.ply")
        color_ply.write_text(
            "ply\nformat ascii 1.0\nelement vertex 3\n"
            "property float x\nproperty float y\nproperty float z\n"
            "property uchar red\nproperty uchar green\nproperty uchar blue\n"
            "element face 1\nproperty list uchar int vertex_indices\nend_header\n"
            "0 0 0 255 0 0\n1 0 0 0 255 0\n0 1 0 0 0 255\n3 0 1 2\n",
            encoding="utf-8",
        )
        jobs: list[tuple[str, ...]] = [
            ("draco_encoder", "-i", str(color_ply), "-o", str(STAGING_DIR / "draco/color.drc")),
            ("draco_encoder", "-i", str(quad_obj), "-o", str(STAGING_DIR / "draco/quad.drc")),
            ("draco_encoder", "-i", str(quad_obj), "-o", str(STAGING_DIR / "draco/quad_l0.drc"), "-cl", "0"),
            ("draco_encoder", "-i", "assets/models/raster_milestone.obj", "-o", str(STAGING_DIR / "draco/milestone.drc")),
            ("basisu", "-ktx2", "assets/textures/checker.png", "-output_file", str(STAGING_DIR / "images/etc1s.ktx2")),
            ("basisu", "-ktx2", "-uastc", "assets/textures/checker.png", "-output_file", str(STAGING_DIR / "images/uastc.ktx2")),
            (
                odin_bin,
                "test",
                "src/gltf",
                "-collection:src=src",
                "-microarch:x86-64-v3",
                f"-define:RASTER_SEED_DIR={STAGING_DIR / 'gltf'}",
                "-out:bin/fuzz/seedgen",
            ),
        ]
        futures = [pool.submit(run_cmd, job) for job in jobs]
        for fut in as_completed(futures):
            fut.result()

    # A glTF whose geometry is a Draco stream, so the gltf target reaches it.
    drc = (STAGING_DIR / "draco" / "quad.drc").read_bytes()
    draco_json = (
        '{"asset":{"version":"2.0"},"extensionsUsed":["KHR_draco_mesh_compression"],'
        '"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],'
        '"meshes":[{"primitives":[{"attributes":{"POSITION":0},'
        '"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}],'
        f'"buffers":[{{"byteLength":{len(drc)}}}],'
        f'"bufferViews":[{{"buffer":0,"byteLength":{len(drc)}}}],'
        '"accessors":[{"componentType":5126,"count":4,"type":"VEC3"}]}'
    ).encode()
    draco_json += b" " * ((4 - len(draco_json) % 4) % 4)
    draco_bin = drc + b"\x00" * ((4 - len(drc) % 4) % 4)
    glb = b"glTF" + struct.pack("<II", 2, 12 + 8 + len(draco_json) + 8 + len(draco_bin))
    glb += struct.pack("<I", len(draco_json)) + b"JSON" + draco_json
    glb += struct.pack("<I", len(draco_bin)) + b"BIN\x00" + draco_bin
    write_seed("gltf", "draco.glb", glb)

    shutil.rmtree(FINAL_DIR, ignore_errors=True)
    STAGING_DIR.rename(FINAL_DIR)
    STAMP_PATH.parent.mkdir(parents=True, exist_ok=True)
    STAMP_PATH.touch()

    file_count = sum(1 for f in FINAL_DIR.rglob("*") if f.is_file())
    print(f"fuzz-seeds: {file_count} files")


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Regenerate fuzzing seeds under fuzz/seeds.")
    parser.add_argument("--force", action="store_true", help="Rebuild seeds even if stamp is current.")
    args = parser.parse_args(argv)

    if not args.force and is_up_to_date():
        return 0

    generate_seeds()
    return 0


if __name__ == "__main__":
    # Parallel campaigns share the staging directory, so generate one at a time.
    STAMP_PATH.parent.mkdir(parents=True, exist_ok=True)
    with open(STAMP_PATH.with_suffix(".lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        sys.exit(main())
