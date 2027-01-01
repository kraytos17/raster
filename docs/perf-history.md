# Performance history and reference output

This page is the dated record of the renderer's optimisations: what was tried between 6
and 29 December 2026, what it measured, and what did not pay off. It also holds the
pinned framebuffer checksums that say what the renderer should draw. How the renderer
stays fast today, and how to run every benchmark, is in [performance.md](performance.md).

## Contents

- [Reproducing the numbers](#reproducing-the-numbers)
- [Expected checksums](#expected-checksums)
- [Methodology](#methodology)
- [Index by topic](#index-by-topic)
- [6 to 23 December 2026](#6-to-23-december-2026)
- [24 to 26 December 2026](#24-to-26-december-2026)
- [27 and 28 December 2026](#27-and-28-december-2026)
- [29 December 2026](#29-december-2026)

## Reproducing the numbers

```sh
just bench                                        # builds ./bin/bench
./bin/bench pbr-profile 640 480 11 all            # serial, all variants
./bin/bench pbr-profile 640 480 11 full 4         # tiled, 4 workers
./bin/bench pbr-profile 640 480 11 full 0 wait    # waits on stdin, to attach perf

# Dump every rendered variant as TGA:
RASTER_PBR_DUMP_DIR=/tmp/pbr-frames ./bin/bench pbr-profile 640 480 3 all
```

The dumps are named `pbr-<variant>-<WxH>.tga` and hold the pixels that the reported
checksum is computed over. The other modes and switches are listed in
[performance.md](performance.md#benchmarks).

## Expected checksums

Reference values at 640x480. They are the same for the serial renderer and for the tiled
renderer at any worker count. `src/render/gate_test.odin` pins the first eight, serial
and tiled; the last three are recorded here only.

| Variant | Checksum |
|---|---|
| direct only | `fe23087f57cbf7ea` |
| metallic-roughness only | `edc7cc941a2b1a3a` |
| normal map only | `e236de371151c24c` |
| diffuse IBL only | `06d88ad8d4a9f40a` |
| specular IBL only | `d13085f3304027ae` |
| full material | `33d387c69a034404` |
| diffuse baseline | `a67d2cd1c07d52a4` |
| diffuse with sRGB base | `7cd70c3b974807f5` |
| clearcoat | `acf82faebfc93d75` |
| sheen | `23a7596468c4aabb` |
| punctual lights | `6a48b5e40787881f` |

Different checksums mean the output changed: treat that as a regression until shown
otherwise. A change that moves them on purpose says why in its entry here.

Each variant binds one optional input at a time (`direct`, `mr`, `normal`,
`diffuse-ibl`, `specular-ibl`, `full`, plus the `diffuse` and `diffuse-srgb` controls),
so a visual change can be attributed to it.

## Methodology

1. Measure before optimising: binaries from the same session, alternating `perf stat`
   pairs, reporting cycles, instructions and checksums.
2. Keep output bit-identical, covered by scalar-equivalence tests and unchanged
   checksums. Where output must change, say how much and cover it with tests.
3. Record negative results too.

Checksums are exact: any pixel change anywhere in a frame changes them. Timings depend
on the host (this machine drifts about 20% between sessions), so compare them only
within one session. Figures in an entry describe the code as it was when they were
measured, and entries are in the order they were recorded.

## Index by topic

### Rasterizer, geometry and culling

| Entry | What was tried | Outcome |
|---|---|---|
| [Wider rasterizer, gathers and sRGB hoist](#wider-rasterizer-gathers-and-srgb-hoist) | 8-wide weights, factored gather addresses, hoisted sRGB branch | Full material about 96 to 65.5 ms |
| [Attribution after the first SIMD work](#attribution-after-the-first-simd-work) | Per-step cost, texture layout fetch costs | Mip-pair lane grouping rejected |
| [Chunk culling](#chunk-culling) | Chunk bounds, serial and tiled culling | Behind-camera chunks all rejected, facing output identical |
| [Triangle clipping and preparation](#triangle-clipping-and-preparation) | Caller-owned clip fan | About 11% on a scaled tiled test; tangent hoist reverted |
| [Tiled hierarchical-Z](#tiled-hierarchical-z-camera-pass) | Per-tile depth pyramid | 1-3% slower without occlusion; off by default |
| [Quads rasterized in SIMD lanes](#quads-rasterized-in-simd-lanes) | One edge vector per quad | BrainStem 23.78 to 17.69 ms at 1920x1080 |
| [Dense models and a sharp moving picture](#dense-models-and-a-sharp-moving-picture) | Early discard, finer shares, visibility buffer of 32 draws | Chess set 79.2 to 31.7 ms; Catmull-Rom scaling not built |
| [Simplified meshes while the picture moves](#simplified-meshes-while-the-picture-moves) | Index lists for moving frames | Chess set 26 to 33 fps; late scenery drawing dropped |
| [Each block of pixels shaded once](#each-block-of-pixels-shaded-once) | Shade a quad once, reject empty tiles | ToyCar -19% cycles; hierarchical Z dropped |
| [Hidden triangles cost less](#hidden-triangles-cost-less) | Late attribute fetch, farthest depth per tile, 76-byte triangles | CarConcept -20% cycles |

### Texture sampling

| Entry | What was tried | Outcome |
|---|---|---|
| [Near-integer mip blends](#near-integer-mip-blends-sample-one-level) | Sample one level within 1/32 | About 11% off `full`; output not bit-identical |
| [Normal maps and shared texel footprints](#normal-maps-and-shared-texel-footprints) | Load normal maps; share offsets | Normal maps cost 13-27%; sharing saves 5-9% |
| [Texture quads fetched and filtered in SIMD lanes](#texture-quads-fetched-and-filtered-in-simd-lanes) | `sample_bilinear4` | DamagedHelmet 32.34 to 28.05 ms; hardware gather no gain |
| [One texture lookup shared by a quad](#one-texture-lookup-shared-by-the-textures-of-a-quad) | One mip plan for textures of equal shape | DamagedHelmet -9.4% cycles; four alternatives no gain |
| [Edge smoothing and texture lookups](#edge-smoothing-and-texture-lookups) | Brightness strip, mip levels of four lanes together | CarConcept -8% cycles; one brightness plane dropped |
| [Texture prefetch](#texture-prefetch-negative) | Prefetch the paired quad | Negative: draw 8-21% slower |

### Shading

| Entry | What was tried | Outcome |
|---|---|---|
| [Four-lane SIMD helpers](#four-lane-simd-helpers) | `src/wide` helpers | Full material -16%; `-no-bounds-check` not adopted |
| [Triangle setup, shadow preparation and PBR shading](#triangle-setup-shadow-preparation-and-pbr-shading) | Per-draw material, four-lane core model | 12–16% and 10–15% on PBR-heavy frames |
| [Four-lane point and spot lights, clearcoat and sheen](#four-lane-point-and-spot-lights-clearcoat-and-sheen) | Extend `shade_pbr4` | `punctual` 86.56 to 75.55 ms serial |
| [Tiled deferred shading](#tiled-deferred-shading) | Tile-local G-buffer | First 15-17% slower, then +0.1% |
| [PBR quads shaded in SIMD lanes end to end](#pbr-quads-shaded-in-simd-lanes-end-to-end) | `store_pbr_quad4` | `full` 48.01 to 42.75 ms serial |
| [Attributes blended once per visible pixel](#attributes-blended-once-per-visible-pixel) | Deferred weights, blend at shade time | VertexColorTest 30.69 to 26.59 ms |
| [PBR pixels shaded two quads at a time](#pbr-pixels-shaded-two-quads-at-a-time) | Eight lanes | `full` 27.34 to 24.32 ms serial |
| [Diffuse pixels shaded two quads at a time](#diffuse-pixels-shaded-two-quads-at-a-time) | Same batch for diffuse | `obj` 19.34 to 15.70 ms |
| [Every material shaded in lanes](#every-material-shaded-in-lanes-packed-maps-read-once) | Lanes for all materials, packed maps once | UnlitTest 4.1x; vector `cos` dropped |

### Shadows, environment and image

| Entry | What was tried | Outcome |
|---|---|---|
| [HDR pipeline](#hdr-pipeline-float-buffer-aces-at-present) | Float buffer and ACES | New HDR checksums |
| [Environment lighting for glTF scenes](#environment-lighting-for-gltf-scenes) | IBL instead of flat ambient | Frames slower (DamagedHelmet 32.18 to 45.23 ms) |
| [Environment maps fold at their border](#environment-maps-fold-at-their-border) | `Octahedral` wrap | Streaks fixed, within about 2.5% |
| [Edge anti-aliasing](#edge-anti-aliasing) | FXAA-style filter | Outline PSNR up; filter at most 2.03 ms |
| [Soft shadows](#soft-shadows) | Fitted 512x512 map | Comparable cost, more on animation |
| [Shared mip levels and decoded environment maps](#shared-mip-levels-and-decoded-environment-maps) | `Environment_Map` | DamagedHelmet 42.93 to 34.49 ms |
| [Environment lookups and soft shadows four lanes at a time](#environment-lookups-and-soft-shadows-four-lanes-at-a-time) | Quad setup in lanes | VertexColorTest 46.45 to 40.53 ms; row weight change not kept |
| [Environment levels looked up in lanes](#environment-levels-looked-up-in-lanes-shadow-sums-reduced-together) | One slice for all levels | Up to -9.3% cycles; four alternatives no gain |
| [Fully lit points skip the soft-shadow filter](#fully-lit-points-skip-the-soft-shadow-filter) | Tilted planes per 8x8 block | `obj` -12.5% cycles; BrainStem +2.2% |
| [Tonemap and tile clearing](#tonemap-and-tile-clearing) | Branch-free threshold, skip clear tiles | Tonemap 2-5x faster |
| [Tonemapping eight pixels in lanes](#tonemapping-eight-pixels-in-lanes) | One table word per bucket, eight lanes | `obj` tonemap 2.14 to 1.40 ms |
| [Supersampling still views](#supersampling-still-views) | 2x width and height | Off by default; several times the frame cost |
| [Panorama backdrop](#panorama-backdrop) | Eight rays together; sharper map | Sky 11.2 to 4.1 ms |
| [Reflections blocked by the model](#reflections-blocked-by-the-model) | Openness grid | Up to +6%; diffuse dimming rejected |

### Moving pictures, resolution and responsiveness

| Entry | What was tried | Outcome |
|---|---|---|
| [Dynamic resolution](#dynamic-resolution) | Render below output size when slow | BrainStem 32.5 to 49.4 fps |
| [Smooth surfaces shaded coarsely in motion](#smooth-surfaces-shaded-coarsely-in-motion) | One pixel of a quad first | ToyCar -23% cycles; CarConcept +1% |
| [Interiors](#interiors-cut-outs-backdrop-and-size-control) | Cut-outs and backdrop later, faster size control | Sponza 5616 to 4407 million cycles at full size |
| [Pixels reused between frames](#pixels-reused-between-frames) | Keep colours while the camera moves | -25.5% to -31.8% in Sponza; smaller composed frames worse |
| [Input while sharpening](#input-while-sharpening) | Passes stop for input | Median 23 to 29 ms to the screen |
| [Even pacing and resting memory](#even-pacing-and-resting-memory) | Whole refreshes; free first-picture buffer | 45 fps evenly on 90 Hz; 793 to 563 MB |

### Terminal, loading, memory and builds

| Entry | What was tried | Outcome |
|---|---|---|
| [Optional x86-64-v4 build](#optional-x86-64-v4-build) | Microarchitecture parameter | Mostly small gains, opt-in |
| [Terminal cell encode](#terminal-cell-encode) | Box averages, glyph and digit tables | Duck quadrants 1.34 to 0.55 ms; PNG untouched |
| [Texture creation and mip building](#texture-creation-and-mip-building) | Hoisted layout math, sRGB table | DamagedHelmet load 442 to 232 ms |
| [Skinned animation in lanes](#skinned-animation-in-lanes-negative) | Skin eight vertices at a time | Negative: stage twice as slow |
| [Parallel texture build](#parallel-texture-build) | Up to eight threads | DamagedHelmet 254 to 110 ms |
| [Whole-program profile](#whole-program-profile) | Hot spots, allocations, four fixes | Terminal PNG 36 to 8.5 ms; spinning dropped |
| [Memory and loading](#memory-and-loading) | Trim, share images, smaller triangles, mesh cache | ABeautifulGame 1501 to 904 MB |

## 6 to 23 December 2026

### Four-lane SIMD helpers

**Change.** `src/wide` holds four-lane helpers that keep the scalar operation order in
every lane: bilinear blend, trilinear mix, bilinear coordinates, tangent-space
perturbation, IBL reflection, octahedral mapping and DFG, diffuse light, and sRGB
quantise and pack. Each has a scalar-against-vector test.

**Result** (full material, 640x480):

| Change | Measured effect (full material, 640x480) |
|---|---|
| RGB quad gathers, blends and mips over lanes, and the PBR IBL block | about 96 to 80 ms (-16%), 3/3 rounds |
| Packed quads and diffuse light and pack | diffuse baseline about 21.9 to 19.6 ms (-10%), 3/3 rounds |
| `-no-bounds-check` trial | only about -4%; not adopted |

**Not kept.** `-no-bounds-check`.

### Wider rasterizer, gathers and sRGB hoist

**Problem.** Time needed attributing: `bench raster-stages` and `bench shade-only` were
added first.

**Result**, with 5 alternating `perf stat` pairs each:

| Change | Measured effect |
|---|---|
| 8-wide barycentric weights and paired-quad walk | cycles neutral (median -0.4%), instructions +0.7%; kept |
| Tiled gather addresses factored into per-axis offsets | cycles -11.5%, 5/5 pairs; instructions -19.7% |
| sRGB branch hoisted out of the quad samplers | cycles -12.5%, 5/5 pairs; instructions -10.3% |

| Variant | Before | After |
|---|---|---|
| full material | about 96 ms | about 65.5 ms |
| diffuse baseline | about 21.9 ms | about 16.5 ms |
| specular IBL only | about 66 ms | about 46.1 ms |

Tiles are even-aligned, which the rasterizer relies on: an odd-width viewport split at
an odd column would write one column outside its region.

### Attribution after the first SIMD work

**Result.** Serial at 640x480, pinned medians in ms: direct 26.4, +mr 31.3, +normal
32.2, +diffuse IBL 33.4, +specular IBL 41.5, full 59.6. No single step stood above
noise. The largest, specular IBL, bundled already-vectorised work with scalar `exp2` and
`pow` and a gather whose lanes differ in both UV and mip level.

Raw four-texel fetch cost by layout: row-major 6.6 ns a quad, 4x4 tiled 9.7, Morton
81.6; shuffled access was about five times worse in all three.

**Not kept.** Grouping lanes by mip pair was rejected as complexity without a clear win.
`-no-bounds-check` had fallen to about 2% and stayed off.

### Chunk culling

**Problem.** The tiled path left its `chunks`/`lod` parameters unused.

**Change.** Chunk bounds, spatial tiled-grid generation, serial and tiled chunk culling
(camera and shadow passes) and per-render counters. Tiled workers partition chunks in
mesh order and append surviving triangles in that order; per-worker diagnostics merge
after prepare.

**Result.** `just scene-cull 8 64 48 4` exercises all five configurations at small
scale. Example behind-camera counters (128 triangles, 32 chunks):

- Serial unchunked: `src=128 rej_tri=128 ... src_chunks=0 rej_chunks=0`.
- Serial chunked: `src=0 rej_tri=0 ... src_chunks=32 rej_chunks=32`.
- Tiled unchunked: `src=128 rej_tri=128 ... src_chunks=0 rej_chunks=0`.
- Tiled chunked: `src=0 rej_tri=0 ... src_chunks=32 rej_chunks=32`.

Chunked and unchunked facing output are bit-identical; chunking rejects all 32 chunks in
the behind-camera case for both serial and tiled renderers.

### Triangle clipping and preparation

**Problem.** A large fixed-capacity clip fan was returned through two nested paths, and
diagnostics recomputed three vertex outcodes for rejected triangles.

**Change.** The render hot path now uses `clip_triangle_into` and a caller-owned
`Clip_Fan`; `clip_source_triangle` also writes its fan through an output pointer. The
clipper returns the common-outcode reject flag from the same outcode pass. The
value-returning clip API remains as a convenience wrapper for existing callers. All
render diagnostics and output checksums are preserved (`pbr-profile full` remains
`9beff7c1d4f42477`; full test gate green).

**Result.** Directional micro-benchmark:
`scene-cull 128 640 480 128 facing-chunked 4 1`, four CPUs pinned, five frame samples
per invocation. Across three early pairs the median moved from 12.10 to 10.17 ms/frame;
five later pairs had host-contention outliers but aggregate medians 12.30→10.94 ms/frame
(~11%). Treat this as a scaled tiled-path signal, not a full-resolution claim. Serial
results were within noise. The prior 500×500 full-resolution baseline was not rerun.

**Not kept.** A tangent-fallback hoist was measured and reverted; it did not improve the
pinned scene-cull result consistently.

### Tiled hierarchical-Z (camera pass)

**Problem.** Triangles hidden behind stored depth were still rasterized. The acceptance
gate is output preservation.

**Change.** Each tiled camera tile builds a fixed 16x16 reverse-Z minimum-depth pyramid
(`src/raster/hiz.odin`: 341 `f32` nodes, no heap) from its current depth plane, skips
binned triangles whose whole screen-space box is provably behind stored depth, and folds
every passing depth write back into the pyramid. The triangle bound is
`max(z_ndc) + 32 * eps * max(1, |z| sum)`; non-finite or uncertain queries never cull.
Serial and tiled shadow paths are untouched. `tiled.State.use_hierarchical_z` started
out on; it is off by default now (see [Tiled deferred shading](#tiled-deferred-shading)),
and the benchmarks switch it on with `RASTER_HIZ=1`.

- The measurements below switched it off with `RASTER_NO_HIZ=1`, since replaced by the
  opt-in above. The render library reads no environment itself.
- Every `scene-cull` row gained an `hiz_cam=` counter
  (`shade.Stats.hiz_culled_camera_submissions`).
- `src/render/hiz_test.odin` renders one near quad plus three identical farther layers
  with Hi-Z on and off: colors and depths match exactly and the enabled run reports
  skips (`hiz_culled_camera_submissions > 0`).

**Result.** Bit-exactness holds: all eight `pbr-profile` checksums at 640x480 are
identical with Hi-Z on and off (and equal to the pinned table above). Overhead on
no-occlusion scenes is the pyramid build plus one box query per binned triangle, with no
culled work to pay for it. Same-session `bench pbr-profile 640 480 3 all` medians, Hi-Z
on vs `RASTER_NO_HIZ=1`:

| Variant | Hi-Z on | Hi-Z off |
|---|---|---|
| direct only | 27.4 ms | 26.4 ms |
| metallic-roughness only | 31.9 ms | 31.6 ms |
| normal map only | 33.4 ms | 32.5 ms |
| diffuse IBL only | 34.6 ms | 34.4 ms |
| specular IBL only | 43.8 ms | 42.9 ms |
| full material | 62.7 ms | 61.7 ms |
| diffuse baseline | 14.8 ms | 14.3 ms |
| diffuse with sRGB base | 21.0 ms | 20.3 ms |

Roughly 1–3% slower across the board here; the `scene-cull 8 64 48 4` smoke scene
reports `hiz_cam=0` in both modes (nothing fully occluded at that scale), so it measures
the same query/build cost, not savings. Hi-Z only pays off on overdraw-heavy scenes
where whole boxes hide behind stored depth; the default stayed on at this point because
the cost is small and bounded, and any regression risk is covered by the checksum gate
plus the layered-quad test.

**Iterative query follow-up.** `depth_hierarchy_min_rect` now decomposes the clamped
tile-local rectangle into aligned pyramid cells in a row sweep instead of recursing from
the root (`hiz_min_node` deleted). Equivalence is proven against brute force over ~38k
rectangles (partial-tile pattern plus full-tile constant) in `src/raster/hiz_test.odin`;
all eight `pbr-profile` checksums and `scene-cull` bracket counters are unchanged.
Same-session A/B (`taskset -c 2-5`, `pbr-profile 640 480 11 full 4`, 5 interleaved
rounds, medians): pre-edit HZ-on minus HZ-off was +1.25/+6.22(outlier)/+1.17 ms;
post-edit +16.11(outlier)/+0.59/+0.72/+1.15/+0.94 ms. Typical gap narrowed from ~+1.2 ms
to ~+0.9 ms against a ~17–18 ms frame — inside session-to-session noise, so no absolute
claim beyond removing the per-node call overhead.
`scene-cull 128 640 480 128 facing-chunked 4 5` bracket fields are byte-identical
pre/post (`hiz_cam=0` at this size, so counter equivalence there is vacuous; checksums
carry the gate).

### Tiled deferred shading

**Problem.** The goal was the shading architecture, not speed.

**Change.** New mode in the tiled path (`tiled.State.use_deferred_shading`, default on;
`RASTER_NO_DEFERRED=1` disables in bench renderers). The geometry pass reuses the
forward rasterizer/depth/Hi-Z sequence and scatters interpolated attributes into a
tile-local G-buffer; the shade pass runs the existing store kernels over covered quads.
Mip LODs are derived from each winner quad's stored UVs (per-lane singular calls for
mixed-winner quads) so derivatives match forward shading exactly — a first version that
gathered per-pixel UVs drifted on mipmapped textures and was caught by the
tiled-vs-serial gates.

**Result.** All eight `pbr-profile` checksums are identical with deferred on and off,
`scene-cull` bracket counters are unchanged, and deferred-vs-forward framebuffer
equality is unit-tested for diffuse, PBR (with shadow sampling), and partial edge tiles.

Same-session A/B (`taskset -c 2-5`, `pbr-profile 640 480 11 full 4`, 3 interleaved
rounds, deferred on vs `RASTER_NO_DEFERRED=1`): deferred 26.37/26.52/26.64 ms vs forward
23.34/22.55/22.73 ms — consistently ~15–17% slower on full material (G-buffer write+read
traffic plus per-lane calls on mixed quads). Deferred stays default-on; forward remains
one env var away. (Absolute ms drift between sessions on this machine is large — forward
medians were 16.5–18.4 ms in earlier sessions — so only same-session ratios are
meaningful.)

**Deferred performance follow-up.** Three exactness-preserving changes: mixed-quad lanes
are now grouped by winner-quad UV signature (1–2 store calls per mixed quad instead of
up to 4 replicated-sample calls), the deferred diffuse G-buffer drops the never-read
tangent (slim sample + slim interpolate), and G-buffers are thread-local reusable
scratch (only the covered mask is reset per tile instead of zeroing ~25 KB).
Same-session A/B (`taskset -c 2-5`, `pbr-profile 640 480 11 full 4`, 5 interleaved
rounds): pre-edit deferred medians 20.72/36.75/26.60/20.67/21.14 ms vs forward
17.02/17.25/33.44/17.38/17.90 ms (median-of-medians overhead +21.6%, two outlier
rounds); post-edit deferred 17.22/16.99/16.96/17.08/17.24 ms vs forward
17.06/17.06/17.14/16.95/17.11 ms (overhead +0.1% — inside noise). The conditional
per-quad UV slot-table phase was skipped under the pre-set ≤8% gate. All eight HDR-off
checksums still equal the pinned table with deferred on and off; HDR-on `full` remains
`f1416264edd086c1` in both modes; `scene-cull` counters unchanged.

**Hi-Z turned off.** Since the tiled pass batches all draws, Hi-Z is off by default
(`use_hierarchical_z = false`; bench opts in with `RASTER_HIZ=1`): skipping it gave the
lowest sum of `bench frame` medians (640x480, 8 workers) over Duck, DamagedHelmet,
BrainStem, Lantern and VertexColorTest, ahead of enabling it for bins of at least 0, 8,
32 or 128 triangles (52.9 ms against 55.6–60.4 ms).

`depth_hierarchy_min_rect` skipped rows below narrower nodes and could cull visible
triangles (BrainStem differed from a Hi-Z-off render). With that fixed, Hi-Z on and off
match on every model measured above; the medians predate the fix, which only makes Hi-Z
cull less.

### HDR pipeline (float buffer, ACES at present)

**Change.** Store kernels optionally write unclamped linear RGB into `Framebuffer.hdr`
(nil = LDR path, bit-identical); `framebuffer.tonemap` applies the Narkowicz ACES fitted
curve (exposure 1.0) + sRGB encode into the u32 display buffer. The SDL/terminal app
enables HDR by default; bench `pbr-profile` is opt-in via `RASTER_HDR=1` (tonemap
excluded from medians) so the pinned HDR-off table above remains the default gate.

**Result.** HDR-off checksums reproduce the pinned table exactly. HDR-on checksums at
the time (`pbr-profile 640 480 3 all`, deferred default-on), deterministic across runs:

| Variant | HDR-on checksum |
|---|---|
| direct only | `dbd25a59e88e212f` |
| metallic-roughness only | `4eb8f77337fb8c69` |
| normal map only | `bff59b0f10ba15f8` |
| diffuse IBL only | `1cce67f1f2ce1f16` |
| specular IBL only | `451f119152a97d69` |
| full material | `8a6520ba8c2f2844` |
| diffuse baseline | `2e9a0858b3a41600` |
| diffuse with sRGB base | `8942c5a86faea6d4` |
| clearcoat | `53a525cb2a328712` |
| sheen | `88a1e18402fae172` |
| punctual lights | `dc73515a9cdc7b27` |

Deferred-against-forward equality under HDR is unit-tested after tonemap. Cleared pixels
take the sRGB-decoded clear color through ACES, so the app background shifts slightly vs
LDR mode.

### Near-integer mip blends sample one level

**Change.** Trilinear blends within 1/32 of a mip level now sample only that level
(`mip_blend` in `src/texture/sampling_plan.odin`).

**Result.** About 11% off the `full` `pbr-profile` median. The output is visually
identical rather than bit-identical (worst case over the bundled models at 640x480 and
1920x1080: PSNR 77 dB, max channel difference 8), so the `full` anchor moved from
`9beff7c1d4f42477` to `e7c5ee0dd55c50e1`.

## 24 to 26 December 2026

### Triangle setup, shadow preparation and PBR shading

Output-preserving changes, with the figures measured at each commit:

- `c41d18f`, `1798122`: fixed-point rounding is inlined and the clip fan is no longer
  zeroed for every source triangle.
- `849e73d`: the tiled shadow pass prepares positions only (BrainStem shadow about 5 ms
  to 2.3 ms).
- `a44a660`: the draw-constant material is built once per tile or triangle (12–16% on
  PBR-heavy frames).
- `7cac314`: the core metallic-roughness model shades four lanes at a time (10–15% on
  PBR-heavy frames).

### Normal maps and shared texel footprints

**Problem.** glTF normal maps were looked up in the wrong object and never applied.

**Change.** `41be052` loads them. `5fa7003` shares texel offsets and fractions between
material textures of equal shape.

**Result.** Frames that use normal maps cost 13–27% more. Sharing saves 5–9% on textured
PBR frames, output unchanged.

### Tonemap and tile clearing

**Change.** `6892fbe` makes the sRGB threshold step branch-free and `fcce102` reuses the
previous block when eight pixels repeat. `3f52499` leaves empty tiles that are already
clear alone, and `ae5e84b` stops filling the colour plane of HDR framebuffers.

**Result.** Tonemap is 2–5x faster on the bench scenes, which are mostly background.
Not filling the colour plane saves about 4% of draw time on mostly-background scenes.
Output is unchanged. With an HDR plane, colour is defined only after the tonemap.

### Environment lighting for glTF scenes

**Problem.** A flat ambient term gave metals nothing to reflect.

**Change.** glTF scenes are lit by `assets/textures/pbr_env.ibl` instead.

**Result.** Medians of 7 alternating `bench frame` runs with 8 workers, in ms, and the
new checksums:

| Scene | 640x480 before | after | checksum | 1920x1080 before | after | checksum |
|---|---|---|---|---|---|---|
| Duck | 1.96 | 2.88 | `dd964c8742ccd27e` | 9.23 | 12.81 | `9e2183e2699fa258` |
| Lantern | 2.35 | 3.35 | `d6be5a3667e5a669` | 12.21 | 17.19 | `2a96efd12c40fd4f` |
| Avocado | 5.13 | 7.42 | `b9127ac08f689909` | 25.36 | 39.96 | `0930e63062fc8882` |
| BoomBox | 6.83 | 9.26 | `bcdb72ee1ebfef17` | 27.73 | 41.56 | `89536cb4cd3dfc61` |
| DamagedHelmet | 7.93 | 10.65 | `500d5c22705299f6` | 32.18 | 45.23 | `207a65863afe20ea` |
| BrainStem | 9.72 | 11.28 | `f72c8b87459c93e8` | 26.80 | 34.85 | `a974f60ed9de4b2d` |
| VertexColorTest | 7.58 | 11.74 | `8ba948dae5acc290` | 41.48 | 62.50 | `808f01abe79674e1` |

The checksums are superseded by
[Environment maps fold at their border](#environment-maps-fold-at-their-border).

### Four-lane point and spot lights, clearcoat and sheen

**Change.** `shade_pbr4` covers these too, bit-identical to `shade_pbr`. Unlit,
anisotropic, iridescent and transmissive draws stay scalar.

**Result.** New `pbr-profile` variants, 640x480, medians of 7 alternating runs in ms:

| Variant | serial before | after | 8 workers before | after | HDR-off checksum | HDR-on checksum |
|---|---|---|---|---|---|---|
| `punctual` | 86.56 | 75.55 | 24.19 | 21.72 | `965507800a0b3078` | `ea8b492c59b9f448` |
| `clearcoat` | 80.96 | 75.75 | 25.04 | 23.33 | `8ddca80676b03379` | `2b82349135d66f0f` |
| `sheen` | 87.18 | 79.71 | 24.97 | 23.06 | `fc84ff526a353d47` | `1694141aaeac56e3` |

### Dynamic resolution

**Change.** The window and the terminal render below the output size when the median of
eight frames exceeds 90% of the frame budget (60 fps, or a lower `--fps`), down to half
size per axis, and return to full size once the view is still. Sixel output and
`--fixed-resolution` always use the full size.

**Result.** BrainStem in a 1920x1080 window over 240 frames, with SDL's dummy video
driver: 32.5 fps fixed, 49.4 fps scaled (lowest size 960x540, start-up included).

### Environment maps fold at their border

**Problem.** The octahedral environment maps were filtered with `Repeat`, which blends
the opposite edge of the map into directions facing away from +Z: a streak on the
DamagedHelmet dome and light bands on the Duck.

**Change.** They now use `texture.Wrap.Octahedral`, where an edge continues at itself,
mirrored.

**Result.** Only lookups that cross the border change (0.02-0.55% of pixels at 1920x1080
differ by more than 2; none in VertexColorTest). Quads whose texels all lie inside a
level take a branch-free offset path for both wrap modes, so frame times stay within
about 2.5% of the previous ones.

glTF checksums from this change (VertexColorTest is unchanged):

| Scene | 640x480 | 1920x1080 |
|---|---|---|
| Duck | `b1b8d1502456ce89` | `f4c0e2e87b4d16e2` |
| Lantern | `a7468e0ec9935bb7` | `4397106c7ee2eb98` |
| Avocado | `3c68501a184196a8` | `8ca6b36f47511829` |
| BoomBox | `4c8f41adfef82e5d` | `6400078623962c6b` |
| DamagedHelmet | `89f6af92aebccd0d` | `8aa6072b90644d2c` |
| BrainStem | `00f9233f8c87730f` | `4cc0a7f9965c4115` |

`pbr-profile` checksums at 640x480:

| Variant | HDR-off | HDR-on |
|---|---|---|
| direct only | `fe23087f57cbf7ea` | `dbd25a59e88e212f` |
| metallic-roughness only | `edc7cc941a2b1a3a` | `4eb8f77337fb8c69` |
| normal map only | `e236de371151c24c` | `bff59b0f10ba15f8` |
| diffuse IBL only | `06d88ad8d4a9f40a` | `1cce67f1f2ce1f16` |
| specular IBL only | `d13085f3304027ae` | `451f119152a97d69` |
| full material | `33d387c69a034404` | `8a6520ba8c2f2844` |
| diffuse baseline | `a67d2cd1c07d52a4` | `2e9a0858b3a41600` |
| diffuse with sRGB base | `7cd70c3b974807f5` | `8942c5a86faea6d4` |
| clearcoat | `acf82faebfc93d75` | `53a525cb2a328712` |
| sheen | `23a7596468c4aabb` | `88a1e18402fae172` |
| punctual lights | `6a48b5e40787881f` | `dc73515a9cdc7b27` |

### Edge anti-aliasing

**Change.** `memory.antialias_rows` smooths edges in the tonemapped image (FXAA-style,
blending in linear light), on by default in the window and in terminal image modes.
`RASTER_AA=1` turns it on in `bench frame`, which otherwise leaves it off so its
checksums stay comparable.

**Result.** Medians of 9 alternating runs with 8 workers, in ms:

| Scene | 640x480 frame off | on | filter | 1920x1080 frame off | on | filter |
|---|---|---|---|---|---|---|
| DamagedHelmet | 9.21 | 9.25 | 0.46 | 40.60 | 41.90 | 1.94 |
| BrainStem | 10.69 | 11.40 | 0.32 | 34.43 | 35.83 | 1.25 |
| VertexColorTest | 11.54 | 12.09 | 0.59 | 61.93 | 66.16 | 2.03 |

Against a 16x supersampled render at 640x480, outline PSNR rises from 16.7 to 19.3 dB
(DamagedHelmet), 19.1 to 23.1 (BrainStem), 20.7 to 22.6 (Lantern) and 18.5 to 26.1
(Duck). Bright specks along mesh seams, such as the DamagedHelmet visor, stay partly
visible.

### Soft shadows

**Change.** The window and terminal draw sun shadows from a 512x512 map fitted around
the scene, filtered over 8x8 texels (`floor.soft_shadow_visibility`). `--hard-shadows`
restores the 1024x1024 single-sample map that always spans 32 units; that path is
unchanged, so the pinned checksums above still apply. `RASTER_SOFT_SHADOWS=1` turns soft
shadows on in `bench frame`.

**Result.** Medians of 7 alternating runs with 8 workers, in ms, and the soft checksums
(2 frames, 640x480):

| Scene | 640x480 hard | soft | 1920x1080 hard | soft | soft checksum |
|---|---|---|---|---|---|
| obj | 4.64 | 5.70 | 27.26 | 32.33 | `50a2401ad2adf2d4` |
| Duck | 2.87 | 2.77 | 12.89 | 12.93 | `315fdcb4a466a6d6` |
| Lantern | 3.14 | 3.31 | 16.56 | 17.56 | `a7071b7a73940ad6` |
| DamagedHelmet | 9.57 | 9.63 | 43.17 | 44.57 | `cf56f8fcf3af7798` |
| BrainStem | 10.82 | 12.87 | 36.02 | 41.26 | `cfc8c3510eecdc70` |

BrainStem is animated, so it redraws its map every frame: 1.8 to 3.6 ms at 640x480. A
1024x1024 fitted map took about 8 ms there. The softness is the same everywhere, about
1.5% of the scene's size.

### Shared mip levels and decoded environment maps

**Change.** Output-preserving. `4de9892` computes the mip level once per texture size and
quad, and returns the colour of 1x1 textures directly. `726b2fb` looks up environment
light in `texture.Environment_Map`: levels decoded to floats, with a one-texel border
holding the mirrored edge. It replaces `texture.Wrap.Octahedral`.

**Result.** Medians of 7 alternating `bench frame` runs with 8 workers and soft shadows,
in ms:

| Scene | 1920x1080 before | `4de9892` | `726b2fb` | 640x480 before | `4de9892` | `726b2fb` |
|---|---|---|---|---|---|---|
| obj | 29.16 | 28.99 | 29.02 | 7.21 | 7.44 | 7.42 |
| Duck | 12.04 | 11.67 | 9.98 | 3.60 | 3.37 | 3.06 |
| Lantern | 17.92 | 16.05 | 12.58 | 4.01 | 3.64 | 2.94 |
| Avocado | 39.48 | 36.72 | 28.82 | 8.21 | 7.78 | 6.20 |
| BoomBox | 39.39 | 36.68 | 30.80 | 9.69 | 8.99 | 7.62 |
| DamagedHelmet | 42.93 | 40.86 | 34.49 | 11.08 | 10.21 | 8.62 |
| BrainStem | 42.35 | 41.08 | 36.75 | 14.90 | 14.05 | 13.25 |
| VertexColorTest | 69.73 | 66.75 | 56.55 | 13.75 | 13.01 | 11.22 |

### PBR quads shaded in SIMD lanes end to end

**Change.** Output-preserving. `store_pbr_quad4` (`763f51b`, prepared by `83625a9`)
keeps a quad in lanes from the texture filter to the framebuffer and replaces
`shade_pbr4`. Unlit, anisotropic, iridescent and transmissive draws stay on
`store_pbr_quad_scalar`, which is also its reference in tests.

**Result.** Medians of 7 alternating `bench frame` runs with 8 workers and soft shadows,
in ms:

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 33.50 | 33.18 | 7.77 | 7.69 |
| Duck | 11.20 | 9.48 | 3.27 | 2.68 |
| Lantern | 13.79 | 12.09 | 3.50 | 2.93 |
| Avocado | 30.74 | 26.07 | 6.84 | 6.39 |
| BoomBox | 32.17 | 27.99 | 7.97 | 7.14 |
| DamagedHelmet | 36.15 | 32.42 | 9.07 | 8.44 |
| BrainStem | 33.48 | 31.13 | 14.30 | 13.23 |
| VertexColorTest | 62.11 | 48.37 | 11.70 | 9.60 |

Serial `pbr-profile` at 640x480: `full` 48.01 to 42.75, `clearcoat` 53.90 to 46.85,
`sheen` 59.75 to 51.76, `punctual` 52.17 to 44.98.

### Environment lookups and soft shadows four lanes at a time

**Change.** Output-preserving. `sample_environment4` (`465f9c0`) and
`soft_shadow_visibility4` (`0461961`) do the setup of a quad in lanes; the per-pixel
forms are wrappers over them.

**Result.** Medians of 9 alternating `bench frame` runs with 8 workers and soft shadows,
in ms:

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 31.92 | 28.53 | 7.54 | 6.75 |
| Duck | 8.89 | 8.07 | 2.53 | 2.28 |
| Lantern | 11.60 | 10.89 | 2.67 | 2.56 |
| Avocado | 25.95 | 23.91 | 5.42 | 5.18 |
| BoomBox | 28.47 | 26.18 | 7.15 | 6.65 |
| DamagedHelmet | 31.83 | 29.82 | 8.38 | 8.27 |
| BrainStem | 29.11 | 27.46 | 13.56 | 12.45 |
| VertexColorTest | 46.45 | 40.53 | 9.57 | 8.32 |

Serial `pbr-profile` at 640x480: `full` 41.86 to 37.46, `clearcoat` 45.25 to 39.15,
`sheen` 50.69 to 47.15, `punctual` 43.40 to 39.88.

**Not kept.** Applying the horizontal shadow weights once after the rows, with or
without an early exit for fully lit points. About 1% faster, within noise, and it
changes one colour byte of `obj` at 1920x1080 by 1.

### Texture quads fetched and filtered in SIMD lanes

**Change.** `sample_bilinear4` (`877fc44`) replaces the two per-channel bilinear bodies,
checks bounds once per fetch and also serves the `Linear` and `Linear_Mipmap_Nearest`
filters. Output-preserving. `952c6d6` then reads glTF filters 9985 and 9986 the right
way round, which changes Duck only: it now uses nearest filtering, still sampled one
pixel at a time.

**Result.** Medians of 9 alternating `bench frame` runs over both commits, with 8
workers and soft shadows, in ms:

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 30.51 | 29.74 | 7.16 | 7.08 |
| Duck | 8.83 | 7.55 | 2.43 | 2.08 |
| Lantern | 11.52 | 10.44 | 2.76 | 2.48 |
| Avocado | 25.48 | 22.02 | 5.18 | 4.76 |
| BoomBox | 26.79 | 23.59 | 7.08 | 6.17 |
| DamagedHelmet | 32.34 | 28.05 | 8.42 | 7.50 |
| BrainStem | 32.22 | 31.67 | 13.39 | 13.33 |
| VertexColorTest | 41.78 | 41.98 | 8.67 | 8.55 |

Serial `pbr-profile` at 640x480: `full` 40.41 to 37.74, `clearcoat` 43.69 to 41.65,
`sheen` 50.22 to 48.02, `punctual` 42.63 to 39.90.

Duck checksums from here on, `bench frame` with 2 frames, hard and soft shadows: 640x480
`52a5000c6beac61f`, `5f5912144f0d9626`; 1920x1080 `32b46bd19b336f51`,
`2476656fc8f80c22`.

**Not kept.** No consistent gain from hardware gather instructions, for the sRGB table
or for the texels.

### Quads rasterized in SIMD lanes

**Change.** Output-preserving. `6708187` keeps each edge function as one vector per quad,
so an empty quad costs a single test, and the shadow pass stops after the depth write.
It replaces the AVX2 wide-pair walk. `ff68077` checks clip positions for NaN and
infinity with one comparison.

**Result.** Medians of 9 alternating `bench frame` runs over both commits, with 8
workers and soft shadows, in ms. Avocado and DamagedHelmet at 1920x1080 are medians of
21, because the first 9 were noisy (16.90 to 16.53 and 23.47 to 22.96):

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 26.84 | 23.18 | 5.99 | 5.16 |
| Duck | 7.12 | 6.61 | 1.76 | 1.56 |
| Lantern | 8.98 | 8.30 | 2.13 | 1.99 |
| Avocado | 19.66 | 18.07 | 4.05 | 3.68 |
| BoomBox | 22.61 | 19.37 | 5.35 | 4.89 |
| DamagedHelmet | 23.05 | 21.52 | 6.58 | 5.79 |
| BrainStem | 23.78 | 17.69 | 11.55 | 8.48 |
| VertexColorTest | 35.63 | 30.82 | 7.19 | 6.36 |

BrainStem's shadow stage: 4.05 to 2.33 at 1920x1080. Serial `pbr-profile` at 640x480:
`full` 33.29 to 30.03, `clearcoat` 32.81 to 30.22, `sheen` 42.03 to 38.76, `punctual`
37.02 to 33.44.

**Not kept.** No gain from rejecting triangles that miss a tile before walking it,
writing the depth of fully covered quads as a block, or converting vertices to fixed
point in lanes.

### Attributes blended once per visible pixel

**Change.** Output-preserving. `eadd201` makes the deferred pass record which triangle
won each pixel and its weights, and blends vertex attributes in SIMD lanes when the tile
is shaded, so covered triangles are never blended.

**Result.** Medians of 11 alternating `bench frame` runs with 8 workers and soft
shadows, in ms. Both builds use Odin `dev-2026-12-nightly:0cb00f8`, so the "before"
times are not comparable with the tables above:

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 18.89 | 15.73 | 4.10 | 3.41 |
| Duck | 5.03 | 4.54 | 1.19 | 1.08 |
| Lantern | 7.37 | 6.84 | 1.68 | 1.46 |
| Avocado | 14.73 | 13.59 | 3.19 | 2.88 |
| BoomBox | 17.22 | 15.63 | 4.49 | 4.18 |
| DamagedHelmet | 19.94 | 18.73 | 5.09 | 4.71 |
| BrainStem | 16.26 | 14.64 | 7.67 | 7.25 |
| VertexColorTest | 30.69 | 26.59 | 6.29 | 5.51 |

Serial `pbr-profile` at 640x480, medians of 3 runs: `full` 28.30 to 25.27, `clearcoat`
31.86 to 28.85, `sheen` 38.23 to 35.83, `punctual` 32.39 to 30.02.

**Not kept.** No consistent gain from blending two attributes per 256-bit vector, or
from skipping tangents for materials without a normal map.

### Environment levels looked up in lanes, shadow sums reduced together

**Change.** Output-preserving. `718f63e` adds up the soft-shadow filters of a quad's
four pixels together. `19be14d` keeps all levels of an environment map in one slice,
loads the four level records of a quad as vectors, checks bounds once per lookup, and
reads irradiance without mip selection.

**Result.** Medians of 11 alternating `bench frame` runs over both commits, with 8
workers and soft shadows, in ms:

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 20.96 | 19.87 | 4.67 | 4.53 |
| Duck | 5.70 | 5.32 | 1.39 | 1.33 |
| Lantern | 8.35 | 7.77 | 1.81 | 1.75 |
| Avocado | 16.72 | 15.61 | 3.52 | 3.24 |
| BoomBox | 18.33 | 17.24 | 4.62 | 4.45 |
| DamagedHelmet | 20.47 | 19.61 | 5.38 | 5.20 |
| BrainStem | 16.75 | 16.19 | 8.11 | 8.09 |
| VertexColorTest | 29.27 | 26.03 | 5.87 | 5.37 |

CPU cycles of one worker at 1280x720, medians of 5: VertexColorTest -9.3%,
DamagedHelmet -1.7%, BrainStem -3.7%.

**Not kept.** No gain from loading two neighbouring texels as one 256-bit row, clamping
the coordinates once for both levels, `simd.floor` for the first texel, or applying the
row weight after the depth comparison.

### One texture lookup shared by the textures of a quad

**Change.** Output-preserving. `a128484` plans the mip levels and finds the texel
offsets of a quad once for all textures of the same shape, instead of once per texture.
It also divides bytes by 255 without a division, and plans nearest filtering once per
quad.

**Result.** Medians of 15 alternating `bench frame` runs with 8 workers and soft
shadows, in ms:

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 15.99 | 15.96 | 4.12 | 4.11 |
| Duck | 4.56 | 4.47 | 1.24 | 1.21 |
| Lantern | 6.74 | 6.49 | 1.60 | 1.52 |
| Avocado | 13.56 | 12.98 | 2.98 | 2.86 |
| BoomBox | 15.27 | 14.61 | 3.98 | 3.76 |
| DamagedHelmet | 17.50 | 16.71 | 4.68 | 4.44 |
| BrainStem | 14.46 | 14.56 | 7.21 | 7.20 |
| VertexColorTest | 24.09 | 24.02 | 5.04 | 4.98 |

`obj`, BrainStem and VertexColorTest have at most one filtered texture per material, so
nothing is shared there.

CPU cycles of one worker at 1280x720, loading included, medians of 5: DamagedHelmet
-9.4%, BoomBox -9.0%, Duck -7.2%, Avocado -7.0%, Lantern -4.9%, BrainStem -2.5%,
VertexColorTest -2.0%, `obj` -1.5%.

**Not kept.** No consistent gain from loading two neighbouring texels at once, decoding
sRGB from scalar texels, blending both mip levels in one 256-bit vector, or a separate
filter per color space. Storing the four blend weights instead of the two fractions
makes `obj` 2% slower with 8 workers.

### PBR pixels shaded two quads at a time

**Change.** Output-preserving. `3db74e5` collects the quads of a draw in pairs and
shades each pair in eight lanes, with eight-lane environment and soft-shadow lookups.
`82033f1` prepares it: the vector math takes any number of lanes, and the split-sum fit
computes `expf` in lanes instead of calling the C library. The new `wide.exp` returns
the same bits as glibc for every float from -6.5 to 0.

**Result.** Medians of 11 alternating `bench frame` runs over both commits, with 8
workers and soft shadows, in ms:

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 19.70 | 19.76 | 4.37 | 4.43 |
| Duck | 5.15 | 4.64 | 1.26 | 1.15 |
| Lantern | 7.52 | 6.78 | 1.62 | 1.48 |
| Avocado | 15.01 | 13.24 | 3.05 | 2.60 |
| BoomBox | 16.49 | 14.65 | 4.04 | 3.65 |
| DamagedHelmet | 18.54 | 16.77 | 4.77 | 4.35 |
| BrainStem | 15.81 | 14.28 | 7.73 | 7.46 |
| VertexColorTest | 25.70 | 21.38 | 5.15 | 4.20 |

`obj` uses diffuse shading, which still takes one quad at a time.

Serial `pbr-profile` at 640x480, medians of 5: `full` 27.34 to 24.32, `clearcoat` 30.83
to 26.43, `sheen` 38.12 to 33.69, `punctual` 31.27 to 26.36. Forward drawing gains the
same, 10-16%, because it pairs the quads of each triangle; without pairing it is 9-18%
slower than before.

Unlit, anisotropic, iridescent and transmissive materials still shade one pixel at a
time and lose 1.5-2%, measured by forcing every material onto that path.

**Not kept.** No gain from separate procedures for materials with and without coat and
sheen, or from inlining the direct light.

### Diffuse pixels shaded two quads at a time

**Change.** Output-preserving. `e6e37dc` keeps filtered texels in lanes and encodes them
to sRGB there, instead of packing each pixel and unpacking it again. `918109c` shades
two diffuse quads per call, through the same batch as PBR, and tests the hard shadow map
in lanes for both shaders.

**Result.** Medians of alternating `bench frame` runs over both commits with 8 workers,
11 runs for `obj` and 9 for the others, in ms:

| Scene | Soft shadows before | after | Hard shadows before | after |
|---|---|---|---|---|
| obj 640x480 | 4.07 | 3.31 | 3.94 | 2.95 |
| obj 1920x1080 | 19.34 | 15.70 | 18.75 | 13.98 |
| Duck 1920x1080 | 4.57 | 4.67 | 4.75 | 4.70 |
| Lantern 1920x1080 | 6.62 | 6.67 | 6.88 | 6.65 |
| Avocado 1920x1080 | 13.07 | 12.99 | 13.20 | 12.47 |
| BoomBox 1920x1080 | 14.62 | 14.67 | 14.70 | 14.05 |
| DamagedHelmet 1920x1080 | 16.95 | 16.92 | 17.01 | 16.22 |
| BrainStem 1920x1080 | 14.26 | 14.47 | 13.85 | 12.99 |
| VertexColorTest 1920x1080 | 21.18 | 21.09 | 21.00 | 18.79 |

Only `obj` uses diffuse shading; the others gain from the shadow test. With soft shadows
Duck loses about 1.5%: 4.21 to 4.28 over 41 runs, 1.3% more CPU cycles. BrainStem's
cycles are unchanged.

Serial `pbr-profile` at 640x480, medians of 5: `diffuse` 12.27 to 10.07, `diffuse-srgb`
14.09 to 11.34. Forward drawing gains the same.

**Not kept.** No gain from wrapping texel offsets in lanes, or from one square root
instead of two in `mip_lod`. Skipping the alpha channel for opaque draws gives 1%, too
little for a second filter path.

### Fully lit points skip the soft-shadow filter

**Change.** `c1d7167` keeps, for every 8x8 texels of the soft shadow map, a tilted plane
at least as high as the depths a footprint starting there can read. A receiver above
that plane is lit without filtering. It changes no output. Tilting is what makes it
work: a flat highest depth recognized at most 21% of points, tilted planes up to 93%.

It needs a fully lit point to read exactly 1, and the rounded filter weights often gave
0.99999994. `20d0cdd` fixes that first. One pixel of `obj` at 1920x1080 changes by one
colour step; its soft-shadow checksum becomes `2650864adee9448d`.

**Result.** Medians of 11 alternating `bench frame` runs over both commits, with 8
workers and soft shadows, in ms:

| Scene | 1920x1080 before | after | 640x480 before | after |
|---|---|---|---|---|
| obj | 15.01 | 13.36 | 3.48 | 3.11 |
| Duck | 4.30 | 4.28 | 1.09 | 1.11 |
| Lantern | 6.20 | 6.21 | 1.39 | 1.39 |
| Avocado | 12.40 | 11.67 | 2.55 | 2.42 |
| BoomBox | 13.77 | 13.31 | 3.54 | 3.45 |
| DamagedHelmet | 15.66 | 15.74 | 4.20 | 4.20 |
| BrainStem | 13.48 | 13.52 | 6.93 | 7.08 |
| VertexColorTest | 20.27 | 18.98 | 4.04 | 3.81 |

CPU cycles per frame of one worker at 1280x720, medians of 5: `obj` -12.5%,
VertexColorTest -6.7%, Avocado -3.2%, BoomBox -3.0%, DamagedHelmet -1.1%, BrainStem
+2.2%. BrainStem is animated, so the planes are rebuilt every frame, and few of its
points can be skipped.

**Not kept.** No gain from skipping fully shadowed points the same way, from 4x4 blocks,
from one test shared by a pair of quads, or from fitting the slopes to half the rows.

### Tonemapping eight pixels in lanes

**Problem.** Most of the tonemap pass was the sRGB encode, one channel at a time.

**Change.** `d744bb9` keeps one table word per bucket in place of a byte table and a
threshold table, and `0bd061c` tonemaps and encodes each channel of eight pixels in one
register. Output is unchanged.

**Result.** Medians of 11 alternating `bench frame` runs over both commits, with 8
workers, in ms; the tonemap columns are medians of 5:

| Scene | 1920x1080 frame | tonemap | 640x480 frame | tonemap |
|---|---|---|---|---|
| obj | 12.92 to 12.13 | 2.14 to 1.40 | 3.22 to 3.00 | 0.39 to 0.23 |
| Duck | 4.91 to 4.62 | 0.78 to 0.79 | 1.17 to 1.15 | 0.10 to 0.09 |
| Lantern | 6.58 to 6.60 | 0.83 to 0.77 | 1.53 to 1.57 | 0.12 to 0.10 |
| Avocado | 12.39 to 11.99 | 1.10 to 0.91 | 2.61 to 2.52 | 0.19 to 0.15 |
| BoomBox | 14.11 to 13.84 | 1.12 to 0.94 | 3.69 to 3.68 | 0.19 to 0.13 |
| DamagedHelmet | 16.41 to 16.04 | 1.09 to 0.87 | 4.59 to 4.36 | 0.17 to 0.13 |
| BrainStem | 13.68 to 13.26 | 0.93 to 0.81 | 7.72 to 7.36 | 0.15 to 0.12 |
| VertexColorTest | 19.35 to 18.38 | 2.08 to 1.37 | 4.04 to 3.87 | 0.38 to 0.23 |

The new table with the old pixel-at-a-time loop, or the old tables with the lane loop,
gave about half the gain. `simd_gather` was no better than eight scalar loads.

### Supersampling still views

**Problem.** The bright dotted lines along seams such as the DamagedHelmet visor are
bevels in the model that are narrower than a pixel and reflect the environment. They are
not cracks in the rasterizer: depth is continuous there, and they fill in as a line when
rendered at higher resolution.

**Change.** `--supersample` (`ae99ed9`, `89f343f`) draws a still view at twice the width
and height and averages each four samples after the tonemap curve. `RASTER_SSAA=1` turns
it on in `bench frame`.

**Result.** The dotted line becomes much fainter, with some unevenness left. It is off
by default, so no output changes without it. Medians of 3 runs with 8 workers and soft
shadows, in ms, against the normal frame with anti-aliasing:

| Scene | 640x480 off | on | 1280x960 off | on | 1920x1080 off | on |
|---|---|---|---|---|---|---|
| obj | 3.41 | 11.99 | 12.18 | 43.33 | 15.95 | 57.82 |
| DamagedHelmet | 5.68 | 16.84 | 17.87 | 49.96 | 22.12 | 64.49 |
| BrainStem | 9.52 | 15.74 | 15.87 | 35.58 | 18.38 | 45.02 |
| VertexColorTest | 4.68 | 14.66 | 16.46 | 57.66 | 20.92 | 76.29 |

### Optional x86-64-v4 build

**Change.** `3ee2432` gives `build` and `bench` a microarch parameter defaulting to
x86-64-v3: `just build x86-64-v4`. Passing it as `microarch=x86-64-v4` silently builds
v3 (positional parameter), which cost one bogus A/B round.

**Result.** Medians of 11 alternating runs, 1920x1080, in ms; checksums unchanged:

| Scene | v3 | v4 | 640x480 v3 | v4 |
|---|---|---|---|---|
| obj | 11.67 | 10.61 | 2.77 | 2.65 |
| Duck | 4.41 | 4.68 | 1.09 | 1.07 |
| Lantern | 6.33 | 6.02 | 1.38 | 1.36 |
| Avocado | 11.29 | 11.32 | 2.50 | 2.44 |
| BoomBox | 13.58 | 13.73 | 3.43 | 3.35 |
| DamagedHelmet | 15.97 | 15.81 | 4.08 | 3.96 |
| BrainStem | 13.12 | 12.31 | 6.55 | 6.38 |
| VertexColorTest | 17.93 | 17.63 | 3.78 | 3.37 |

### Terminal cell encode

**Change.** `8ee6fe9`, `b68dcfa` and `d74a6ca`: whole-pixel box averages when the fit
divides evenly, cell glyphs picked from subset sums, and digit-table color and cursor
writing.

**Result.** Emitted bytes are unchanged (`bench present` checksums and byte counts
identical). Duck at 200x50, medians of 11 after a warmup invocation (first-invocation
numbers are frequency ramp-up and read several times higher): Quadrant 1.34 to 0.55 ms,
Half 0.90 to 0.31, Braille 1.44 to 0.41.

**Not kept.** The PNG path (Kitty/iTerm2, ~4 ms) was left untouched: a lower deflate
level would change the byte stream, which needs a decode-and-compare gate.

### Texture creation and mip building

**Change.** `1a06f17` hoists texel layout math out of the per-texel loops, `9377101`
encodes mip averages with the sRGB table instead of `powf`, `2f1d454` packs decoded
images four pixels at a time, and `bf695b0` copies texels tile by tile. Mip levels are
byte-identical to the old algorithm (new reference test on odd sizes in every layout and
color space).

**Result.** Load wall time (`bench gltf`, taskset one core, medians of 7):

| Model | before | after |
|---|---|---|
| DamagedHelmet | 442 ms | 232 ms |
| BoomBox | 485 ms | 281 ms |
| Lantern | 441 ms | 280 ms |
| Avocado | 295 ms | 168 ms |

**Not kept.** Parallel texture creation was not done here: JPEG decode is about a third
of the remaining load, but the sixteen texture call sites are interleaved with material
error handling and share one arena allocator, so it needed a restructure of the glTF
material build rather than an executor call. See
[Parallel texture build](#parallel-texture-build).

### Skinned animation in lanes (negative)

**Change tried.** Skinning eight vertices at a time in SIMD lanes.

**Result.** It doubled the `anim` stage on BrainStem (0.34 to 0.68 ms at 1920x1080, 0.35
to 0.73 at 1280x720, medians of 11). Output was unchanged.

**Why not.** The joint-matrix gather and transposes cost more than they save, and the
scalar loop was already being vectorized. Dropped and reverted; the ceiling was only ~3%
of frame anyway.

### Texture prefetch (negative)

**Change tried.** Prefetching the paired second quad's texel lines while shading the
first.

**Result.** Draw stage, DamagedHelmet/Avocado/BoomBox, medians of 15 alternating runs:
draw was 8-21% slower at 1 and 8 workers.

**Why not.** The latency window is one slot sample, and the hardware prefetcher already
covers the tiled texel runs. Dropped; it lived only in scratch.

### Parallel texture build

**Change.** The glTF loader decodes and mip-builds textures on up to eight threads
before the material decoder takes them, so material error handling is unchanged. Loaded
texels are unchanged (`bench gltf` checksums).

**Result.** `bench gltf` wall time on 8 cores, medians of 7 alternating runs:

| Model | serial | parallel |
|---|---|---|
| DamagedHelmet | 254 ms | 110 ms |
| BoomBox | 291 ms | 115 ms |
| Lantern | 307 ms | 116 ms |
| Avocado | 170 ms | 78 ms |
| Duck (one texture) | 15 ms | 15 ms |

### Whole-program profile

**Setup.** i5-11320H, 8 threads, `performance` governor,
`-o:speed -microarch:x86-64-v3`, `bench frame` medians of 5 runs,
`perf record --call-graph=dwarf` on the same commands.

**Frame stages, ms:**

| Scene | Size | Total | Shadow | Draw | Present |
|---|---|---|---|---|---|
| DamagedHelmet | 1920x1080 | 15.3 | | 14.4 | 0.77 |
| BrainStem (animated, pose 0.46) | 1920x1080 | 14.0 | 2.1 | 10.5 | 0.80 |
| Duck | 1920x1080 | 4.9 | | 4.2 | 0.70 |
| BoomBox | 1920x1080 | 15.3 | | 14.4 | 0.82 |
| `obj` | 1920x1080 | 15.4 | | 13.9 | 1.37 |
| StainedGlassLamp (transmissive 24.1) | 1920x1080 | 31.5 | | 6.4 | 0.76 |
| DamagedHelmet | 3840x2160 | 55.0 | | 51.9 | 3.2 |
| BrainStem | 3840x2160 | 36.6 | 2.1 | 30.5 | 3.2 |

Workers 1, 2, 4, 8 at 1920x1080: DamagedHelmet 62, 34, 19, 18 ms; BrainStem 44, 25, 19,
14 ms. About 6.7 of 8 threads are busy. A frame makes 5 (still) to 9 (animated) executor
dispatches; a sleeping worker takes 20-85 us to wake, and the caller waits 35-150 us for
the last tile.

**Hot spots:**

- Stills: trilinear sampling 35%, quad shading 10%, deferred raster 6%.
- Animated: deferred raster 18%, shading 11%, tile worker 9%, tonemap 6%.
- Transmissive: the frame copy and its mip chain are built serially every frame, 9-10 ms
  at 1920x1080.
- Terminal cells: `box_average` is 16% of the frame with its software `math.ceil`
  (another 5%).
- Terminal PNG images (no shared memory): deflate 16%, PNG filtering 4%.
- Showcase window (then `--demo`): trilinear 26%, backdrop sky points 9%.
- Load: mip building is 21-42%, PNG unfiltering up to 46%.

**Allocations and memory.** Frame loops allocate next to nothing (window, terminal,
`bench frame`). The showcase window made about 1200 allocations a frame inside SDL and
SDL_ttf, which do not show in CPU samples. Peak heap: BrainStem 106 MB, DamagedHelmet
201 MB, FlightHelmet 650 MB (textures 360 MB, much of the rest buffers of the images
that are being decoded at the same time).

Load wall time and peak RSS: FlightHelmet 0.6-1.1 s, 780 MB; DamagedHelmet 0.11 s,
200 MB; BrainStem 0.05 s, 50 MB. A 4096x2048 panorama takes 31 ms to read and 0.35 s to
convolve.

**Candidates** to try, in order of expected gain: transmission texture, cell
downsampling, PNG compression, mip building, parallel posing (at most 0.35 ms), spinning
before workers sleep (at most 0.6 ms).

Not worth changing: serial bloom scan, shadow bounds and bin prefix sums (under 0.1%);
bind-pose copies of static meshes (under 1% of memory); panorama convolution (under
0.5 s). Larger items left open: the animated shadow pass, backdrop sky points, `log2` in
mip selection (2%), decode buffers during load.

**Kept**, each with identical rendered pixels:

- **Transmission source** kept by the renderer, converted and mip-filtered on the
  workers: StainedGlassLamp transmissive stage 24-26 to 14-15 ms, frame 31-34 to
  21-24 ms. The faster mip filter also takes about 6% off loading FlightHelmet.
- **Cell downsampling** without `math.ceil`: terminal cell encodes 35-50% faster at
  large grids (240x66 quadrants 2.6 to 1.4 ms).
- **Terminal PNG** written as RGB, `Up` filter, level 2: 36 to 8.5 ms for a 1916x998
  frame, output no more than 5% larger. A pty run of BrainStem over the PNG path went
  from 17 to 29 fps.
- **Decoder working copies** of the encoded images freed as each image is done, not held
  until the model has loaded: FlightHelmet peak RSS 798 to 739 MB, load time unchanged.

**Not kept:**

- Hardware `floor` in texture coordinate wrapping (equal to `math.floor` for all 2^32
  inputs): Duck 4.56 to 4.44 ms, under the 5% needed to keep it.
- Spinning 5, 20 or 50 us before sleeping in the executor: no scene improved and
  BrainStem got up to 5% slower.
- Parallel posing was not built: posing is 0.6% of CPU samples, rigs are already posed
  once a frame, and BrainStem's parts are too small to split.

## 27 and 28 December 2026

### Dense models and a sharp moving picture

**Change.**

- **Early discard**: triangles outside the view, facing away or covering no pixel centre
  are dropped eight at a time from their positions alone. Of the chess set's 1.46
  million triangles, 145 thousand remain.
- **Finer shares**: large scenes are prepared in four shares per worker, and storage is
  no longer reserved for every source triangle.
- **One shading per pixel**: the visibility buffer of a tile holds up to 32 draws
  instead of being shaded whenever the draw changes.
- **Texel lookup in lanes** for clamped, mirrored, wrapping and nearest sampling.

**Result.** Measured with `bench frame` at 1280x720, soft shadows and anti-aliasing on.
Every checksum is unchanged.

| Model | Before, ms | After, ms |
|---|---|---|
| ABeautifulGame | 79.2 | 31.7 |
| CarConcept | 41.6 | 26.9 |
| ChronographWatch | 33.6 | 23.9 |
| DamagedHelmet | 10.4 | 10.0 |
| BrainStem | 11.0 | 9.9 |

The window holds 30 fps, not 60, at no less than 70 percent. The scaler also tells fixed
cost from pixel cost by comparing two sizes.

**Why.** Upscaling softens the picture from the first step. Mean horizontal gradient of
a frame drawn smaller and scaled up bilinearly, relative to a full-size one:

| Model | 85% | 70% | 60% |
|---|---|---|---|
| ABeautifulGame | 79% | 74% | 69% |
| CarConcept | 62% | 51% | 46% |
| ChronographWatch | 89% | 85% | 83% |

**Not kept.** Catmull-Rom scaling adds 5 to 12 points without a consistent gain in PSNR,
so it was not built.

### Every material shaded in lanes, packed maps read once

**Change.**

- **Transmission, iridescence, anisotropy and unlit** materials are shaded eight pixels
  at a time. The scalar path took 40-55% of the samples of such models; it is now only
  the reference the tests compare against.
- **Transmissive surfaces are deferred** like the others, so hidden layers of glass are
  not shaded.
- **Occlusion packed with metallic-roughness** in one image is loaded and sampled once.
  Peak memory of ABeautifulGame: 1775 to 1533 MB.

**Result.** Measured with `bench frame` at 1920x1080, soft shadows and anti-aliasing on.
Every checksum is unchanged.

| Model | Speedup |
|---|---|
| UnlitTest | 4.1x |
| SunglassesKhronos | 2.1x |
| CarbonFibre | 2.0x |
| IridescentDishWithOlives, IridescenceAbalone, MosquitoInAmber | 1.7x |
| USDShaderBallForGltf, GlassBrokenWindow | 1.6x |
| TransmissionTest | 1.3x |
| ChronographWatch, CommercialRefrigerator | 1.2x |
| ABeautifulGame, BoomBox, WaterBottle, SheenWoodLeatherSofa | 1.05-1.07x |

**Not kept.** A vector `cos` for the iridescence term gained 2-5% on iridescent models
only and was dropped for `math.cos`. `core:math` and `core:simd` have no vector `exp`;
calling the scalar one instead of `wide.exp` cost up to 8%.

### Simplified meshes while the picture moves

**Change.** Meshes of 2048 triangles or more get up to six simplified index lists when
the window loads them. A moving frame uses the coarsest that strays less than half a
pixel; still pictures, the terminal and the benchmarks draw the full mesh.

**Result.** Dragging in the window at 1920x1080, against a full-mesh frame of the same
view:

| Model | Triangles | Frame rate | PSNR |
|---|---|---|---|
| ABeautifulGame | 1,499,072 to 584,942 | 26 to 33 fps | 50 dB |
| TransmissionTest | 128,775 to 43,164 | 32 to 41 fps | 50 dB |
| CarConcept | 213,347 to 208,402 | 30 fps | 64 dB |

TransmissionTest is also drawn larger, 1498x842 instead of 1344x756. Making the levels
takes 0.5 s for ABeautifulGame and under 0.2 s for the others tried. With normals
weighted 0.5 instead of 2, the reflections of CarConcept changed visibly (33 dB).

**Not kept.** Drawing the scenery after the opaque surfaces, only where they leave it
open. Pixels were identical, but frames were 0-4% faster at best, zoomed in, and blended
models needed a pass more.

### Each block of pixels shaded once

**Change.**

- **One shading a quad.** A 2x2 quad was shaded once for each triangle in it, as every
  triangle has its own mip level: 1.3 (sofa) to 2.3 (chess) times per quad. Texture
  lookups now take a level per pixel. This alone saves 7-14%.
- **Empty tiles and rows are rejected** by the edge equations. ToyCar walked 16.4
  million quads to find 1.1 million covered ones, and 60% of its triangle-tile pairs
  held no pixel.
- **Edge values** converted to float in lanes; AVX2 has no such instruction.
- **Sheen** computes the `pow` that depends on the roughness alone once a batch.
- **The frame copy for transmission** is quantized eight pixels at a time.

**Result.** User-mode CPU cycles a frame, `bench frame` at 1920x1080, soft shadows and
anti-aliasing on, load time subtracted. Unlike times they do not follow the clock, which
drops as this machine heats up. All 55 sample models render the same pixels as before.

| Model | Before, millions | After, millions | Change |
|---|---|---|---|
| ToyCar | 2402 | 1956 | -19% |
| ABeautifulGame | 1061 | 885 | -17% |
| SpecularSilkPouf | 471 | 422 | -10% |
| CarConcept | 919 | 828 | -10% |
| SheenWoodLeatherSofa | 1227 | 1120 | -9% |

**Not kept.** Hierarchical Z (2-5% slower), prefetching the next triangle of a tile
(0.4-2%), leaving a row behind the last edge (no gain), a depth test in lanes and
perspective weights computed only for visible quads (about 1% each).

### Smooth surfaces shaded coarsely in motion

**Change.** While the window's picture moves, one pixel of each 2x2 quad is shaded
first. If it is within 10 percent of the quads around it, the other three follow the
gradient; otherwise they are shaded too. Still pictures, screenshots and the terminal
shade every pixel, bit for bit as before.

**Result.** User-mode CPU cycles a frame, `RASTER_COARSE=0.1 bench frame` at 1344x756,
the size a drag in a 1920x1080 window often gets. The last column is the share of pixels
with a colour channel off by more than 4 of 255.

| Model | Every pixel, millions | Coarse, millions | Change | Pixels off by > 4 |
|---|---|---|---|---|
| ToyCar | 1179 | 902 | -23% | 0.20% |
| SpecularSilkPouf | 249 | 198 | -21% | 0.16% |
| CarbonFibre | 183 | 166 | -9% | 0.12% |
| SheenWoodLeatherSofa | 620 | 581 | -6% | 0.70% |
| ABeautifulGame | 596 | 574 | -4% | 0.18% |
| DamagedHelmet | 221 | 222 | 0% | 0.07% |
| CarConcept | 524 | 530 | +1% | 0.39% |

- **The limit is a trade.** At 20 percent the sofa gains 23% and the car 5%, but the
  pattern of the cloth smudges visibly.
- **CarConcept has little to gain:** shading a quarter of all its pixels, whatever they
  show, would save 14%. Most of its frame is geometry, and its paint sparkles.
- **A sixteenth of the pixels is probed first,** so a detailed tile falls back to full
  shading early. Without that, DamagedHelmet lost 2% even at 20 percent.

### Hidden triangles cost less

**Problem.** Of the 213,000 triangles of CarConcept, 111,000 reach the tiles, which look
at 185,000 pairs of triangle and tile; only 19,000 of those show a pixel in the end.

**Change.**

- **Attributes are fetched last,** once a tile is done and only for triangles that show
  in it. Three vertices with 24 attributes each used to be shaded and copied for every
  triangle. This saved 10% on the car and 15% on the chess set.
- **A tile keeps the depth of its farthest pixel** and skips triangles behind it: 62% of
  the pairs of the car. It is looked up again every 16 triangles, which is safe as
  pixels only get nearer. Hierarchical Z follows every write instead, and that cost more
  than it saved.
- **Triangles wait as 76 bytes,** corners, depths and a box, not 488. Their edges are
  set up when a tile draws them. Projection reuses the eight lanes of the early discard.

**Result.** User-mode CPU cycles a frame, `bench frame` at 1920x1080, soft shadows and
anti-aliasing on, load time subtracted. All 55 sample models render the same pixels as
before.

| Model | Before, millions | After, millions | Change |
|---|---|---|---|
| CarConcept | 837 | 670 | -20% |
| ABeautifulGame | 886 | 736 | -17% |
| CommercialRefrigerator | 912 | 858 | -6% |
| BrainStem | 282 | 268 | -5% |
| ChronographWatch | 633 | 611 | -3% |
| ToyCar | 1971 | 1915 | -3% |
| SheenWoodLeatherSofa | 1138 | 1139 | 0% |
| AlphaBlendModeTest | 686 | 696 | +2% |
| Duck | 93 | 94 | +2% |

**Not kept.** Sorting the triangles of a tile front to back would raise the share
skipped to 72% on the car and from 12% to 40% on ToyCar, but where depths tie another
surface could win.

### Edge smoothing and texture lookups

**Change.**

- **Brightness is worked out once.** The filter used to derive it from the colours for
  each neighbour and each step along an edge. A band of 16 rows now writes it to a strip
  of bytes first, looks for edges 32 pixels at a time and follows horizontal ones 16 at
  a time. Pixels with nothing to blend skip the blend.
- **Mip levels** of a quad's four lanes are planned together. `core:math` has `log2` for
  one value at a time; the four-lane version gave the same bits for all 268 million
  floats from 1 to 2^32 and takes 2 ns a value instead of 13.
- **Texel positions** fold u and v in one step, and once for both mip levels.
- **Nearest filtering** decodes its texels in lanes, and derivatives are no longer
  copied where a material has no texture transform.

**Result.** User-mode CPU cycles a frame, `bench frame` at 1920x1080, soft shadows and
anti-aliasing on, load time subtracted. All 55 sample models render the same pixels as
before.

| Model | Before, millions | After, millions | Change |
|---|---|---|---|
| CarbonFibre | 352 | 315 | -11% |
| CommercialRefrigerator | 863 | 784 | -9% |
| CarConcept | 654 | 599 | -8% |
| DamagedHelmet | 411 | 377 | -8% |
| ABeautifulGame | 745 | 684 | -8% |
| PotOfCoals | 572 | 527 | -8% |
| SheenWoodLeatherSofa | 1147 | 1062 | -7% |
| TransmissionTest | 2155 | 2009 | -7% |
| ChronographWatch | 612 | 576 | -6% |
| ToyCar | 1941 | 1852 | -5% |
| BrainStem | 271 | 264 | -3% |
| Duck | 93 | 91 | -2% |

The edge filter alone, in milliseconds of a frame:

| Model | Before | After |
|---|---|---|
| CarConcept | 3.3 | 2.1 |
| SheenWoodLeatherSofa | 2.8 | 1.4 |
| ABeautifulGame | 2.1 | 1.0 |
| DamagedHelmet | 1.9 | 1.3 |
| Duck | 0.4 | 0.4 |

**Not kept.** One brightness plane for the whole picture (an extra sweep over memory,
2-4% slower for Duck), a second or no cache entry for mip levels (no gain). What is left
of a lookup is mostly waiting for texels.

### Memory and loading

**Problem.**

- **Decoding leaves holes.** The C library kept hundreds of megabytes that image
  decoding had freed.
- **Images were not shared.** A texture used by several materials was decoded and stored
  for each of them.

**Change.**

- `malloc_trim` hands freed memory back after a load.
- Images are shared.
- **The rest pose** of a model that does not move, 154 MB for the chess set, is freed,
  and arrays are cut to size.
- **Three bytes a texel** for opaque textures, once a model has more than 256 MB of
  them. It costs up to 5% of the frame time, so smaller models keep four.
- **Shadow triangles** are 52 bytes, not 144; their edges are set up per tile.
- **Simplified meshes** are kept in `raster-odin/lod` in the user's cache directory,
  named after a hash of the mesh, up to 512 MB. Checking the hash takes 6 ms for the
  chess set, against 600 to simplify it.

**Result.** Resident memory of the window with a model loaded, 1280x720:

| Model | Before, MB | After, MB |
|---|---|---|
| ABeautifulGame | 1501 | 904 |
| CarConcept | 988 | 243 |
| DamagedHelmet | 302 | 271 |
| SheenWoodLeatherSofa | 287 | 223 |
| ToyCar | 240 | 206 |

Loading a model on eight threads, in milliseconds. The simplified meshes come from the
cache in the last column:

| Model | Before | First load | Later loads |
|---|---|---|---|
| ABeautifulGame | 1620 | 1500 | 920 |
| CarConcept | 480 | 240 | 150 |
| SheenWoodLeatherSofa | 140 | 140 | 145 |

Shadows that sharpen near the caster cost 2-4% of the cycles of a frame: a point at the
edge of a shadow reads its 64 depths twice.

### Panorama backdrop

**Problem.** Each ray of the sky went alone through a sampler that works on eight points
at once.

**Change.** The rays of eight points are looked up together. The photographed sky keeps
every bit.

**Result.** Drawing a sky that fills 1920x1080, in milliseconds:

| Sky | Before | After |
|---|---|---|
| As photographed | 11.2 | 4.1 |
| Sun moved, sky recoloured | 19.8 | 9.7 |

**Sharper panorama.** Since then a panorama is looked up at every pixel, not every
second one, from a map of 2048x2048 instead of 1024x1024 texels, and laid on the floor.
For the usual view of the helmet at 1920x1080 that takes 8.3 ms, against 6.2 before.
Written straight forward it took 18: colours went through the display curve and back,
and shadows were worked out at every pixel. Now light goes into the frame as it is, and
only the shade on the floor is worked out at every second pixel. The map is in half
precision, 32 MB, and is made on eight threads. A 4096x2048 panorama loads in 470 ms.

**Moving the sun** takes 4-6 ms: two modelled skies of 32x32 directions at 1.4 ms each,
and the lighting maps scaled by the change between them. The glow around the sun moves
in those maps too. For that they are made a second time without it, which adds 60 ms to
the 260 a panorama takes to load, off the main thread.

### Interiors: cut-outs, backdrop and size control

**Problem.**

- **Cut-outs** were shaded in full for each triangle before their alpha was looked at,
  took a quarter of the frame and came first, so walls hid nothing of them. Each also
  had the tile shaded that was collected so far, ten times per tile.
- **The backdrop** was drawn first and then covered.
- **Size control** waited for eight frames, two seconds of them after a switch, and
  "sharp" stopped at 70 percent even at 9 frames per second.

**Change.**

- Only the alpha of cut-outs is read while visibility is worked out.
- The backdrop follows the solid surfaces and skips what they hide.
- Size control settles after four frames that take more than twice the budget, and may
  go to 50 percent when the rate would be less than half.

**Result.** Sponza from inside, turning, in the window at 2880x1652, on eight threads.
User-space cycles per frame in millions, which do not change with the clock:

| Step | 50% of each side | Full size |
|---|---|---|
| Before | 1475 | 5616 |
| Cut-outs after solid surfaces, shaded once | 1146 | 4708 |
| Backdrop behind surfaces, one scan per tile | 1038 | 4407 |

Pictures at rest are the same bit for bit in eleven scenes, with cut-outs, glass,
blending, occlusion and panoramas. Typical frames took 85-125 ms before and 35-60 after
with "sharp", 60-75 and 20-34 with "smooth, 60 fps".

Memory is not what limits this scene: 5% of the cycles wait for a cache miss and less
than 1% for an address, as the textures already lie in huge pages. Turning coarse
shading off costs 27%.

### Pixels reused between frames

**Change.** While only the camera moves, one 2x2 quad in each block of four is shaded.
The others take their colours from the last frame where their depth is found again, no
edge runs through them there, and the shaded quad still looks as it did, to within 10%.

**Result.** `bench moving` in Sponza from inside, soft shadows, eight threads, against
every pixel shaded. The processor was throttling, so only the shares compare:

| Motion | 1280x720 | 1920x1080 | Lowest PSNR |
|---|---|---|---|
| turn | -28.8% | -28.1% | 43.5 dB |
| strafe | -27.8% | -31.8% | 44.1 dB |
| fly | -30.5% | -25.5% | 42.1 dB |

With coarse shading in both, turning and flying take 24-25% less. Around single models
at 1280x720: helmet -21%, duck -16%, car -11%, chess set -11%.

**Choices.**

- **One pixel per quad** instead of whole quads leaves as few to shade, but saves less:
  pixels from many places cost more each.
- **Edges** held half of the error in 0.5% of the pixels. Leaving them out took 1% of
  the quads and gained 2 dB.

**Not kept.**

- **A sharper filter** than the bilinear one gained 0.3 dB and cost as much time as it
  saved.
- **Smaller frames put together to a full one** were worse than stretching them while
  flying forward.

### Reflections blocked by the model

**Change.** A grid of up to 100 cells a side holds how much of the surroundings each
place sees, and where that lies, from 64 directions. Reflections of the environment are
dimmed by it.

**Result.** `RASTER_OPENNESS=1 RASTER_SOFT_SHADOWS=1 bench moving` at 1280x720, medians
of four alternating runs, against the same light with nothing blocked:

| Scene | Every pixel shaded | Pixels reused |
|---|---|---|
| Sponza from inside, turn | +6% | +3% |
| Helmet, orbit | +6% | 0% |

The grid takes 177 ms to make for Sponza, 137 for the duck and 323 for the chess set
with its 1.5 million triangles, on eight threads, so it is not kept on disk.

**Not kept.**

- **Diffuse light** dimmed the same way left the hall almost black, as no light bounces
  between the walls.
- **Reflections below the surface** faded alone, without a grid, hardly changed the
  bright fringes.

## 29 December 2026

Both entries were measured on an i5-11320H, window 2880x1652, 90 Hz, quality "smooth".

### Input while sharpening

**Problem.** A pass that sharpens a resting view ran to its end with input waiting: up
to 77 ms (DamagedHelmet), 228 ms (Sponza) and 246 ms (CarConcept).

**Change.** Between tiles, at most once a millisecond, the drawing thread looks for a
click, the wheel, a key, a dropped file, a resize or a quit, and in the free camera for
pointer motion too. If there is one, the pass stops. The half-drawn image is left out of
the average and drawn again later.

**Result.** Input reaches the screen in a median 23 to 29 ms, worst 60 ms.

### Even pacing and resting memory

**Problem.** A target of 60 frames a second does not divide a 90 Hz display. The large
buffer of the supersampled first picture stayed allocated while the window rested.

**Change.** Each moving picture is held for a whole number of display refreshes, the
same for every picture and no shorter than the frame rate asks, so 60 is shown at 45 on
90 Hz and the overlay says so. The supersampling buffer of a first picture or a
screenshot is freed after use.

**Result.**

- Moving pictures on 90 Hz are 22.2 ms apart in median (45 a second).
- Resting memory:

| Model | Before, MB | After, MB |
|---|---|---|
| DamagedHelmet | 793 | 563 |
| Sponza | 1004 | 807 |

### Magnification filter at level 0

**Problem.** At LOD 0 and below (magnification) a Linear mag filter fell through to
the minification filter, so a texture with a Nearest minification filter sampled
nearest-neighbour even though its mag filter said Linear.

**Change.** `filter_plan` returns the mag filter at level 0 whenever the clamped
LOD is 0, for every minification filter.

**Result.** `pbr-profile` and DamagedHelmet checksums are unchanged. Duck changes
where its sampler magnifies: `bench frame` with 2 frames, hard and soft shadows:
640x480 `52a5000c6beac61f` (unchanged), `f5fa1bb14328283a`; 1920x1080
`dbd832f4625fd351`, `a0193f6b75846332`.
