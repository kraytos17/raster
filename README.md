# raster

A real-time 3D renderer that runs entirely on the CPU, written in Odin.

It loads glTF models with physically based materials, animation and shadows,
and draws them into an SDL3 window or a plain terminal. No GPU, no graphics API, no third-party rendering code: transforms,
clipping, rasterization, texture filtering, lighting, tone mapping and
anti-aliasing are all implemented here, with SIMD and a tiled multi-threaded
pipeline. SDL puts the finished pixels on the screen, and SDL_ttf draws the
window's overlay text.

[![CI](https://github.com/kraytos17/raster/actions/workflows/ci.yml/badge.svg)](https://github.com/kraytos17/raster/actions/workflows/ci.yml)

---

## Contents

- [Highlights](#highlights)
- [Quick start](#quick-start)
- [Requirements](#requirements)
- [The two ways to run it](#the-two-ways-to-run-it)
  - [Window](#window)
  - [Terminal](#terminal)
- [Command line reference](#command-line-reference)
- [Environment variables](#environment-variables)
- [Log](#log)
- [Rendering features](#rendering-features)
- [glTF support](#gltf-support)
- [How a frame is drawn](#how-a-frame-is-drawn)
- [Performance](#performance)
- [Source layout](#source-layout)
- [Development](#development)
- [Benchmarks and profiling](#benchmarks-and-profiling)
- [Assets and tools](#assets-and-tools)
- [Engineering rules](#engineering-rules)
- [Limitations](#limitations)
- [Troubleshooting](#troubleshooting)
- [License](#license)

---

## Highlights

| Area | What it does |
|---|---|
| **Materials** | Metallic-roughness PBR with normal, occlusion and emissive maps, clearcoat, sheen, specular, IOR, anisotropy, iridescence, transmission, volume and unlit |
| **Lighting** | A sun with shadows, up to 8 further directional, point and spot lights, image-based lighting from an environment map |
| **Shadows** | Soft filtered shadows from a map fitted to the scene, including holes for cut-out and see-through surfaces |
| **Transparency** | Alpha cut-outs, alpha blending sorted back to front, screen-space transmission |
| **Animation** | Skinning, morph targets and node animation, with step, linear and cubic spline interpolation |
| **Image quality** | Perspective-correct interpolation, trilinear and anisotropic filtering, linear-light HDR, ACES tone mapping, edge anti-aliasing, 4x supersampling |
| **Speed** | Tile-based multi-threading, tile-local deferred shading, 8-wide SIMD shading, chunk frustum culling, adaptive render resolution |
| **Terminal output** | Kitty graphics (PNG or shared memory), iTerm2 inline images, Sixel, or true-colour block and braille characters that work anywhere |
| **Tooling** | A viewer with debug views, benchmarks with framebuffer checksums, a terminal regression check in a real pty |

---

## Quick start

```sh
git clone git@github.com:kraytos17/raster.git
cd raster
just doctor     # check the toolchain and the shared libraries
just run        # build, fetch the core sample models, open the window
```

For much more to look at, about 655 MB of further models, lighting panoramas
and materials (listed in [docs/sample-models.md](docs/sample-models.md)):

```sh
just fetch-showcase
just run        # ← → change model, N changes panorama, Y material
```

Without the sample models, the window opens on a test sphere. Other ways in:

```sh
just run-gltf assets/models/triangle.gltf       # window, a glTF file
just run-terminal                               # the built-in scene in your terminal
```

Run everything from the repository root: asset paths are relative to it.

---

## Requirements

| Need | Details |
|---|---|
| **CPU** | x86-64-v3, that is AVX2 (Intel Haswell or AMD Excavator, and newer). An AVX-512 CPU can build with `just build x86-64-v4`, a few percent faster on some scenes; that binary crashes on older CPUs, so it is opt-in. |
| **OS** | Linux is developed and tested. See [Limitations](#limitations) for others. |
| **Odin** | A recent compiler on `PATH`, or point `ODIN_BIN` at one. CI uses `dev-2026-12a`. |
| **SDL3** | `libSDL3.so` |
| **SDL3_ttf** | `libSDL3_ttf.so`, for the window's overlay text |
| **libwebp** | `libwebp.so`, for WebP textures |
| **Draco** | `libdraco.so`, for compressed meshes |
| **Basis Universal** | `libbasisu_encoder.a` (linked statically) and `libzstd`, for KTX2 textures |
| **C++ compiler** | `clang`, which builds the decoder wrappers and links, and `lld` for link-time optimization |
| **just** | Optional. Every recipe is a short `odin` command you can run by hand. |
| **curl** | Only to download the sample models |

On Arch Linux:

```sh
sudo pacman -S --needed clang lld just sdl3 sdl3_ttf libwebp draco basis-universal git curl
```

`just doctor` prints the compiler version and checks the libraries.

Building by hand, without `just`:

```sh
mkdir -p bin
sh scripts/native.sh
odin build src/main -collection:src=src -out:bin/raster -o:speed -microarch:x86-64-v3
```

---

## The two ways to run it

### Window

```sh
just run
just run-gltf path/to/model.glb      # start on your own model
./bin/raster --size 1920x1080
```

An orbit viewer over every `.glb` in `assets/models`, and every folder there
holding a `.gltf` of the same name, with a backdrop, a floor
that catches shadows, and an on-screen overlay. The floor fades away when you
look from underneath. You can also drop a `.glb` or `.gltf` file onto the window;
it loads in the background while the current model stays on screen. Drop a
PNG, JPEG, WebP or TGA picture to see it on the model, or on the test sphere at
the end of the model list. A 360-degree panorama (a `.hdr`, or any picture
twice as wide as it is high) lights the model, which then stands in it; `-` and
`=` set its exposure and `I` reads the last picture the other way. `Backspace`
brings the model back as it was. `N` steps through the panoramas in
`assets/panoramas`, then returns to the studio lighting. `Y` does the
same with the materials in `assets/materials`: it shows the whole model, cut-outs
aside, in each of them.

The overlay shows the model and what to look at in it, what the picture is made
with (view, size, samples, light, material and so on), the most useful keys, and how
fast it goes: the frame rate now, on average and of the slowest hundredth, a graph
of the last 240 frames whose scale grows with the rate, up to 480 frames per second,
with the rate aimed for dashed, and the milliseconds each stage of a frame takes. `U` reduces it to
the frame rate alone, then hides it; a small window shows less. It scales with the
desktop's display scale, and is drawn anew ten times a second and when something is
changed, so it costs next to nothing. The window renders at the display's real
pixel density.

**Mouse**

| Input | Effect |
|---|---|
| Double-click | Turn around that point of the model, or around all of it again beside the model |
| Left drag | Orbit, all the way round in any direction, over the top and underneath. Within a building, look around |
| Right or middle drag | Pan |
| Wheel | Zoom |

**Animation.** A model with an animation has a bar at the bottom right: drag it to go to
any moment, or click above it to pause. Another model starts playing at normal speed.

**Free camera.** `C` leaves the orbit and flies, into and through the model. The
mouse is captured and looks around, `W` `A` `S` `D` move level with the ground,
`Q` and `E` go down and up, and `C` or `Esc` returns to the orbit. `Shift` is four times
as fast and the wheel sets the speed. While flying, those letters only move.

**List.** `Enter` opens a list of the models with their sections. Typing keeps those that
have every word in their name, description or section; the arrows, `Page Up` and
`Page Down`, the wheel or the pointer select, and `Enter` or a click shows the choice.
`Tab` or `←` `→` go on to the panoramas and the materials, `Esc` closes it. The view beside
the list can still be turned with the mouse.

**Keyboard**

| Key | Effect |
|---|---|
| `Enter` | List of models; `Tab` goes on to panoramas and materials |
| `←` `→` | Previous / next model |
| `C` | Free camera on / off |
| `↑` `↓` | Zoom |
| `1` | Final render |
| `2` | Clay: lighting only, no textures |
| `3` | Albedo |
| `4` | Normals |
| `5` | Roughness (green) and metalness (blue) |
| `6` | Wireframe |
| `7` | Depth |
| `B` | Backdrop: studio, sky (with light to match), night |
| `G` | Floor on / off. Off, a panorama is shown as if far away, without shadows |
| `[ ]` | Turn the sun, and a panorama with it; hold to keep turning |
| `,` / `.` | Lower / raise the sun, in a panorama's sky too |
| `K` | Soft / hard shadows |
| `E` | Environment lighting on / off |
| `M` | Quality: sharp at 30 frames per second, smooth at 60, fastest at 120, then a fixed 50 and 35 percent of each side, then always full |
| `A` | Anti-aliasing on / off |
| `O` | Ambient occlusion on / off (off by default: it costs frame time) |
| `L` | Bloom on / off: bright light bleeds into its surroundings (off by default) |
| `X` | Supersampling of a resting view |
| `N` | Next panorama from `assets/panoramas` |
| `-` / `=` | Exposure of the panorama |
| `I` | Read a dropped picture as a panorama, or back |
| `Backspace` | Remove a material, dropped picture or panorama |
| `Space` | Pause animation |
| `Tab` | Next animation clip |
| `Shift` `←` `→` | Step the animation by a thirtieth of a second, and pause it |
| `Page Up` / `Page Down` | Animation speed, from a tenth to four times |
| `V` | Next material variant |
| `Y` | Next material from `assets/materials`, then the model's own |
| `T` | Turntable |
| `R` | Reset the view |
| `P` | Save a PNG to `screenshots/`, without the overlay |
| `U` | Overlay: full, frame rate only, hidden |
| `F`, `F11` | Fullscreen |
| `H`, `F1` | Help |
| `J` | Latest messages of the log |
| `Esc` | Close the list, help or the log, leave the free camera, then quit |

The turntable starts five seconds after a model was opened or the camera last moved by
hand, easing up to speed while the resting picture fades away. Everything else, from the
overlay to another material, light or quality, leaves it turning; `Space` pauses only the
model's own animation.

While the picture moves, the window lowers the render
resolution only as far as needed to hold 30 frames per second, and not below 70
percent of each side, so that it stays sharp. Only a scene that would then run at less
than 15 goes down to 50 percent. `M` aims for 60 or 120
frames per second, going down to 35 percent, or fixes the size and coarser shading
by hand, also while the view rests. A frame that is late for the display is shown at
once where the display allows it, not a whole refresh later. Very dense meshes are simplified
while they move, by no more than half a pixel. The window draws in the background: until
a new picture is done, the last one is shifted to where the camera is by now, so that
moving stays smooth where drawing cannot keep up. Each is drawn for where the camera is
about to be. The frame rate shown counts the new
pictures. While only the camera moves, about half
of the solid surfaces keep their colours from the frame before; where there is none to
keep, smooth surfaces are shaded at one pixel in four. "Always full" shades solid
surfaces anew in every frame. The simplified meshes are kept in `raster-odin/lod` in your
cache directory (`~/.cache` by default, at most 512 MB), which can be deleted at
any time. Once the picture rests, full-resolution frames of the full
meshes, with every pixel shaded, are offset within a pixel and averaged one at a time,
up to 16 samples per pixel; the result fades in over the moving picture. No step
of this takes longer than an ordinary frame. A newly loaded model is
supersampled before it appears.

Quality, backdrop, floor, light, effects, overlay, turntable, flying speed and the size of
the window are kept for the next start, in `raster-odin/window.txt` in your configuration
directory (`~/.config` by default). Deleting the file goes back to the defaults. `--size`,
`--hard-shadows` and `--no-antialias` hold for one run only, and one with `--frames` neither
reads nor writes the file.

A window that cannot be seen (minimized, on another desktop or fully covered)
draws nothing until it is back.

### Terminal

```sh
just run-terminal
just run-terminal-gltf assets/models/DamagedHelmet.glb
./bin/raster --terminal --gltf model.glb --glyphs braille --fps 30
```

The renderer draws to standard output. The image follows the terminal's size and
true cell aspect ratio, and refits when you resize.

In a terminal that reports key releases (the kitty keyboard protocol: Ghostty,
kitty and others), the camera moves for as long as a key is held. Elsewhere it
moves one step for each press the terminal sends, so at the key repeat rate.

| Input | Effect |
|---|---|
| `W` `A` `S` `D`, arrow keys | Move |
| `E` / `Q` | Up / down |
| Mouse wheel | Dolly forward / back |
| `G` | Cycle glyphs: quadrant → braille → half |
| `Tab` | Next animation clip |
| `Esc`, `Ctrl-C` | Quit and restore the terminal |

#### Display protocols

The best available protocol is chosen in this order:

1. `--term-protocol`
2. `RASTER_TERM_PROTOCOL`
3. `TERM_PROGRAM`: iTerm and VS Code use iTerm2 images; WezTerm, Ghostty,
   kitty, Contour and Rio use kitty graphics
4. `TERM`: the same families, and `sixel` or `mlterm` for Sixel
5. Otherwise the terminal is asked whether it supports kitty graphics, and
   characters are used if it does not answer

| Protocol | How pixels travel |
|---|---|
| `kitty` | Shared memory when a probe succeeds (terminal on the same machine, not under tmux, input a terminal); otherwise chunked base64 PNG |
| `iterm2` | OSC 1337 inline PNG |
| `sixel` | Median-cut palette of up to 256 colours, ordered dithering, run-length encoded bands |
| `unicode` | 24-bit colour characters |

Under tmux, image sequences are wrapped in tmux passthrough. Where the terminal
supports synchronized output, each frame appears atomically.

With `kitty` and `iterm2`, frames are rendered at the terminal window's own pixel
size (up to 3840×2160), if the terminal reports it, so images are as sharp as in
the window. The other protocols, characters included, size the frame from the
number of cells.

#### Glyph modes (`unicode` protocol)

| `--glyphs` | Sub-pixels per cell | Notes |
|---|---|---|
| `quad` (default) | 2×2 | Best two-colour fit per cell |
| `braille` | 2×4 | Finest detail, dotted look |
| `half` | 1×2 | Only space and `▀`, safe with any font |

Only cells that changed are sent. A still scene produces no output at all.

#### Capturing terminal output

When output is not a terminal, an 80×24 grid is used, which makes captures
reproducible:

```sh
./bin/raster --terminal --gltf model.glb --frames 1 > frame.ansi
just tools ansi-to-png frame.ansi frame.png 4
```

---

## Command line reference

```text
raster [--terminal] [options]
```

| Option | Default | Meaning |
|---|---|---|
| `--gltf PATH` | first model (terminal: built-in scene) | Load a `.gltf` or `.glb` file |
| `--variant NAME\|INDEX` | file default | Select a material variant |
| `--terminal` | off | Draw in the terminal |
| `--size WIDTHxHEIGHT` | 1280x720 (terminal 640x480) | Window size in logical units, each side 32 to 8192 |
| `--fixed-resolution` | off | Never render below the output size |
| `--supersample` | off | Terminal images: four samples per pixel while the view is still. The window does this by default (`X`) |
| `--no-antialias` | off | Leave edges jagged |
| `--hard-shadows` | off | Single-sample shadows on a fixed-extent map |
| `--glyphs quad\|half\|braille` | `quad` | Characters used in the terminal |
| `--term-protocol kitty\|iterm2\|sixel\|unicode` | detected | Force a terminal protocol |
| `--fps N` | 60 | Terminal frame cap; `0` removes it |
| `--frames N` | 0 (no limit) | Exit after N frames |
| `--log LEVELS` | `warning` | What to print of the [log](#log) |
| `--log-file LEVELS` | `debug`, and what `--log` asks for | What to write to its file; `off` for no file |
| `--log-path PATH` | a new file for each run | Where to write it |
| `--` | | Ignored, so `just run -- --frames 2` works |

Unknown options and invalid values are rejected with a message. The program
exits with status 1 on any failure, during setup or while running, after
restoring the terminal.

**Render resolution.** When frames take too long, they are drawn at 92, 85, 78,
70, 60 or 50 percent of each side and scaled up. A view that has not changed for
150 ms is drawn at full size. The window, and a kitty-protocol terminal fed through
shared memory, such as a local Ghostty, stop at 70 percent unless the frame rate would
be less than half of what is asked for, as images are shown pixel for pixel; one sent
PNG images goes down to 50 for the full rate. Only the window's 60 and 120 frames per
second go down to 42 and 35.
`--fixed-resolution` keeps full size at a lower frame rate. Sixel output never
scales down.

**Supersampling** applies only to still views and does not apply to animating
models or to character output. It renders one supersampled frame, up to
3840×2160, at several times the cost of a normal one; the window builds its own up
gradually, as described above.

---

## Environment variables

| Variable | Effect |
|---|---|
| `RASTER_WORKERS` | Number of threads, at most 32. Defaults to the CPUs the process may use, as does `0` or an invalid value. |
| `RASTER_TERM_PROTOCOL` | `kitty`, `iterm2`, `sixel` or `unicode` |
| `RASTER_LOG`, `RASTER_LOG_FILE`, `RASTER_LOG_PATH` | As `--log`, `--log-file` and `--log-path`, which go first |
| `ODIN_BIN` | Odin compiler used by the `just` recipes |
| `TMUX`, `TERM`, `TERM_PROGRAM` | Read for terminal detection |

The windowed modes add `.UTF-8` to a locale that names no codeset (`en_IN`
becomes `en_IN.UTF-8`), for this process only; see
[Troubleshooting](#troubleshooting).

Benchmarks read their own switches; see
[Benchmarks and profiling](#benchmarks-and-profiling).

---

## Log

Every run writes what it does, and why something failed, to a file of its own in
`raster-odin/logs` in your state directory (`~/.local/state` by default). The last ten
stay, and `just log` shows the newest. Warnings and errors are printed as well, and shown
in the window, where `J` opens the latest messages; after a failure the program says where
the file is. A crash leaves a last line in it.

The levels are `trace` (every frame, pass and texture), `debug` (the reason behind an
error, and numbers once a second or once a load), `info`, `warning`, `error`, `fatal` and
`off`. One level counts for everything; `AREA=LEVEL` sets one area, and commas separate
several:

```sh
./bin/raster --log debug
./bin/raster --log render=trace
./bin/raster --log info,gltf=debug,sdl=off
```

The areas are `app`, `window`, `input`, `load`, `gltf`, `image`, `material`,
`environment`, `mesh`, `lod`, `render`, `shadow`, `scaler`, `terminal`, `machine` and
`sdl`. A line has the seconds since the start, the level, the area, the thread, the frame,
the message and the place in the source:

```text
    0.412903 DEBUG   gltf        loader              0  buffer 0: cannot read "models/a.bin": Not_Exist [doc.odin:142 resolve_buffers]
```

A file holds the names of your files and the program's arguments, is readable by you
alone, stays on your machine and takes only `info` and above from 64 MB on.

---

## Rendering features

### Materials

The base model is glTF metallic-roughness: a Cook-Torrance specular lobe with a
GGX distribution and height-correlated Smith visibility, over a diffuse term.

| Feature | Notes |
|---|---|
| Base colour, metallic-roughness | Factors and textures, multiplied by vertex colours |
| Normal mapping | Tangent space, per-vertex tangents |
| Occlusion, emissive | With emissive strength for values above 1 |
| Clearcoat | A second dielectric lobe that attenuates the base |
| Sheen | Cloth-like retroreflective lobe |
| Specular and IOR | Dielectric reflectance control |
| Anisotropy | Stretched GGX with rotation and direction map |
| Iridescence | Thin-film interference with a thickness map |
| Transmission and volume | Screen-space refraction of what is behind, with attenuation |
| Unlit | Base colour only |
| Two UV sets, texture transforms | Per texture slot |
| Double-sided | Back faces get flipped normals. A model that all faces one way, like a sheet, always shows them |
| Variants | Switchable material sets |

### Lighting

- **Sun.** The first directional light in the file, or a default from above and
  in front. It casts the shadows.
- **Reflections indoors.** A model hides the surroundings from its own reflections, so
  glossy surfaces inside a building do not mirror the studio lights outside. This is
  worked out for still models as they load; cut-outs, glass and animated models hide
  nothing.
- **A panorama's sun.** The strongest light of a panorama takes the place of the
  model's sun, with its direction, colour, strength and size, and is taken out of
  the surroundings so that it does not light twice. A lamp or window too large for
  a highlight stays in the reflections. A panorama without a light that stands out
  lights from all around, without a cast shadow.
- **Standing in a panorama.** Its ground is laid on the floor, as if it had been
  taken from two model radii above the model, and the rest stands around the model
  at a distance, so the model stands on the photographed ground and casts its shadows
  there. Walls close to where the picture was taken bend a little where they meet
  the ground.
- **Moving a panorama's sun.** Turning it turns the whole panorama: picture,
  reflections and light stay in step. Raising it moves the sun and its glow across
  the sky and the reflections, and fills in the sky where it was. A lamp or window
  too large to be taken out of the reflections also stays in the picture: only its
  light rises.
- **Daylight.** Under an open sky, the colours of the sky, the sun and the light on
  the model follow the sun's height: golden near the horizon, white and blue high
  up. The photographed sky is scaled by how much a modelled one changes, after
  [Hillaire 2020](https://sebh.github.io/publications/egsr2020.pdf), so its clouds
  stay. The exposure makes up for part of the loss of light, so an evening is darker
  than noon but not black. A panorama counts as an open sky if it has a small sun
  under blue light from overhead; lamps in a studio change nothing.
- **Exposure.** A panorama is exposed for its sky, or for what its sun lights if
  that would come out too bright. `-` and `=` change it from there.
- **Punctual lights.** Up to eight further directional, point and spot lights
  from `KHR_lights_punctual`, shaded alongside the sun.
- **Image-based lighting.** An octahedral environment map with a
  cosine-convolved irradiance map and a GGX-prefiltered mip chain, combined with
  a split-sum approximation of the BRDF integral.
- **Studio.** Without a panorama, models are lit by softboxes in a dark room: a key
  light in front, a weaker fill, two narrow lights from behind that draw the edges
  of a model, and one overhead. The maps are HDR, so the boxes show as highlights.

### Shadows

The default **soft shadows** render a 512×512 depth map of a cube fitted around
every caster. A block summary of the map lets fully lit and fully shadowed areas
skip the filter; elsewhere texels are compared against the receiver's plane and
averaged with a tent filter. The cube changes size in coarse steps and moves in
whole texels, so shadow edges do not crawl during animation. Edges are sharp where
an object touches what it shadows and soften with the distance, faster under a
large lamp than under the sun. On the floor, a panorama's shadow is as dark, and
takes the tint, that its sky leaves in it.

`--hard-shadows` uses one sample from a 1024×1024 map with a fixed extent.

Cut-out materials cast shadows with holes. Blended materials cast only where
they are at least half opaque.

### Transparency

- **Mask** pixels below the cutoff write neither colour nor depth.
- **Blend** surfaces are tested against depth but do not write it, and are drawn
  after everything else, farthest triangle first.
- **Transmission** samples a mipmapped copy of the frame behind the surface.
  Blended surfaces are composited over it.

### Image quality

- **Interpolation** is perspective-correct.
- **Coverage** uses 28.4 sub-pixel coordinates, 64-bit edge functions and the
  top-left fill rule, so shared edges have neither gaps nor double hits.
- **Depth** is reverse-Z.
- **Texture filtering** is trilinear with box-filtered mip chains, averaged in
  linear light for sRGB textures, and anisotropic up to 16x where a sampler asks
  for it. Textures can be stored row-major, in 4×4 tiles or in Morton order.
- **Colour** is computed in linear light in a float buffer, tone mapped with a
  fitted ACES curve and encoded to sRGB.
- **Anti-aliasing** is a post-process that finds luminance edges in the finished
  image and blends along them.
- **Supersampling** draws at twice the width and height and averages the four
  samples after tone mapping, in the light the display emits.

### Debug views

Albedo, normals, roughness and metalness, wireframe and depth come from the same
preparation, binning and visibility passes as the shaded frame, so they show
exactly what the shading sees. Clay is the normal shading with every material
replaced by a neutral one.

---

## glTF support

**Containers and data**

- `.gltf` with external or `data:` URI buffers, and binary `.glb`
- Sparse accessors and quantized attributes (`KHR_mesh_quantization`)
- `EXT_meshopt_compression`, decoded by a built-in decoder
- `KHR_draco_mesh_compression`, triangle lists, decoded by libdraco
- PNG, JPEG, WebP (`EXT_texture_webp`) and KTX2 (`KHR_texture_basisu`) images,
  decoded and mip-mapped on several threads. Mip levels stored in KTX2 files are
  rebuilt from the finest one

**Scene**

- Node hierarchies with matrices or translation, rotation and scale
- Perspective cameras
- Punctual lights
- Multiple materials, drawn as separate submeshes

**Geometry**

- Triangles, triangle strips and fans, points, lines, line strips and loops
- Positions, normals, tangents, two UV sets, vertex colours, joints and weights

**Animation**

- Skeletal skinning, morph targets and node transforms
- `STEP`, `LINEAR` and `CUBICSPLINE` interpolation
- Multiple clips

**Extensions**

A file may *require* only these; requiring anything else fails the load with
`UnsupportedGltf` before anything is drawn.

```text
KHR_materials_clearcoat        KHR_materials_transmission
KHR_materials_specular         KHR_materials_volume
KHR_materials_ior              KHR_materials_unlit
KHR_materials_sheen            KHR_materials_variants
KHR_materials_anisotropy       KHR_materials_emissive_strength
KHR_materials_iridescence      KHR_lights_punctual
KHR_texture_transform          KHR_mesh_quantization
EXT_meshopt_compression        EXT_texture_webp
KHR_draco_mesh_compression     KHR_texture_basisu
```

Loading is all or nothing: a malformed or unsupported file yields a typed error,
never a partial model. [`docs/sample-models.md`](docs/sample-models.md) lists
the sample models and what to look for in each.

---

## How a frame is drawn

```mermaid
flowchart TD
    C[Backdrop and floor, window only] --> A[Animate: skin and morph moving vertices]
    A --> B[Shadow pass: depth from the sun]
    B --> D[Cull chunks against the frustum]
    D --> E[Prepare: transform, clip, set up triangles, per thread]
    E --> F[Bin triangles into 16x16 tiles]
    F --> G[Per tile: sort blended, resolve visibility, shade]
    G --> H[Tone map or resolve supersamples]
    H --> I[Anti-alias]
    I --> J[Present: SDL texture or terminal encoder]
```

1. **Animation** rewrites only the vertex ranges that move, from the bind pose.
2. **Shadows** are redrawn when geometry moves, the sun turns or the material
   variant changes; otherwise the previous map is reused.
3. **Culling** tests precomputed bounding spheres of triangle chunks against the
   clip planes.
4. **Preparation** splits the triangle list into contiguous slices, one per
   thread. Each thread transforms, clips in homogeneous space and builds edge
   setups. Because the slices are contiguous, joining them preserves draw order,
   and output does not depend on the thread count.
5. **Binning** is a parallel counting sort of triangle references into screen
   tiles.
6. **Tiles** are claimed by threads from an atomic counter. No two threads touch
   the same pixel, so no locks are needed.
   - Opaque triangles go through a tile-local visibility buffer: depth is
     resolved first, then only the visible pixels are shaded.
   - Cut-outs come after solid surfaces, which hide many of them. Their alpha is
     tested as they are rasterized, and what shows is shaded with the rest.
   - Blended triangles are shaded as they are rasterized, farthest first.
   - The backdrop is drawn last, only where no surface hides it.
   - Transmissive surfaces form a later pass over a copy of the frame.
7. **Shading** works on 2×2 quads, which give the texture derivatives for mip
   selection. Two quads fill one 8-wide SIMD batch that stays in vector registers
   from texture fetch to framebuffer. Unlit, anisotropic, iridescent and
   transmissive materials use a scalar path that computes the same results.

The renderer keeps its threads, bins and scratch buffers between frames.

A conservative hierarchical depth test can also reject hidden triangles per
tile. It is off in the application and can be switched on in the benchmarks.

---

## Performance

Frame rates depend heavily on the CPU, the model and the resolution. For scale,
on an Intel i5-11320H (8 threads), in the window at full resolution without
supersampling, measured headless:

| Model | Triangles | 1280×720 | 2176×1224 | 3840×2160 |
|---|---|---|---|---|
| DamagedHelmet | 15,452 | 121 fps | 49 fps | 19 fps |
| BrainStem (animated) | 61,666 | 106 fps | 60 fps | 25 fps |

Cost is mostly per pixel, which is why the render resolution adapts.
Optimisations that were tried, including those that did not pay off, are recorded
with measurements in [`docs/perf-history.md`](docs/perf-history.md).

---

## Source layout

Each directory is one Odin package, imported through the `src:` collection.
Names do not repeat their package: `camera.Camera`, `framebuffer.init`,
`tiled.draw`.

```text
src/
  main/              entry point: parse arguments, load, run a mode
  app/
    cli/             command line parsing and validation
    scene/           asset loading and drawing one frame, for window and terminal
    window/          orbit and free cameras, input, overlay, fonts
    desktop/         shared window setup: locale, application id, icon
    machine/         clock rate, temperature and heat throttling of the CPU
    tty/             terminal loop, raw mode, protocol probing, output

  render/            frame orchestration for glTF and OBJ scenes
  tiled/             multi-threaded tile renderer, shadow passes, debug views
  meshprep/          vertex stage, clipping and triangle preparation
  raster/            clipping, triangle setup, coverage, hierarchical depth
  shade/             per-pixel shading, scalar and SIMD
  pbr/               BRDF and material math
  shadow/            shadow maps and soft filtering
  texture/           texture storage, mip chains, filtering
  environment/       octahedral lighting environments
  framebuffer/       colour, depth and HDR planes; tone mapping, anti-aliasing, PNG
  backdrop/          window scenery and floor
  color/             sRGB conversion
  camera/            camera and framing
  resolution/        adaptive render size
  lod/               simplified versions of dense meshes
  executor/          persistent worker threads
  logs/              what a run tells about itself, to the terminal and a file

  gltf/              glTF loader (webp/, draco/ and ktx2/ bind the decoders)
  mesh/              meshes, OBJ, grids, chunk bounds
  material/          .rmat material files
  images/            PNG, JPEG, WebP and KTX2 files as pixels
  manifest/          text manifest parsing
  targa/             TGA images
  asset/             load error type

  term/
    cells/           character output with frame diffing
    kitty/           kitty graphics, including shared memory
    iterm2/          iTerm2 inline images
    sixel/           Sixel encoder
    input/           incremental key and mouse parser
    caps/            protocol detection
    sgr/             fast escape sequence writing

  vmath/             vectors, matrices, fixed point
  wide/              SIMD lane math

  bench/             benchmarks and framebuffer checksums
  tools/             asset generators, ANSI decoder, terminal check

assets/              fonts, a material, test models, textures
native/              C wrappers for the Draco and Basis Universal C++ libraries,
                     and the simplifier of meshoptimizer
docs/                performance record and sample model catalogue
scripts/             native wrapper build, asset manifests and download, git hook install
.githooks/           pre-commit check
.github/workflows/   CI
```

---

## Development

### Recipes

| Command | What it does |
|---|---|
| `just build [microarch]` | Build `bin/raster` with link-time optimization (about 13 s); does nothing if it is current |
| `just release [microarch]` | Build `bin/raster` as one unit, a few percent faster to run (about 22 s) |
| `just dev [ARGS]` | Compile unoptimized in about 2 s and run; renders several times slower |
| `just bench [microarch]` | Build `bin/bench` |
| `just build-tools [microarch]` | Build `bin/tools` |
| `just check` | Type-check and vet every package in parallel, warnings as errors |
| `just test` | Run every package's tests in parallel |
| `just test-one PKG` | Test one package, for example `just test-one term/cells` |
| `just verify` | `check`, `test` and all three builds |
| `just smoke` | Headless frames in the terminal and the benchmark loader |
| `just terminal-check [MODEL]` | Drive the terminal mode in a real pty |
| `just doctor` | Check compiler and libraries |
| `just fetch-models` | Download the core sample models |
| `just fetch-showcase` | Download the showcase models and panoramas too |
| `just check-assets` | Check that every sample asset is there, is the one listed, and loads |
| `just gen-assets` | Regenerate committed textures |
| `just catalogue` | Rewrite the tables of `docs/sample-models.md` from the catalogue |
| `just hooks-install` | Enable the pre-commit hook |
| `just clean` | Remove `bin/` |

`just` alone lists everything.

### Testing

Over 400 tests sit next to the code they cover, in `*_test.odin` files. They
include:

- **Equivalence tests:** SIMD shading against the scalar path, tiled against
  serial, deferred against forward, different thread counts against each other,
  bit for bit.
- **Checksum tests:** pinned framebuffers for reference scenes.
- **Format tests:** glTF edge cases, meshopt streams, TGA round trips.
- **Terminal tests:** encoders, the input parser, frame diffing.

`just terminal-check` runs the built program in a pseudo-terminal once per
protocol. It checks the framing of each protocol, that bursts of scroll and
arrow input never quit, that a resize redraws, that an idle still scene emits
nothing, and that `Esc` quits and restores the terminal.

To open a window without a display:

```sh
SDL_VIDEO_DRIVER=dummy ./bin/raster --frames 2
```

### Continuous integration

Pushes to `main` and pull requests that change code run two jobs in an Arch
Linux container with a checksum-pinned Odin release. One runs `doctor`, `check`
and `test`. The other builds the app, benchmarks and tools, then runs `smoke`,
`terminal-check` and a window loop under SDL's dummy driver.

### Pre-commit hook

`just hooks-install` points git at `.githooks`. The hook rejects whitespace
errors and runs `odin check` on the packages with staged changes. It does not run
tests.

---

## Benchmarks and profiling

```sh
just bench
```

| Command | Measures |
|---|---|
| `just pbr-profile [W H REPS VARIANT WORKERS wait]` | PBR shading per material variant, with framebuffer checksums |
| `just raster-stages [W H REPS]` | Coverage, depth and interpolation in isolation |
| `just shade-only [COLUMNS W H REPS]` | Full-scene diffuse shading |
| `just fetch [LAYOUT] [ORDER]` | Raw texel fetch per texture layout |
| `just scene [LAYOUT]` | Texture layouts on a real scene |
| `just scene-threads` | Serial against tiled scaling |
| `just scene-stress [COLUMNS W H]` | Scaling on a dense grid |
| `just scene-cull [COLUMNS W H TRIS_PER_CHUNK ONLY WORKERS WARMUPS]` | Chunk culling |
| `just heap-aging [W H NODES SEED]` | Effect of a fragmented heap |
| `just gltf FILE` | Load statistics, frame time and checksum for a model |
| `./bin/bench frame SCENE [W H FRAMES WORKERS DUMP]` | Whole application frames, stage by stage |
| `./bin/bench moving FILE MOTION [W H FRAMES WORKERS DUMP]` | A moving camera with and without reused pixels: time, difference and flicker. `MOTION` is `turn`, `strafe`, `fly` or `orbit` |
| `./bin/bench present SCENE [COLS ROWS REPS]` | Encode cost of each terminal protocol |
| `./bin/bench compare A.tga B.tga` | Visual difference between two images |

`LAYOUT` is `row-major`, `tiled4x4` or `morton`; `ORDER` is `sequential` or
`shuffled`. `WORKERS` of `0` renders serially, except in `frame`, where it picks
the default worker count. `wait` pauses before timing so a profiler can attach.
Invalid arguments exit with status 2; `./bin/bench` alone lists every mode.

Benchmark switches, all off unless set. Setting one to anything, even `0`,
turns it on:

| Variable | Effect |
|---|---|
| `RASTER_HDR` | Render to the float buffer |
| `RASTER_AA` | Apply anti-aliasing |
| `RASTER_SSAA` | Render supersampled |
| `RASTER_SOFT_SHADOWS` | Use soft shadows |
| `RASTER_OPENNESS` | Light `frame` and `moving` with the studio, and let models block its reflections |
| `RASTER_HIZ` | Enable hierarchical depth culling |
| `RASTER_NO_DEFERRED` | Disable deferred shading |
| `RASTER_NO_SHADOW` | Skip shadows in `pbr-profile` |
| `RASTER_PBR_DUMP_DIR` | Write rendered images there |

Unset these before comparing checksums. A change that is meant only to make
things faster must leave the checksums identical; the expected values are in
[`docs/perf-history.md`](docs/perf-history.md).

---

## Assets and tools

| Asset | Purpose |
|---|---|
| `assets/textures/studio*` | Default lighting: irradiance and eight prefiltered levels in HDR, and the `.ibl` manifest |
| `assets/textures/pbr_env*` | Light of an open sky, also used by tests and benchmarks |
| `assets/models/catalogue.txt` | Order, sections, first views and notes of the sample models |
| `assets/textures/pbr_*.tga` | Base colour, metallic-roughness and normal maps of the bundled PBR material |
| `assets/materials/*.rmat` | Text material descriptions; `pbr_demo` is for tests and benchmarks |
| `assets/panoramas.txt` | Order, exposure and height of the panoramas |
| `assets/models/*.obj`, `triangle.gltf` | Small test geometry |
| `assets/fonts/` | JetBrains Mono, built into the window |
| `assets/models/*.glb`, `assets/models/*/` | Sample models, downloaded and not committed |
| `assets/panoramas/`, `assets/textures/library/` | HDR panoramas and material textures, downloaded and not committed |

`just fetch-models` and `just fetch-showcase` download the files listed in
`scripts/assets-*.txt` and verify each against its pinned SHA-256.

```text
tools env-map [DIR]                     generate the environment maps
tools catalogue                         rewrite the model tables of the documentation
tools normal-map [DIR]                  generate the demo normal map
tools check-assets                      whether the sample assets are complete and load
tools ansi-to-png IN OUT [SCALE]        draw captured terminal output
tools terminal-check [MODEL]            pty regression check
```

Run them with `just tools COMMAND ...`.

### `.rmat` materials

One key per line, `#` starts a comment, texture paths are relative to the file:

```text
base_color 1.0 1.0 1.0
metallic 0.0
roughness 0.65
env_specular 1.0
base_color_texture ../textures/pbr_base.tga
metallic_roughness_texture ../textures/pbr_mr.tga
normal_map_texture ../textures/pbr_normal.tga
ibl_manifest ../textures/pbr_env.ibl
```

`clearcoat` and `clearcoat_roughness`, 0 to 1, lay a varnish over the surface.
`arm_texture` takes the place of `metallic_roughness_texture` where the map also holds
occlusion, in red; `metallic` and `roughness` then multiply it, so set both to 1.
`tiling` is how often the textures repeat across a model in the window. Textures may
be TGA, PNG, JPEG, WebP or KTX2.

---

## Engineering rules

These keep the output reproducible. Changes are expected to follow them.

- **Determinism.** The same input gives the same pixels for any thread count.
  SIMD paths keep the operation order of their scalar counterparts and match them
  bit for bit.
- **No reciprocal shortcuts** where bits matter: `x / len`, not `x * (1 / len)`,
  because rounding twice gives a different result.
- **Reductions are written out** in a fixed order; floating-point addition is not
  associative.
- **No allocation in the frame loop** once buffers have reached their size.
- **Errors are values.** Loaders return a typed error and either a complete
  result or nothing.
- **Bad numbers are contained.** Non-finite vertices, factors and colours are
  rejected or clamped, not propagated.
- **Strict builds.** `just check` must pass. It uses the same flags as the
  editor (`ols.json`), so among other things `do` is not allowed.

---

## Limitations

- **Platforms.** Linux is the supported platform. The terminal mode depends on
  POSIX `termios`, so the application does not build on Windows. macOS and BSD
  are untested.
- **Architecture.** x86-64 with AVX2 is assumed by the build recipes.
- **Threads.** At most 32 are used.
- **Transparency** is sorted per triangle: intersecting or cyclically
  overlapping blended triangles can composite wrongly.
- **Shadows** come from the sun only. Transmissive surfaces cast solid shadows,
  and blended ones have no partial-strength shadows.
- **Cameras** in files must be perspective.
- **Volume.** Refraction and absorption use the authored thickness along the
  ray, sampled from the frame on screen: what lies outside the view, or behind
  another transmissive surface, is not seen through the glass. Animated node
  scale does not change the thickness.
- **Compression.** Draco triangle strips are rejected, and textures are held
  uncompressed in memory, so KTX2 saves file size only.
- **Scope.** This is a viewer and renderer, not an engine: there is no scene
  editor, physics or asset pipeline.

---

## Troubleshooting

**Something fails, looks wrong or is slow**
Look into the [log](#log) of the run with `just log`.

**`xkbcommon: ERROR: [XKB-679] No Compose file for locale "xx_YY.ISO8859-1"`**
Your locale has no codeset, such as `LANG=en_IN`. The program repairs this for
itself. To fix it for every application, use the UTF-8 form, for example
`sudo localectl set-locale LANG=en_IN.UTF-8`, check your desktop's own locale
settings, and log in again.

**`missing libSDL3_ttf runtime`**
Install your distribution's SDL3_ttf package.

**`Illegal instruction`**
The binary was built for a newer CPU. Rebuild with plain `just build`.

**"could not load assets/..."**
Run from the repository root.

**The terminal is left in a bad state**
This should only happen if the process is killed outright. Run `reset`.

**The terminal image looks wrong**
Force a simpler protocol with `--term-protocol unicode`, then try
`--glyphs half`, which needs the least from your font.

**Frames are slow**
Use a smaller `--size`, `--no-antialias` or `--hard-shadows`, and leave
`--fixed-resolution` off.

---

## License

[MIT](LICENSE).

meshoptimizer, in `native/meshoptimizer`, is under the MIT license of its author.
JetBrains Mono is distributed under the SIL Open Font License
([`assets/fonts/OFL.txt`](assets/fonts/OFL.txt)). Downloaded sample models carry
their own licenses from the Khronos glTF Sample Models repository; they are not
part of this repository.
