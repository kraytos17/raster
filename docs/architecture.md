# Architecture

This page describes how a frame is drawn, how the work is split over threads, what is
kept between frames, where each part of the code lives, and the rules that keep the
output reproducible. For what the pictures look like see [rendering.md](rendering.md),
and for what costs time see [performance.md](performance.md).

## Contents

- [One frame](#one-frame)
- [Stages](#stages)
- [Shading](#shading)
- [Drawing less on the move](#drawing-less-on-the-move)
- [Resting views](#resting-views)
- [Presentation](#presentation)
- [Threads](#threads)
- [Memory between frames](#memory-between-frames)
- [Source layout](#source-layout)
- [Engineering rules](#engineering-rules)

## One frame

```mermaid
flowchart TD
    A[Animate: skin and morph moving vertices] --> B[Shadow pass, if anything is animated]
    B --> C[Prepare triangles, in shares]
    C --> D[Bin into 16x16 tiles]
    D --> E[Per tile: order, resolve visibility, shade]
    E --> F[Backdrop and floor where nothing solid is, window only]
    F --> G[Ambient occlusion, if on]
    G --> H[Transmissive pass over a copy of the frame]
    H --> I[Blended pass]
    I --> J[Bloom, then tone map or resolve supersamples]
    J --> K[Anti-alias]
    K --> L[Present: SDL texture or terminal encoder]
```

`render.gltf_frame` runs the steps up to the blended pass. `scene.present` turns the
linear-light frame into display pixels, and the window or the terminal loop shows them.

The separate blended pass exists only when something has to go beneath the blended
surfaces: transmissive surfaces, ambient occlusion, the backdrop or reused pixels.
Otherwise blended triangles are drawn in the opaque pass, after everything else. The
debug views take their own path, which draws every surface as opaque.

## Stages

**Animation.** `gltf.apply_animation` rewrites the vertex ranges that move, from the
bind pose, in place. Other vertices are left alone.

**Shadows.** The sun's depth map is drawn when a model loads and again when the sun or
the material variant changes. A frame redraws it only if something is animated.

**Preparation and order.** The triangles of all draws of a pass form one list, cut into
contiguous shares: one per thread, or four per thread when there are many triangles, so
that uneven shares balance out. Each share is transformed, clipped in homogeneous space
and collected in its own list. Because shares are contiguous, the lists taken in order
keep the draw order, whatever the thread count. Draws are listed with solid surfaces
first and cut-outs after them, since testing alpha is slow and solid surfaces hide many
cut-out pixels.

**Culling.** Before the rest of the vertex stage, triangles are tested eight at a time
from their positions alone and dropped if they lie outside the view, face away or cover
no pixel centre. Dense models consist mostly of such triangles. Anything the clipper has
to decide is left to it. The tiled renderer can also reject whole chunks of triangles by
their bounding spheres; only the benchmarks build chunks.

**Binning.** A parallel counting sort collects, for each 16x16 tile, the references to
the triangles that touch it, in draw order.

**Tiles.** Threads claim tiles from an atomic counter. A tile is cleared, rasterized and
shaded by one thread, so no pixel needs a lock. Within a tile:

- A triangle farther than everything the tile already shows is skipped.
- Blended triangles sort to the end, farthest first, and are shaded as they are
  rasterized.
- Cut-outs have their alpha tested during rasterization and then join the solid surfaces.

A hierarchical depth test per tile exists as well. It is off in the application and can
be switched on in the benchmarks.

## Shading

**Deferred visibility.** Solid and cut-out triangles are first rasterized into a
tile-local visibility buffer that records which triangle each pixel shows. Only then are
the visible pixels interpolated and shaded, once each, however many surfaces cover them.
The result is bit-identical to shading during rasterization.

**Quads and SIMD.** Shading works on 2x2 quads, which give the texture derivatives that
select the mip level. Pixels of one quad that belong to different triangles keep their
own triangle's derivatives. Quads of one draw are collected in pairs and shaded as one
8-wide batch. A scalar version of the material shading is the reference that tests hold
the SIMD version to, bit for bit.

## Drawing less on the move

While the picture moves, the window trades some accuracy for frame rate. Which quality
setting allows what, and how the frame rate is paced, is in [viewer.md](viewer.md).

**Render resolution.** `resolution.Scaler` takes the median cost of recent frames and
picks the finest of its fixed scales whose predicted cost fits in 90% of the frame time.
With two sizes measured it separates the cost that grows with area from the cost that
does not.

**Levels of detail.** Static meshes of 2048 triangles or more get up to six simplified
index lists, each about half the one before, made by meshoptimizer when the model loads
and cached on disk. They share the full mesh's vertices. A moving frame uses the
coarsest level whose error stays within half a pixel.

**Pixel reuse.** While only the camera moves, the renderer keeps the colours and depths
of the last opaque pass. In every block of 2x2 quads one is shaded anew; the others take
their colours from the last frame, found there by their distance from the camera, unless
the shaded quad no longer looks as it did. The quad that is shaded changes from frame to
frame. Reuse needs a physically shaded, deferred frame with no blended surface in the
pass, and is off for animated models and debug views. Anything other than a camera
change calls `tiled.forget_history`.

**Coarse shading.** Where there is nothing to reuse, a quad that one draw covers whole
and that differs little from its neighbours is shaded at one pixel, and the other three
follow the gradient. Edges, detailed textures, highlights and shadow borders differ, so
they are shaded in full. The choice is made within the frame, so nothing lags behind.

## Resting views

The window draws a view at full size, with full meshes and every pixel shaded, once
nothing has moved for 80 ms (with a reduced quality setting, the size and coarse shading
stay as chosen). It then draws further images, each offset within a pixel, one per loop
iteration, and averages them in `framebuffer.Accumulator`: up to 16 with supersampling
on. From the fourth image on, the average fades in over the last frame. With
supersampling off, one anti-aliased image is made instead. A newly loaded still model is
supersampled in one go before it appears.

The backdrop is too smooth to show offsets within a pixel, so the first of these images
draws all of it into `backdrop.Cache`, and every image copies it to where no surface is.
The cache takes as much memory as the HDR plane.

A large resting image takes long, so these sharpening passes can be interrupted.
`tiled.interrupt_when` gives the executor a predicate, which the calling thread asks
between tiles (`execute_interruptible`, used by the tile pass and the backdrop). It
looks for events at most once a millisecond: a mouse button, the wheel, a key press, a
dropped file, a resize, quitting, and mouse motion in the free camera. Once it says
stop, no thread takes another tile, and the half-drawn image is left out of the average
and drawn again later. The events stay queued for the main loop.

The terminal has no accumulation: after 150 ms of rest it draws one full-size frame,
supersampled if asked for. See [terminal.md](terminal.md).

## Presentation

Tone mapping or supersample resolve, then anti-aliasing for frames that are not
supersampled, turn the float buffer into display pixels. The window uploads them to an
SDL streaming texture, draws the resting average over it while there is one, adds the
overlay and presents. It holds each moving picture for a whole number of display
refreshes, and asks for adaptive vertical sync so that a late frame is shown at once.

The terminal loop encodes the frame for the chosen protocol, using the same worker
threads for parts of the encoding, and writes it to standard output.

## Threads

`executor.Executor` holds a fixed set of worker threads that live as long as the
renderer. A dispatch is a number of tiles and a procedure; the calling thread works
alongside the others and returns when every tile is done. The thread count is chosen as
described in [command-line.md](command-line.md) and never exceeds 32.

Other threads do work outside the frame: the window loads models, pictures and materials
on a loader thread while the current model stays usable, and loading itself decodes
textures, simplifies meshes and works out where a model blocks reflections in parallel.

## Memory between frames

The renderer keeps its threads, per-share triangle lists, bins, shadow maps, reuse
history and post-processing buffers, and grows them only when a frame needs more. Short
lists that live for one frame come from the temporary allocator, which each loop
iteration frees. The window's supersampled buffer is the exception: only a model's first
picture and screenshots need it, so it is freed right after use.

## Source layout

Each directory under `src/` is one Odin package, imported through the `src:` collection.
Names do not repeat their package: `camera.Camera`, `framebuffer.init`, `tiled.draw`.

| Directory | Contents |
|---|---|
| `main/` | Entry point: parse arguments, load, run a mode |
| `app/cli/` | Command line parsing and validation |
| `app/scene/` | Asset loading and drawing one frame, for window and terminal |
| `app/window/` | State, main loop, input, drawing a frame, panels, timeline |
| `app/window/nav/` | Orbit and free cameras, picking a point under the pointer |
| `app/window/content/` | Models, asset lists, the sun, loading off the main thread; no SDL |
| `app/window/prefs/` | What can be chosen and the settings file |
| `app/window/pacing/` | Stage times, frame history, reports, frame pacing |
| `app/window/ui/` | Fonts, shapes, cards, the list, help, log and curve widgets |
| `app/desktop/` | Window setup: locale, application id, icon |
| `app/machine/` | CPU clock rate, temperature and throttling |
| `app/tty/` | Terminal loop, raw mode, protocol probing, output |
| `render/` | Frame orchestration for glTF and OBJ scenes |
| `render/anchor/` | The fixed scene and variants whose pixels are pinned |
| `tiled/` | Tile renderer, binning, deferred and coarse shading, reuse, shadow passes, debug views |
| `post/` | Ambient occlusion, bloom, tone mapping, anti-aliasing, accumulation, transmission capture |
| `executor/` | Persistent worker threads |
| `meshprep/` | Vertex stage, early discard and triangle preparation |
| `raster/` | Clipping, triangle setup, coverage, hierarchical depth |
| `shade/` | Per-pixel shading, scalar and SIMD |
| `pbr/` | BRDF and material math |
| `shadow/` | Shadow maps and soft filtering |
| `texture/` | Texture storage, mip chains, filtering |
| `environment/` | Lighting environments, their lookups, daylight |
| `environment/panorama/` | Lighting and backdrop maps made from a panorama |
| `environment/atmosphere/` | Model of a clear sky |
| `environment/radiance/` | `.hdr` decoder |
| `openness/` | Where a model blocks reflections of its surroundings |
| `framebuffer/` | Colour, depth and float planes; tone mapping, anti-aliasing, accumulation, PNG |
| `backdrop/` | Window scenery and floor |
| `color/` | sRGB conversion |
| `camera/` | Camera and framing |
| `resolution/` | Adaptive render size |
| `lod/` | Simplified versions of dense meshes and their cache |
| `logs/` | The log, to the terminal and a file |
| `catalogue/` | Lists of sample models and panoramas |
| `gltf/` | glTF loader and animation |
| `gltf/document/` | The parsed file: JSON, buffers, accessors, compressed views |
| `gltf/surface/` | Materials, their extensions and textures |
| `gltf/meshopt/` | Decoder of compressed buffer views |
| `gltf/draco/` | Binding of the Draco decoder |
| `mesh/` | Meshes, OBJ, grids, chunk bounds |
| `material/` | `.rmat` material files |
| `images/` | Image files as pixels, TGA included |
| `images/ktx2/`, `images/webp/` | Bindings of the decoders |
| `manifest/` | Text manifest parsing |
| `asset/` | Load error type |
| `term/cells/` | Character output with frame diffing |
| `term/kitty/` | Kitty graphics, including shared memory |
| `term/iterm2/` | iTerm2 inline images |
| `term/sixel/` | Sixel encoder |
| `term/input/` | Incremental key and mouse parser |
| `term/caps/` | Protocol detection |
| `term/escape/` | Escape sequence writing |
| `vmath/` | Vectors, matrices, fixed point |
| `wide/` | SIMD lane math |
| `bench/` | Benchmarks and framebuffer checksums |
| `tools/` | Entry point of the development tools |
| `tools/envmap/`, `tools/normalmap/` | Asset generators |
| `tools/inspect/` | Sample asset check |
| `tools/decode/` | Decoder of captured terminal output |
| `tools/termcheck/` | Terminal regression check |
| `tools/output/` | File writing for the tools |
| `tools/tables/` | Sample tables of the docs |

Outside `src/`, `native/` holds the C++ wrappers for the Draco and Basis Universal
libraries and the meshoptimizer simplifier. See [assets.md](assets.md) for `assets/`.

## Engineering rules

Changes are expected to follow these.

- **Determinism.** The same inputs give the same pixels for any thread count. SIMD and
  deferred paths keep the operation order of the scalar, forward ones and match them bit
  for bit.
- **No reciprocal shortcuts** where bits matter: write `x / len`, not `x * (1 / len)`,
  because rounding twice gives a different result.
- **Reductions are written out** in a fixed order; floating-point addition is not
  associative.
- **No allocation in the frame loop** once buffers have reached their size, apart from
  the temporary allocator.
- **Errors are values.** Loaders return a typed error and either a complete result or
  nothing.
- **Bad numbers are contained.** The clipper refuses non-finite vertices, culling tests
  keep what they cannot judge, and tone mapping turns non-finite colours into black.
- **Strict builds.** `just check` passes with all vet flags and warnings as errors; see
  [development.md](development.md).
