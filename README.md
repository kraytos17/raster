# raster-odin

Odin port of the **raster** C++23 CPU software rasterizer: transforms,
homogeneous clipping, depth buffering, texturing, and shading all on the CPU,
presented through SDL3. See `docs/perf-history.md` for the project history.

The C++ implementation lives on as the bit-exactness oracle on branch
[`legacy-impl`](https://github.com/kraytos17/raster/tree/legacy-impl).
Every rendered pixel must match it bit-for-bit; the `pbr-profile`
framebuffer checksums in `docs/perf-history.md` are the acceptance gate.

## Status: M0 skeleton

Working: `vmath` (fixed-point, vectors), `assets` (TGA load/save, float-parse
gate), `memory` (aligned framebuffer), `raster` (triangle setup, coverage),
SDL shell (presents the clear color, exits on its own). Everything else
(rasterizer traversal, textures, scene, PBR, threading, benchmarks) is future
milestones — see `~/.opencode/plan/raster-odin-port.md` (updated for the
in-place branch port).

## Requirements

- **Build:** `odin` on `PATH` (developed against the bundled nightly).
- **Runtime:** SDL3 shared library (`libSDL3.so`).
- **Optional:** `just`, a C compiler for Odin's LLVM backend is bundled.

## Building & Running

```sh
just doctor   # verify odin + SDL3 runtime
just build    # builds ./raster (SDL shell, 60 frames, exits)
just test     # runs all @(test) procedures
just check    # type-checks the main package
just bench    # builds ./bench (pbr-profile benchmark)
just pbr-profile 640 480 11 all  # checksums + timings, all variants
just clean    # removes build outputs
```

Run from the repo root so relative asset paths resolve. Override the
toolchain binary with `ODIN_BIN`.

## Layout

```text
src/
  main/     SDL shell (package main, entry point)
  vmath/    Vec2f/Vec3f/Vec4f as distinct fixed arrays + dot/cross/normalize
  assets/   TGA load/save, float-parse differential gate
  memory/   64-byte aligned framebuffer (resize, clear-tile)
  raster/   screen-space triangle setup, coverage tests (traversal next)
assets/     shared textures, models, materials (also used by legacy-impl)
scripts/    shared tooling (also used by legacy-impl)
docs/       project history; checksums are the cross-language oracle
```

## Porting notes (binding decisions)

- Vectors are `distinct [N]f32`: element-wise `+ - *` are builtin and
  bit-exact per lane; reductions (`dot`) are written out in the same
  left-associative order as the C++ scalar code. No operator overloading
  exists in Odin — and none is needed.
- `normalize` divides per component (`x / len`), never `x * (1/len)`
  (double rounding is not bit-identical).
- Errors are multi-return values checked with `or_return`, mirroring
  `std::expected`; `AssetError.None` is success.
- TGA I/O is a hand port (18-byte type-2, top-left normalized); output
  round-trips through the loader bit-for-bit, verified by test.
- `strconv.parse_f32` is pinned against correctly-rounded reference bits;
  if it ever deviates, every asset float drifts.
