# Sample model collection (detailed visual/regression tests)

Real-world glTF models used to exercise `assets.load_gltf`, the tiled PBR
app path (`--gltf`), the terminal presenter, and HDR tonemapping beyond
the tiny in-repo `triangle.gltf` fixture. Binaries live in
`assets/models/` and are **gitignored** (third-party assets,
~35 MB total); materialize or refresh them with:

```sh
just fetch-models        # or: sh scripts/fetch-sample-models.sh [dir]
```

The fetch script verifies each file's SHA-256 after download and skips
files that already match. Source: the KhronosGroup glTF Sample Models
repository (`2.0/<Name>/glTF-Binary/<Name>.glb`). Licenses are per-model
upstream (e.g. DamagedHelmet is CC BY-NC per its upstream README) — keep
attribution when redistributing; nothing here is committed to this repo.

## Catalog (measured 2026-12-19)

Bench stats from `just gltf <file>` (diffuse shading, 640×480, bounding
camera). App status from `./bin/raster --terminal --gltf <file> --frames 1`
(PBR tiled, HDR framebuffer + tonemap) and bench checksums are diffuse
checksums — app output differs by design (PBR).

| Model | File | Size | SHA-256 (short) | Verts | Tris | Bench checksum | App `--gltf` | Notes |
|---|---|---|---|---|---|---|---|---|
| DamagedHelmet | `DamagedHelmet.glb` | 3,773,916 | `a1e3b04de97b` | 14,556 | 15,452 | `f37340bba59e9cf7` | ✓ presented | Most detailed test: dark battle-worn helmet, base+MR+normal textures. Dark albedo — check terminal render isn't crushed to black. |
| BoomBox | `BoomBox.glb` | 10,945,640 | `84c32a396684` | 3,575 | 6,036 | `3c880f1f982c3279` | ✓ presented | Textured boombox (single material, base texture). Large download, small triangle count. |
| Duck | `Duck.glb` | 120,484 | `65bf938f54d6` | 2,399 | 4,212 | `29b9105ffa60f9db` | ✓ presented | Classic rubber duck; metallicFactor 0. Fastest load/render smoke test. |
| Lantern | `Lantern.glb` | 9,872,848 | `2d7ea69e1f4b` | 4,145 | 5,394 | `f7ed9f7adc6cf46a` | ✓ presented | Lantern with emissive part — emissive is ignored by the loader (renders lit only). Good HDR range check. |
| Avocado | `Avocado.glb` | 8,328,156 | `85ae91e60ed5` | 406 | 682 | `7dd85f6989f18370` | ✓ presented | Low-poly avocado; factors default (metallic/roughness 1.0 printed by bench). Framing regression case: whole fruit must sit inside the frame with margin (previously cropped). |
| BrainStem | `BrainStem.glb` | 3,194,848 | `ddda3a53b5c9` | 34,159 | 61,666 | `d55f3a0a3122ccdb` | ✓ presented (59 submeshes) | 59 primitives × 59 plain-factor materials, no textures. Renders as bind-pose T-pose figure (JOINTS/WEIGHTS ignored — skinning not implemented); per-part colors distinct, cross-part shadows correct (shadow map rendered once over all submeshes; bench ~36 ms vs ~52–73 ms when each submesh re-rendered its own shadow map). |

| VertexColorTest | `VertexColorTest.glb` | 26,220 | `58006bdcff80` | 72 | 36 | `5da62b2aefbf7366` | — | COLOR_0 fixture (Khronos sample): second mesh carries per-vertex colors multiplied into diffuse/PBR base color (checksum differs from pre-COLOR_0 baseline `dbc246227936ca32`). Alpha parsed and stored but unused (no blending). |

Loader subset reminder: multi-material scenes load as per-material
submeshes rendered through the tiled PBR path (serial PBR remains
single-material); static geometry only (skinning/animation ignored —
bind pose), COLOR_0 vertex colors (VEC3/VEC4; alpha parsed, unused),
no required extensions, PNG/JPEG textures. Models needing
more fail with `UnsupportedGltf` before any pixels are drawn — that is
the designed behavior, not a crash.

## Run them

```sh
just build && just bench

# SDL window (best visuals; mouse look, WASD, E/Q, ESC quits)
just run-gltf assets/models/DamagedHelmet.glb
./bin/raster --gltf assets/models/BoomBox.glb

# Terminal presenter (interactive; WASD/arrows, E/Q, ESC/Ctrl-C quits)
just run-terminal-gltf assets/models/Duck.glb

# Terminal still frame to a file (deterministic; byte-compare across runs)
./bin/raster --terminal --gltf assets/models/DamagedHelmet.glb --frames 1 > /tmp/helmet.ansi

# Bench diagnostic (stats + diffuse checksum, fast)
just gltf assets/models/Lantern.glb
```

Captured terminal frames can be decoded back to PNG for inspection
(80×24 fallback grid when stdout is piped; quadrant, half-block and
braille glyphs, cursor moves, and clears are understood):

```sh
just tools ansi-to-png /tmp/helmet.ansi /tmp/helmet.png 4
```

## Visual verification notes (2026-12-19 session)

- All five supported models: bench load + render succeed; app PBR
  terminal frames render (exit 0, `presented 1 frames`, half-block
  output 11–18 KB at 80×24 first frame, hundreds of distinct colors —
  nonblank).
- 80×24 ANSI decodes confirm centered, correctly framed subjects.
  After the terminal v2/framing fixes: the whole avocado (skin + pit)
  sits inside the frame with margin (previously cropped), and the
  helmet is centered with visible specular highlights. Bench checksums
  above changed vs the first session because bench/app framing now
  fits bounding-box corners at 85% of the frustum instead of the old
  sphere-radius guess — expected, not a regression.
- Higher-resolution pty captures (180-col typescript) truncated in
  this harness and were discarded — re-capture in a real terminal for
  detailed inspection: `stty cols 200 rows 60; ./bin/raster --terminal --gltf <file>`.
- SDL visual check was via dummy driver (`presented N frames`);
  interactive window inspection remains manual (checklist below).

## Manual testing checklist (interactive)

Prereqs: `just build && just bench` (or any `just run*` recipe, which
builds made-to-order). Controls — SDL: mouse look + WASD + E/Q up/down,
ESC quits. Terminal: WASD/arrows + E/Q, **mouse wheel dollies
forward/back**, ESC or Ctrl-C quits and must
restore the cursor and shell echo (type something afterwards; the
presenter uses the alternate screen, so your shell content reappears
underneath on exit — if the shell is left raw/hidden-cursor after a
hard kill, run `reset`).

Per model — SDL window first, then terminal spot-check:

- **DamagedHelmet** (`just run-gltf assets/models/DamagedHelmet.glb`):
  dark shell with a bright specular streak on the visor, chin-guard
  highlights, scratch/normal detail visible when zoomed (move forward
  with W). Terminal: centered silhouette, highlights not crushed to
  pure black.
- **BoomBox** (`just run-gltf assets/models/BoomBox.glb`): orange/dark
  body, speaker-grille texture, handle on top. Move close (W) — grille
  texture should resolve instead of smearing into blocks.
- **Duck** (`just run-terminal-gltf assets/models/Duck.glb`): yellow
  body, orange beak, black eye dot. Fastest sanity check; use it first
  after any presenter change.
- **Lantern** (`just run-gltf assets/models/Lantern.glb`): metal frame
  and glass; the emissive part does **not** glow (loader ignores
  emissive) — flat-lit glass is expected, not a bug.
- **Avocado** (`just run-gltf assets/models/Avocado.glb`): whole fruit
  inside the frame with margin (framing regression case), green skin
  gradient, brown pit. If the pit fills the screen, the framing fix
  has regressed.
- **BrainStem** (`./bin/raster --gltf assets/models/BrainStem.glb`): sculptural
  humanoid figure in T-pose (bind pose; skinning ignored) with distinct
  per-part colors (teal/gold/grey). Arms fully outstretched is expected.
- **VertexColorTest** (`just run-gltf assets/models/VertexColorTest.glb`):
  the colored mesh must show its per-vertex color modulation over the
  texture (flat primary-color panels); with vertex colors ignored it
  renders as plain textured panels instead.

Glyph modes: `--glyphs quad` (default) or `--glyphs half`
(`./bin/raster --terminal --glyphs half`, `just run-terminal --glyphs half`).
Press **`g`** while running to toggle between them live — useful for
A/B-ing terminals whose font rendering of block glyphs leaves thin
seams or slivers (half mode only uses space and ▀, which every terminal
aligns exactly).

Terminal presenter notes: output uses 2×2 quadrant-block glyphs
(▘▝▀▖▌▞▛ plus space) with the best two-color split per cell, i.e. twice
the horizontal detail of plain half-blocks; the render resolution tracks
the terminal size and its measured cell aspect (from the window's pixel
size), so the image fills the window without stretching and re-frames
itself on resize until you move the camera. Scrolling in the alternate
screen must never quit: wheel input arrives as SGR mouse events or
arrow keys (`ESC [ A` / `ESC O A`) and all are handled; only a lone
ESC, Ctrl-C quits. Automated regression: `just terminal-check` (pty
wheel/arrow storm, split sequences, resize, idle or running animation,
ESC quit) or `just terminal-check assets/models/DamagedHelmet.glb`.

Terminal resize exercise (any model, interactive terminal):

1. Launch `just run-terminal-gltf assets/models/DamagedHelmet.glb`.
2. Drag the window narrower, then wider, then shorter: the image must
   refit preserving aspect (letterbox bars, no stretching), recenter,
   and leave no stale glyphs from the previous size.
3. Shrink to a tiny size (e.g. 24×8): still a coarse-but-coherent
   image; grow back — full redraw, movement still responsive.
4. Stop moving for a few seconds: output should go quiet (idle frames
   are skipped, not re-emitted), then resume instantly on the next key.

Headless equivalents (no interactive terminal needed):

```sh
./bin/raster --terminal --gltf assets/models/Duck.glb --frames 1 > /tmp/a.out 2>/tmp/a.err
./bin/raster --terminal --gltf assets/models/Duck.glb --frames 1 > /tmp/b.out 2>/dev/null
cmp /tmp/a.out /tmp/b.out && echo deterministic
SDL_VIDEODRIVER=dummy ./bin/raster --gltf assets/models/DamagedHelmet.glb --frames 2
```
