# Sample model collection (detailed visual/regression tests)

Real-world glTF models used to exercise `gltf.load`, the tiled PBR
app path (`--gltf`), the terminal presenter, and HDR tonemapping beyond
the tiny in-repo `triangle.gltf` fixture. Binaries live in
`assets/models/` and are **gitignored** (third-party assets,
~36 MB total); materialize or refresh them with:

```sh
just fetch-models        # or: sh scripts/fetch-sample-models.sh [dir]
```

The fetch script verifies each file's SHA-256 after download and skips
files that already match. Source: the KhronosGroup glTF Sample Models
repository (`2.0/<Name>/glTF-Binary/<Name>.glb`). Licenses are per-model
upstream (e.g. DamagedHelmet is CC BY-NC per its upstream README) — keep
attribution when redistributing; nothing here is committed to this repo.

## Catalog (measured 2026-12-26)

Bench stats from `just gltf <file>` (diffuse shading, 640×480, bounding
camera). App status from `./bin/raster --terminal --gltf <file> --frames 1`
(PBR tiled, HDR framebuffer + tonemap) and bench checksums are diffuse
checksums — app output differs by design (PBR).

| Model | File | Size | SHA-256 (short) | Verts | Tris | Bench checksum | App `--gltf` | Notes |
|---|---|---|---|---|---|---|---|---|
| DamagedHelmet | `DamagedHelmet.glb` | 3,773,916 | `a1e3b04de97b` | 14,556 | 15,452 | `c566e6c7a273995a` | ✓ presented | Most detailed test: dark battle-worn helmet, base+MR+normal textures. Dark albedo — check terminal render isn't crushed to black. |
| BoomBox | `BoomBox.glb` | 10,945,640 | `84c32a396684` | 3,575 | 6,036 | `d4ad5ffa493e6376` | ✓ presented | Textured boombox (single material, base texture). Large download, small triangle count. |
| Duck | `Duck.glb` | 120,484 | `65bf938f54d6` | 2,399 | 4,212 | `7d9ce404c9bdbb71` | ✓ presented | Classic rubber duck; metallicFactor 0. Fastest load/render smoke test. |
| Lantern | `Lantern.glb` | 9,872,848 | `2d7ea69e1f4b` | 4,145 | 5,394 | `3ca87b9806d993ec` | ✓ presented | Lantern with emissive glass, which glows. Good HDR range check. |
| Avocado | `Avocado.glb` | 8,328,156 | `85ae91e60ed5` | 406 | 682 | `e10c089a09e7621b` | ✓ presented | Low-poly avocado; factors default (metallic/roughness 1.0 printed by bench). Framing regression case: whole fruit must sit inside the frame with margin (previously cropped). |
| BrainStem | `BrainStem.glb` | 3,194,848 | `ddda3a53b5c9` | 34,159 | 61,666 | `57d7fcb9dd239b5e` | ✓ presented (59 submeshes) | 59 primitives × 59 plain-factor materials, no textures. Skinned and animated; per-part colors distinct, parts shadow each other (one shadow map over all submeshes). |
| VertexColorTest | `VertexColorTest.glb` | 26,220 | `58006bdcff80` | 72 | 36 | `5da62b2aefbf7366` | ✓ presented | COLOR_0 fixture (Khronos sample): second mesh carries per-vertex colors multiplied into diffuse/PBR base color (checksum differs from pre-COLOR_0 baseline `dbc246227936ca32`). Alpha parsed and stored but unused (no blending). |

Loader subset reminder: multi-material scenes load as per-material
submeshes rendered through the tiled PBR path (serial PBR remains
single-material). Skinning, morph targets and node animation play;
emissive and alpha mask/blend are shaded; `COLOR_0` vertex colors
(VEC3/VEC4) are applied. A file may require only these extensions:

- `KHR_materials_clearcoat`
- `KHR_texture_transform`
- `KHR_materials_specular`
- `KHR_materials_unlit`
- `KHR_materials_sheen`
- `KHR_materials_anisotropy`
- `KHR_materials_iridescence`
- `KHR_materials_transmission`
- `KHR_materials_volume`
- `KHR_lights_punctual`
- `KHR_materials_variants`
- `KHR_materials_ior`
- `KHR_materials_emissive_strength`
- `KHR_mesh_quantization`
- `EXT_meshopt_compression`
- `EXT_texture_webp`

A file requiring any other extension fails with `UnsupportedGltf` before
any pixels are drawn — that is the designed behavior, not a crash. Draco
and KTX2/Basis textures do not load.

## Run them

```sh
just build && just bench

# Orbit viewer over every model above (press H for its controls)
just demo

# SDL window (mouse look, WASD, E/Q up/down, Tab next animation, ESC quits)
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
- **BoomBox** (`just run-gltf assets/models/BoomBox.glb`): black and
  silver body, cyan PLAY button, speaker grille, handle on top. Move
  close (W) — grille texture should resolve instead of smearing into
  blocks.
- **Duck** (`just run-terminal-gltf assets/models/Duck.glb`): yellow
  body, orange beak, black eye dot. Fastest sanity check; use it first
  after any presenter change.
- **Lantern** (`just run-gltf assets/models/Lantern.glb`): wooden post,
  metal frame, and lantern glass that glows (emissive).
- **Avocado** (`just run-gltf assets/models/Avocado.glb`): whole fruit
  inside the frame with margin (framing regression case), green skin
  gradient, brown pit. If the pit fills the screen, the framing fix
  has regressed.
- **BrainStem** (`./bin/raster --gltf assets/models/BrainStem.glb`):
  animated humanoid robot with distinct per-part colors (teal/gold/grey).
  It has one animation clip, so Tab restarts it.
- **VertexColorTest** (`just run-gltf assets/models/VertexColorTest.glb`):
  red, green and blue check marks in two rows above a "Sample pass"
  label.

Glyph modes: `--glyphs quad` (default), `--glyphs braille` or
`--glyphs half`
(`./bin/raster --terminal --glyphs half`, `just run-terminal --glyphs half`).
Press **`g`** while running to cycle quad → braille → half — useful for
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
SDL_VIDEO_DRIVER=dummy ./bin/raster --gltf assets/models/DamagedHelmet.glb --frames 2
```
