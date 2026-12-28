# Performance

This page covers what keeps the renderer fast, what a frame and a model cost, and how to
benchmark and profile it. Measurements of individual optimisations, including those that
did not pay off, are in [perf-history.md](perf-history.md).

- [How speed is kept](#how-speed-is-kept)
- [What costs time](#what-costs-time)
- [Memory and loading](#memory-and-loading)
- [Heat and threads](#heat-and-threads)
- [Benchmarks](#benchmarks)
- [Profiling](#profiling)

The figures on this page are from an Intel i5-11320H (4 cores, 8 threads) unless they
say otherwise. Frame times depend heavily on the processor, its cooling, the model and
the size of the picture.

## How speed is kept

Cost is mostly per pixel, so most of what follows either shades fewer pixels or shades
them more cheaply.

| Technique | What it saves | Where it applies |
|---|---|---|
| Tiles on persistent threads | Spreads a frame over all cores without locks on pixels | Tiled renderer |
| Deferred shading | Shades each visible pixel once, after visibility is known | Tiled renderer |
| SIMD | Shades two 2x2 quads in eight lanes, filters textures and tonemaps in lanes | Everywhere |
| Early discard | Drops triangles that are out of view, turned away or cover no pixel, eight at a time | Everywhere |
| Farthest depth of a tile | Skips triangles that lie behind everything drawn in the tile | Tiled renderer |
| Adaptive render size | Draws fewer pixels while frames are too slow | Window and terminal |
| Frame pacing | Keeps moving pictures a whole number of display refreshes apart | Window |
| Simplified meshes | Draws dense meshes with fewer triangles, straying under half a pixel | Window, moving |
| Pixel reuse | Keeps colours from the last frame while only the camera moves | Window, moving |
| Coarse shading | Shades one pixel of a smooth 2x2 quad and follows the gradient | Window, moving |
| Interruptible sharpening | Lets input cut short a pass that sharpens a resting view | Window, at rest |
| Chunk culling | Rejects groups of triangles outside the view by their bounds | `scene-cull` benchmark |

- How a frame is drawn, and how tiles, deferred shading and reuse work, is in
  [architecture.md](architecture.md).
- Quality settings, render sizes and pacing are described in [viewer.md](viewer.md).
- The window and the terminal do not split their meshes into chunks, so chunk culling
  does nothing for them.
- A conservative hierarchical depth test exists in the tiled renderer and is off by
  default: it costs more than it saves. `RASTER_HIZ` turns it on in some benchmarks.
- Effects that cost frame time, such as ambient occlusion and bloom, are off by default.

## What costs time

| Part of a frame | Share | Note |
|---|---|---|
| Texture sampling | 22-34% on textured scenes | Memory bound: a lookup mostly waits for texels |
| PBR output | 8-13% | |
| Discarding and preparing triangles | About 40% on the 1.5 million triangle chess set | Geometry costs the same at any picture size |

For a textured model, a smaller picture is the effective lever. For a very dense one,
much of the frame does not shrink with the picture, which is what the simplified meshes
are for.

## Memory and loading

Frames allocate nothing: the threads, bins and scratch buffers of the renderer are kept
from one frame to the next.

| Scene | Peak memory |
|---|---|
| DamagedHelmet | 684 MB |
| Sponza | 920 MB |
| Chess set (ABeautifulGame) | Up to 1.5 GB |

Loading the chess set takes 1.5 s on a cool processor and 3.5 s on a hot one. Simplified
meshes are cached on disk, so later loads of a dense model do not make them again.

## Heat and threads

Under sustained load this laptop processor reaches 95-100 °C and throttles for about a
quarter of each second. Frame times then follow the clock, not only the code. When the
window misses its frame rate and the processor was slowed by heat, it says so once in
the log, with the temperature.

More threads still win when throttled: 8 threads beat 4 and 6, taking 12.8 ms against
15.2-17.4 ms on Sponza at 1008x578. The thread count can be set with `RASTER_WORKERS`
(see [command-line.md](command-line.md)).

## Benchmarks

```sh
just bench                 # builds ./bin/bench; just bench x86-64-v4 on an AVX-512 CPU
./bin/bench                # lists every mode
```

Run from the repository root, as asset paths are relative to it. Compare timings only
within one session, and alternate the two builds being compared; see the
[methodology](perf-history.md#methodology).

### Whole frames

These have no `just` recipe. `SCENE` is a glTF file, or `obj` for the bundled sphere.

| Command | Measures | Defaults |
|---|---|---|
| `./bin/bench frame SCENE [W H FRAMES WORKERS DUMP.tga]` | The application's frame path without a window: median total and per stage (animation, shadow, draw, transmissive, tonemap, anti-alias), frame rate and checksum | 640 480 60 0 |
| `./bin/bench moving FILE MOTION [W H FRAMES WORKERS PREFIX]` | A moving camera with every pixel shaded and with pixels reused: both times, the saving, the lowest PSNR between them and the flicker of each. `MOTION` is `turn`, `strafe`, `fly` or `orbit`; `FILE` is a glTF file | 1280 720 24 0 |
| `./bin/bench present SCENE [COLS ROWS REPS]` | Encode time, bytes and checksum of one frame for each terminal encoder | 200 50 20 |
| `./bin/bench compare A.tga B.tga` | PSNR, largest channel difference and the share of pixels off by more than 2 | |

A `WORKERS` of `0` picks the default worker count here. `frame` draws three warm-up
frames first and advances animation by a sixtieth of a second a frame. `moving` needs at
least 3 frames; `PREFIX` writes the last frame of each run as `PREFIX-full.tga` and
`PREFIX-reused.tga`.

### Parts of the renderer

Each has a recipe of the same name that builds first, for example
`just pbr-profile 640 480 11 full`.

| Command | Measures | Defaults |
|---|---|---|
| `pbr-profile [W H REPS VARIANT WORKERS wait]` | PBR shading per material variant, with [checksums](perf-history.md#expected-checksums) | 640 480 11 all 0 |
| `raster-stages [W H REPS]` | Coverage, depth and interpolation of one triangle | 1920 1080 7 |
| `shade-only [COLUMNS W H REPS]` | Serial diffuse shading of a textured grid | 224 640 480 11 |
| `fetch [LAYOUT] [ORDER]` | Raw texel fetch from a 4096x4096 texture | All layouts, both orders |
| `scene [LAYOUT]` | Texture layouts on the sphere scene at 640x480 | All layouts |
| `scene-threads` | Serial against tiled with 1, 2, 4 and 8 threads, sphere scene | |
| `scene-stress [COLUMNS W H]` | The same on a dense grid | 224 1920 1080 |
| `scene-cull [COLUMNS W H TRIS_PER_CHUNK ONLY WORKERS WARMUPS]` | Chunk culling times and triangle counters | 500 1920 1080 128, all, 0 1 |
| `heap-aging [W H NODES SEED]` | Effect of a fragmented heap on scanning and drawing | 640 480 65536 681681 |
| `gltf FILE` | Model statistics, one frame's time at 640x480 on 4 threads, and checksum | |

- `VARIANT` is `all`, `direct`, `mr`, `normal`, `diffuse-ibl`, `specular-ibl`, `full`,
  `diffuse`, `diffuse-srgb`, `clearcoat`, `sheen` or `punctual`.
- In `pbr-profile` and `scene-cull`, a `WORKERS` of `0` renders serially.
- `LAYOUT` is `row-major`, `tiled4x4` or `morton`; `ORDER` is `sequential` or
  `shuffled`.
- `ONLY` is `clear-only`, `facing`, `facing-chunked`, `behind` or `behind-chunked`; an
  empty string runs all.

Invalid arguments exit with status 2, a failed run with status 1.

### Switches

Benchmarks read these environment variables. The on/off ones are off unless set, and
setting one to any value, even `0`, turns it on.

| Variable | Effect | Read by |
|---|---|---|
| `RASTER_SOFT_SHADOWS` | Soft shadows | `frame`, `moving`, `present` |
| `RASTER_OPENNESS` | Light with the studio and let models block its reflections | `frame`, `moving`, `present` |
| `RASTER_COARSE=C` | Shade coarsely up to contrast `C`; the window uses 0.1 | `frame`, `moving`, `present` |
| `RASTER_AA` | Anti-aliasing | `frame` |
| `RASTER_SSAA` | Draw supersampled and average down | `frame` |
| `RASTER_REUSE=C` | How far a colour may be off to be reused; 0.1 by default | `moving` |
| `RASTER_VIEW="x y z yaw pitch fov near far"` | The first view | `moving` |
| `RASTER_HDR` | Render to the float buffer | `pbr-profile` |
| `RASTER_NO_SHADOW` | No shadows | `pbr-profile` |
| `RASTER_PBR_DUMP_DIR=DIR` | Write each variant as a TGA into `DIR` | `pbr-profile` |
| `RASTER_HIZ` | Hierarchical depth culling | `pbr-profile`, `scene-threads`, `scene-stress`, `scene-cull`, `heap-aging`, `gltf` |
| `RASTER_NO_DEFERRED` | Forward instead of deferred shading | The same modes as `RASTER_HIZ` |

`RASTER_WORKERS` also applies wherever the default worker count is picked.

## Profiling

Profile the benchmark binary rather than the window: it runs the same frame code without
input, pacing or adaptive size. `bench frame` with enough frames keeps the load time
small against the drawing.

```sh
just bench
# Cycles and instructions, for comparing two builds:
perf stat ./bin/bench frame assets/models/DamagedHelmet.glb 1920 1080 300

# Where the time goes, with perf:
perf record --call-graph=dwarf ./bin/bench frame assets/models/DamagedHelmet.glb 1920 1080 300
perf report

# The same with samply, which opens the profile in a browser:
samply record ./bin/bench frame assets/models/DamagedHelmet.glb 1920 1080 300
```

For source lines in the report, build the benchmark with debug information:

```sh
sh scripts/native.sh
odin build src/bench -collection:src=src -out:bin/bench -o:speed -microarch:x86-64-v3 -debug
```

`just bench` does not rebuild over this binary until a source file changes, so run
`just clean` to get the plain build back.

To sample only the shading of one variant, without loading or warm-up, let `pbr-profile`
pause and attach to it:

```sh
./bin/bench pbr-profile 640 480 2000 full 0 wait
# after "pbr-profile ready", in another terminal:
perf record --call-graph=dwarf -p "$(pgrep -n bench)"
# then press Enter in the first terminal
```

Prefer cycle counts over times when the machine is warm: cycles do not follow the clock
as it drops.
