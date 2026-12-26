# raster-odin

Odin port of the **raster** C++23 CPU software rasterizer: transforms,
homogeneous clipping, depth buffering, texturing, and shading all on the CPU,
presented through SDL3. See `docs/perf-history.md` for the project history.

The C++ implementation lives on as the bit-exactness oracle on branch
[`legacy-impl`](https://github.com/kraytos17/raster/tree/legacy-impl).
Six of its eight `pbr-profile` framebuffers still match bit for bit.
`specular IBL only` and `full material` differ on purpose, because this port
blends near-integer mip levels and samples the environment map's border
differently. The current checksums in `docs/perf-history.md` are the
acceptance gate.

## Status: M0–M7 complete

The Odin port includes vector/matrix math, TGA/OBJ/material assets, textured
memory, homogeneous clipping and quad rasterization, PBR shading, serial and
tiled rendering with chunk culling, SIMD lane helpers, and benchmark
modes. `docs/perf-history.md` records the port trajectory and measurements.
Rendered output remains gated by the pinned `pbr-profile` framebuffer
checksums.

The tiled renderer also has a conservative hierarchical-Z camera pass (new
work with no C++ counterpart; see `docs/perf-history.md`). Documented
remaining C++ gaps: none.

## Demo

```sh
just demo
```

Downloads the sample models on first run and opens an orbit viewer over them,
rendered entirely on the CPU. Drag to orbit, right drag to pan, wheel to zoom,
left and right arrows to change model, or drop a `.glb` onto the window.

| Keys | Effect |
|---|---|
| `1` - `7` | final, clay, albedo, normals, roughness/metal, wireframe, depth |
| `B`, `G` | studio / sky / night backdrop, floor |
| `[`, `]` | turn the sun |
| `K`, `E` | soft shadows, environment lighting |
| `A`, `X` | anti-aliasing, 4x supersampling when the view rests |
| `space`, `Tab` | pause, next animation |
| `T`, `R` | turntable, reset view |
| `P` | save a screenshot to `screenshots/` |
| `H`, `U`, `F`, `Esc` | help, hide overlay, fullscreen, quit |

`just demo --gltf path/to/model.glb` starts on your own model.

## Requirements

- **Build:** `odin` on `PATH` (developed against the bundled nightly).
- **CPU:** x86-64-v3 (AVX2; Haswell or newer). On an AVX-512 CPU,
  `just build x86-64-v4` (same for `bench`) is a few percent faster
  on some scenes; that binary faults on older CPUs, so it stays opt-in.
- **Runtime:** SDL3 shared library (`libSDL3.so`). The terminal mode takes
  `--fps N` (default 60, `0` = uncapped).
- **Fonts:** the `SDL3_ttf` shared library, needed to build and to run. The
  demo's overlay font, JetBrains Mono, is built in (`assets/fonts/OFL.txt`).
- **Image library:** `libwebp`, needed to build and to run (WebP textures).
- **glTF compression:** `EXT_meshopt_compression` geometry and
  `EXT_texture_webp` textures load. Draco, KTX2/Basis textures, and
  `KHR_meshopt_compression` do not.
- **Render size:** `--size WIDTHxHEIGHT` sets the window size (default 640x480).
  Slow frames render smaller, down to half size per axis, and return to full
  size when the view is still; `--fixed-resolution` turns that off.
- **Anti-aliasing:** on in the window and in terminal image modes;
  `--no-antialias` turns it off.
- **Supersampling:** `--supersample` draws a still view with four samples per
  pixel, up to 3840x2160 and at a few times the frame cost. It never applies to
  animated models or terminal cell glyphs.
- **Shadows:** soft-edged, from a map fitted to the scene; `--hard-shadows`
  restores the single-sample map with a fixed extent.
- **Optional:** `just`, a C compiler for Odin's LLVM backend is bundled.

## Building & Running

```sh
just doctor
just build
just test
just check
just bench
just pbr-profile 640 480 11 all
just raster-stages 64 48 3
just shade-only 8 64 48 3
just fetch tiled4x4 sequential
just scene
just scene-threads
just scene-stress 8 64 48
just scene-cull 8 64 48 4
just terminal-check
just gen-assets
just tools ansi-to-png frame.ansi frame.png
just clean
```

Run from the repo root so relative asset paths resolve. Override the
toolchain binary with `ODIN_BIN`.

## Layout

```text
src/
  main/        entry point
  app/         cli, scene loading, window, tty (terminal mode), demo
  term/        cell, kitty, sixel and iTerm2 encoders, input, capability detection
  gltf/        glTF loader (webp/ decodes its WebP textures)
  mesh/ material/ targa/ manifest/ asset/
               OBJ meshes and grids, materials, TGA, text formats, load errors
  render/      scene rendering: glTF and OBJ frames, serial paths, framing
  tiled/       tiled multi-threaded renderer and debug views
  shade/       per-pixel shading
  shadow/      shadow maps
  executor/    worker threads
  meshprep/ raster/
               vertex preparation, clipping, triangle setup and traversal
  framebuffer/ frame planes, tonemapping, anti-aliasing, PNG
  texture/ environment/ color/
               tiled textures, lighting environments, sRGB
  camera/ backdrop/ resolution/
  pbr/         PBR material and shading math
  vmath/ wide/ vectors, matrices, fixed point, SIMD lanes
  bench/       PBR, raster-stage, fetch and scene benchmarks
  tools/       asset generators, ANSI-to-PNG decoder, terminal pty check

Each directory is one package. Names do not repeat their package:
`camera.Camera`, `framebuffer.init`, `tiled.draw`.
assets/     shared textures, models, materials (also used by legacy-impl)
scripts/    sample model download and git hook setup
docs/       port/performance history; pinned framebuffer checksums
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
