# PBR performance history and visual reference

This file is the project's shared visual/numeric progress record for the
rasterizer's physically-based path. It answers two questions:

1. **What should I see right now?** — expected framebuffer checksums and
   how to dump and view actual frames.
2. **How did we get here?** — the optimization trajectory with measured
   effects. No claim below is trusted without same-session before/after
   `perf stat` A/B pairs; see "Methodology".

All checksums are bit-identical anchors: any pixel change anywhere in a
variant's frame changes its checksum. Timings are host-specific (this
machine drifts ~20% between sessions); checksums do not drift.

## Reproducing the numbers

```sh
# Timings + checksums for all variants (640x480, 11 measured frames):
./build/release-native/raster_texture_benchmark pbr-profile 640 480 11 all

# Same, but sampled by perf after setup/warmup (paired A/B methodology):
./build/release-native/raster_texture_benchmark pbr-profile 640 480 11 full wait
# ... attach `perf stat`, then send a newline to release the run.

# Dump every rendered variant frame as TGA for visual inspection:
RASTER_PBR_DUMP_DIR=/tmp/pbr-frames \
  ./build/release-native/raster_texture_benchmark pbr-profile 640 480 3 all
# Writes pbr-<variant>-<WxH>.tga files; any image viewer opens them.
# The dump is the true frame: the file's pixel FNV equals the reported
# framebuffer checksum.

# Interactive view (crate with normal mapping + IBL):
RASTER_PBR_PROP=crate RASTER_PBR_MATERIAL=materials/pbr_demo.rmat just free-look

# Threaded PBR: same scene through TileRenderer (N workers), all variants:
./build/release-native/raster_texture_benchmark pbr-profile-tiled 640 480 11 all 8
# Usage: pbr-profile-tiled [width [height [reps [variant [workers [wait]]]]].
# Checksums must equal the serial table below; the pool is shared across
# variants and warmed once so early variants don't absorb thread ramp-up.
```

## Threaded scaling (full-material, 640x480)

Serial and tiled PBR are bit-identical by test
(`PBR environment changes the image and stays tiled-identical`) and by
checksum on the profile scene at 1/2/4/8 workers, all 8 variants. Medians
from separate per-configuration processes (3 rounds):

| Workers | Median | Speedup vs serial |
|---|---|---|
| serial | ~57 ms | 1.0x |
| 1 | ~57 ms | 1.0x (no tiled overhead) |
| 2 | ~30 ms | ~1.9x |
| 4 | ~16 ms | ~3.5x |
| 8 | ~15 ms | ~3.8x |

### Scaling ceiling analysis

Same-session `perf stat` (wait mode, per-render normalization): tiled/4
executes only ~1.6% more instructions per frame than serial (binning and
tile-loop overhead are negligible), but ~30% more CPU cycles for the same
work — per-core IPC falls from ~2.5 to ~1.95 under 4-way sharing. The
shadow pass was exonerated as the limiter (disabling it leaves efficiency
unchanged at 74%), and prepare/bin measure ~0.25 ms. Conclusion: there is
no significant serial section left to parallelize and no work inflation
to remove; scaling tops out at the 4 physical cores (plus SMT scraps),
with the remainder being shared LLC/bandwidth pressure inherent to the
pixel workload. At 1920x1080 the tiled path even exceeds 4x (cache
locality beats serial bandwidth). Do not chase this further on this
machine without new counter-evidence; larger core counts scale it
linearly up to their own memory-system limits.

Note: `RASTER_PROFILE=1` phase timings distort absolute raster time
(per-quad shared-counter atomics under threading plus warmup ramp); use
`perf` wait-mode pairs for claims, as in Methodology.

## Expected checksums (all resolutions share per-resolution values)

Reference values at 640x480. `specular IBL only` and `full material` no longer
match the C++ renderer, on purpose: see "Near-integer mip blends sample one
level" and "Environment maps fold at their border".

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

If your run prints different checksums, the rendered output changed:
treat it as a regression until proven otherwise.

## Trajectory (full-material, 640x480 medians)

| Commit | Change | Measured effect |
|---|---|---|
| `30d0c5e` | Batch linear trilinear sampling across PBR quads | baseline ~80–87 ms/frame |
| `0f79f64` | Skip alpha in PBR quad sampling | ≈ −7–9% cycles |
| `5e075ce` | Vectorize PBR quad texture coordinates | ≈ −2–7% cycles |
| `e562bbb` | sRGB branch hoist + batched specular IBL sampling | ≈ −8–11% cycles |
| `7d291ac` | Factor tiled bilinear gather addresses | ≈ −1–2% cycles |
| `8b377b8` | Uniform-LOD fast path in specular quad sampler | ≈ neutral (−0.4% full, −2.4% specular-only) |
| `6e1262d` | Vectorize IBL setup (reflection, octahedral, DFG); frame dump + perf history | ≈ −2.7% full cycles (5/5 pairs), ≈ neutral DFG tail |
| `c376ffd` | Vectorize `perturb_normal` | ≈ −4.4% full cycles (5/5 pairs), −1.3% instructions |
| `076d50e` | Threaded PBR profile mode with checksum parity | parity at 1/2/4/8 workers; ~3.8x on 4 cores |

Later rows rest on earlier ones; effects are each measured against their
immediate parent with 5× alternating `perf stat -e cycles,instructions,…
… wait` pairs. Single-run wall times are noisy on this host; only the
paired counters are cited as evidence.

### In progress (uncommitted at the time of writing)

- Clearcoat PBR lobe, direct light only (slice 1): bit-identical checksums
  with coat at 0, new hand-case/scene/parse tests; gated legacy path keeps
  the taken branch at saturate plus one predicted call-site branch.
- Clearcoat specular IBL (slice 2): roughness-indexed coat fetch sharing
  the reflection UVs, `apply_coat_specular_irradiance` anchor-tested, IBL
  scene coverage with serial/tiled parity. Measured feature cost with the
  coat off: ≈ +1.5% cycles / +2.9% instructions on full PBR (paired A/B,
  5/5 pairs same direction) with zero checksum drift; coat users pay one
  uniform-LOD quad fetch plus the lobe. IBL diffuse attenuation under the
  coat remains future work.

## Expected visuals

- **Interactive crate** (`RASTER_PBR_PROP=crate` + demo material):
  small hammered highlights shifting across each face (normal mapping),
  cool sky tint on up-facing surfaces with darker ground bounce (IBL),
  and a broad view-dependent specular sheen that broadens/dims with
  roughness (`roughness 0.65`, `metallic 0.0`, `env_specular 1.0`).
  Unset `RASTER_PBR_MATERIAL` for the diffuse/checker comparison view.
- **Headless frames**: `RASTER_PBR_DUMP_DIR` TGAs listed above;
  `pbr-full-material-*.tga` is the canonical "what the renderer draws".
- **Per-variant isolation**: `pbr-profile … <variant>` renders with one
  optional map at a time (`direct`, `mr`, `normal`, `diffuse-ibl`,
  `specular-ibl`, `full`, plus `diffuse`/`diffuse-srgb` controls), so a
  visual change can be attributed to a specific map.

## Methodology (for future entries)

1. Measure before optimizing: same-session binaries, 5× alternating
   `perf stat … wait` pairs, report cycles + instructions + checksums.
2. Preserve bit-identical output: scalar-equivalence tests plus
   unchanged `pbr-profile` checksums, or cover the change with tests.
3. Keep legacy diffuse as the default; PBR stays opt-in.
4. No `std::vector` in hot paths unless justified.
5. Commit only when explicitly asked.

## Odin port (M7): bit-identical checksums, first timings

The Odin tree (`main`) reproduces all 8 `pbr-profile` checksums bit-for-bit
through both its serial renderer and its threaded tiled renderer
(`render_scene_tiled`, 1/2/4/8 workers). Parity is pinned by
`test_m6_gate_tiled_matches_serial` (all 8 variants at 640x480) plus serial
vs tiled frame equality in the scene tests.

### Running it

```sh
just bench                                # builds ./bin/bench
./bin/bench pbr-profile 640 480 11 all        # serial, all variants
./bin/bench pbr-profile 640 480 11 full 4     # tiled, 4 workers
./bin/bench pbr-profile 640 480 11 full 0 wait # perf attach point (reads a line from stdin to release)

# Dump every rendered variant frame as TGA for visual inspection:
RASTER_PBR_DUMP_DIR=/tmp/pbr-frames ./bin/bench pbr-profile 640 480 3 all
# Writes pbr-<variant>-<WxH>.tga files; the file's pixel FNV equals the
# reported framebuffer checksum.
```

`RASTER_NO_SHADOW=1` disables the shadow pass, like the C++ bench.
`RASTER_WORKERS` is honored by the library entry but the bench takes its
worker count from the command line instead.

### C++-vs-Odin checksum table (640x480)

Every cell is the same framebuffer (as of the port; the reference values above
are the current ones):

| Variant | C++ | Odin serial | Odin tiled/4 |
|---|---|---|---|
| direct only | `fe23087f57cbf7ea` | `fe23087f57cbf7ea` | `fe23087f57cbf7ea` |
| metallic-roughness only | `edc7cc941a2b1a3a` | `edc7cc941a2b1a3a` | `edc7cc941a2b1a3a` |
| normal map only | `e236de371151c24c` | `e236de371151c24c` | `e236de371151c24c` |
| diffuse IBL only | `06d88ad8d4a9f40a` | `06d88ad8d4a9f40a` | `06d88ad8d4a9f40a` |
| specular IBL only | `94a34111999c22ce` | `94a34111999c22ce` | `94a34111999c22ce` |
| full material | `9beff7c1d4f42477` | `9beff7c1d4f42477` | `9beff7c1d4f42477` |
| diffuse baseline | `a67d2cd1c07d52a4` | `a67d2cd1c07d52a4` | `a67d2cd1c07d52a4` |
| diffuse with sRGB base | `7cd70c3b974807f5` | `7cd70c3b974807f5` | `7cd70c3b974807f5` |

### Odin timings (640x480, medians of 11, full material unless noted)

Serial, all variants (same session as the table above):

| Variant | Odin serial |
|---|---|
| direct only | ~38 ms |
| metallic-roughness only | ~48 ms |
| normal map only | ~50 ms |
| diffuse IBL only | ~53 ms |
| specular IBL only | ~66 ms |
| full material | ~100 ms |
| diffuse baseline | ~23 ms |
| diffuse with sRGB base | ~32 ms |

Threaded scaling is workload-identical to C++ (bit-identical frames), but
absolute Odin serial is slower than C++ (~100 vs ~57 ms: scalar lanes,
bounds checks on, no AVX2 paths yet — M7 perf follow-ups). The box was
heavily loaded during measurement, so treat speedups as shape, not gospel:

| Workers | Median | Speedup vs Odin serial |
|---|---|---|
| serial | ~94–100 ms | 1.0x |
| tiled/1 | ~1.0x | 1.0x (no tiled overhead) |
| tiled/2 | ~48 ms | ~2.0x |
| tiled/4 | ~24–45 ms | ~2.2–4.1x |
| tiled/8 | ~23–143 ms | noisy under load |

Methodology for future Odin entries mirrors the C++ one (same-session
binaries, `wait`-mode `perf stat` pairs, checksums with every claim), run
against `./bin/bench` instead of the C++ benchmark binary.

## Odin SIMD pass (post-M7): vectorized quad lanes, still bit-identical

`src/wide` holds four-lane helpers with the exact scalar operation order
per lane (`core:simd` SSE2 baseline; the backend has no FMA there, so no
fusion drift): bilinear blend, trilinear mix, bilinear coordinates,
tangent-space perturb (zero-guarded), IBL reflection/octahedral/DFG
(scalar libm `exp2` per lane, vector tail), diffuse light apply, and
sRGB quantize-pack. Every helper has a scalar-vs-vector parity test; the
8-checksum gate plus the full scene suite re-pin the call sites.

Applied, in order, each gated by identical checksums:

| Change | Measured effect |
|---|---|
| RGB quad4 gathers/blends/mix over lanes (base, MR, normal, irradiance, coat) | full material ~96 → ~80 ms (−16%), 3/3 interleaved rounds same direction |
| PBR IBL block: perturb/DFG/reflection/octahedral/coat-DFG wide (same build as above) | included in the −16% |
| Packed quad4 + diffuse light/pack wide | diffuse baseline ~21.9 → ~19.6 ms (−10%), 3/3 rounds; full material unchanged as expected |
| Quad-level varyings interpolation (diffuse + PBR emit paths) | included above; no isolated regression (full −16% holds with it) |
| `-no-bounds-check` trial build | only ~−4% (92 vs 96 ms); not adopted, default build keeps checks |

Methodology: `taskset -c 7` pinned, interleaved scalar/vector binaries from
the same session (`git worktree` scalar baseline vs worktree under test),
11 measured reps, medians of medians; every number above carries identical
checksums. Absolute serial now ~80 vs ~57 ms C++ (was ~100): remaining gap
is the AVX2 rasterizer paths (M2-deferred wide-pair quads), gather
factoring, and C++-side hoists — not taken up here.

## Perf gap closure (post-SIMD): attribution tools + AVX2 pairs + gather + sRGB hoist

Attribution tooling first, then three checksum-gated steps. Baselines are
interleaved worktree builds on the same box (`taskset -c 7`), 5x
alternating `perf stat -e cycles,instructions` pairs; every number below
carries identical 8-checksum gates.

New bench modes (mirroring the C++ bench exactly, including its
comment/code mismatches where the code wins):

- `bench raster-stages [width [height [reps]]]` (defaults 1920x1080/7):
  five stages on one triangle, 8 stdout lines in fixed order
  (`median ... / N runs` x5, mask visits, depth writes, callback quads).
  Stage core lives in testable `src/raster/stages.odin`; validation
  errors match the C++ strings verbatim with exit 1.
- `bench shade-only [columns [width [height [reps]]]]` (defaults
  224/640/480/11): new `assets.make_grid_mesh` (exact port of
  `grid_mesh.hpp`, y==0 plane, +Y normals, 2 tris/cell), 4k checker
  texture, serial diffuse render with shadows. One stdout line with
  checksum; deterministic across runs
  (e.g. `shade-only serial: 128 triangles at 64x48, median 2.556 ms/frame (3 runs, 2 warmups), checksum=354acde57ca53068`).

| Change | Measured effect |
|---|---|
| AVX2 `barycentric_weights8` + wide-pair quad walk (exact C++ gate; scalar tails unchanged) | cycles median -0.4% (neutral), mean -3.1% across 5 pairs (-9.5, -7.7, -0.4, +0.3, +2.0); instructions +0.7%. Kept per the neutral rule: identical checksums, matches C++ structure. New `wide` oracle test mirrors `test_simd.cpp:40`; new 33x19 odd-viewport and 32x32 full-coverage rasterizer tests pin tails + wide path. |
| Factored tiled gather addresses (`tiles_x` hoist + per-axis offsets, same sums as `layout_index`) | cycles -11.5% mean, 5/5 pairs same direction (-12.1, -11.7, -10.2, -11.2, -12.1); instructions -19.7%. |
| sRGB branch hoist in quad samplers (duplicated srgb/linear loop bodies, no per-texel branch) | cycles -12.5% mean, 5/5 pairs (-15.0, -14.2, -8.6, -13.0, -11.8); instructions -10.3%. |

Cumulative wall-clock medians (taskset-pinned, 11 reps, full 8-checksum
gate green throughout):

| Variant | Before (SIMD commit) | After |
|---|---|---|
| full material | ~96 ms | ~65.5 ms |
| diffuse baseline | ~21.9 ms | ~16.5 ms |
| specular IBL only | ~66 ms (pre-SIMD table) | ~46.1 ms |

Remaining gap to C++ (~65 vs ~57 ms serial full) is now small: the C++
trajectory's unported remainder is batch specular IBL sampling shape
(already ported), leaving mostly codegen and bounds-check overhead. Odd
finding while testing: an odd-WIDTH viewport with an odd region start
writes one column outside its region (tiles are always even-aligned in
practice, so the C++ path has the same property); the new odd-viewport
test splits on an even boundary and asserts exact region/serial parity.

## Bench parity + gap assessment (post gap-closure)

Four C++ bench modes ported with exact stdout/stderr/exit-code fidelity
(`fetch` default with layout/order filters and the literal-`fetch` quirk,
`scene` incl. the relative-layout line and invalid-filter silence,
`scene-threads`, `scene-stress` incl. fresh renderer + framebuffer per
concurrency level). New attribution commands:

- `just raster-stages 64 48 3` — walk vs blit vs shade split
  (e.g. `coverage+depth pass+count callback: median 0.015 ms/frame`).
- `just shade-only 8 64 48 3` — `shade-only serial: 128 triangles at
  64x48, median 3.753 ms/frame (3 runs, 2 warmups),
  checksum=354acde57ca53068` (deterministic across runs).
- `just fetch` — raw 4-texel fetch: row-major sequential 6.6 ns/quad,
  tiled sequential 9.7 ns/quad, Morton sequential 81.6 ns/quad;
  shuffled ~5x worse everywhere (cache misses); all six lines share
  checksum 8661212069888 (same texel multiset, integer sum).
- `just scene` / `just scene-threads` / `just scene-stress 8 64 48` —
  full-scene serial + tiled scaling lines in C++ format.

Attribution on the final tree (serial 640x480, taskset-pinned medians):
direct 26.4, +mr 31.3, +normal 32.2, +diffuse-IBL 33.4,
+specular-IBL 41.5, full 59.6, diffuse baseline 14.1→16.5 ms post-pass.
No single remaining chunk stands above measurement noise: the largest
delta (specular IBL, +15 ms over direct) is a bundle of already-vectorized
pieces plus scalar `exp2`/`pow` that the C++ path pays identically, and
the per-lane divergent gather behind it has no clean vector form (lanes
differ in both UV and mip level — grouping by level pair was evaluated
and rejected as complexity without a clear win).

`-no-bounds-check` on the final tree: ~2% (63.4→62.1, 62.5→61.9,
63.2→61.4 ms, 3/3 pairs), down from ~4% pre-vectorization; kept off
(deliberate safety posture, same call as the SIMD pass).
Step 6 (further squeeze) skipped per the standing rule: no hotspot
above noise, checksums outrank cycles. Residual gap to C++
(~59.6 vs ~57 ms, ~4%) is bounds checks kept by decision plus backend
codegen — no justified change remains.

## Chunk culling parity

Ported `SceneChunk` bounds, spatial tiled-grid generation, serial and tiled
chunk culling (camera and shadow passes), plus C++-shaped
`SceneRenderDiagnostics`. Tiled workers partition chunks in mesh order and
append surviving triangles in that order; per-worker diagnostics merge after
prepare. This fixed the prior tiled path's unused `chunks`/`lod` parameters.

`just scene-cull 8 64 48 4` exercises all five configurations at small scale.
Example behind-camera counters (128 triangles, 32 chunks):

- Serial unchunked: `src=128 rej_tri=128 ... src_chunks=0 rej_chunks=0`.
- Serial chunked: `src=0 rej_tri=0 ... src_chunks=32 rej_chunks=32`.
- Tiled unchunked: `src=128 rej_tri=128 ... src_chunks=0 rej_chunks=0`.
- Tiled chunked: `src=0 rej_tri=0 ... src_chunks=32 rej_chunks=32`.

Chunked and unchunked facing output are bit-identical; chunking rejects all
32 chunks in the behind-camera case for both serial and tiled renderers.

## Triangle clipping and preparation

The render hot path now uses `clip_triangle_into` and a caller-owned
`Clip_Fan`; `clip_source_triangle` also writes its fan through an output
pointer. This removes the large fixed-capacity fan from both nested return
paths. The clipper returns the common-outcode reject flag from the same
outcode pass, so diagnostics no longer recompute three vertex outcodes for
rejected triangles. The value-returning clip API remains as a convenience
wrapper for existing callers.

A tangent-fallback hoist was measured and reverted; it did not improve the
pinned scene-cull result consistently. The retained change preserves all
render diagnostics and output checksums (`pbr-profile full` remains
`9beff7c1d4f42477`; full test gate green).

Directional micro-benchmark: `scene-cull 128 640 480 128 facing-chunked 4 1`,
four CPUs pinned, five frame samples per invocation. Across three early
pairs the median moved from 12.10 to 10.17 ms/frame; five later pairs had
host-contention outliers but aggregate medians 12.30→10.94 ms/frame (~11%).
Treat this as a scaled tiled-path signal, not a full-resolution claim. Serial
results were within noise. The prior 500×500 full-resolution baseline was
not rerun.

## Tiled hierarchical-Z (camera pass)

New work with no C++ counterpart (`legacy-impl` has no Hi-Z oracle), so the
acceptance gate is output preservation rather than cross-language parity.
Each tiled camera tile builds a fixed 16x16 reverse-Z minimum-depth pyramid
(`src/raster/hiz.odin`: 341 `f32` nodes, no heap) from its current depth
plane, skips binned triangles whose whole screen-space box is provably
behind stored depth, and folds every passing depth write back into the
pyramid. The triangle bound is `max(z_ndc) + 32 * eps * max(1, |z| sum)`;
non-finite or uncertain queries never cull. Serial and tiled shadow paths
are untouched; `Tile_Render_State.use_hierarchical_z` defaults to `true`.

- `RASTER_NO_HIZ=1` (presence, any value) disables it in bench renderers,
  matching `RASTER_NO_SHADOW` semantics; the render library reads no
  environment itself.
- Every `scene-cull` row gained an `hiz_cam=` counter
  (`SceneRenderDiagnostics.hiz_culled_camera_submissions`).
- `src/render/hiz_test.odin` renders one near quad plus three identical
  farther layers with Hi-Z on and off: colors and depths match exactly and
  the enabled run reports skips (`hiz_culled_camera_submissions > 0`).

Bit-exactness holds: all eight `pbr-profile` checksums at 640x480 are
identical with Hi-Z on and off (and equal to the pinned table above).
Overhead on no-occlusion scenes is the pyramid build plus one box query per
binned triangle, with no culled work to pay for it — same-session
`bench pbr-profile 640 480 3 all` medians, Hi-Z on vs `RASTER_NO_HIZ=1`:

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

Roughly 1–3% slower across the board here; the `scene-cull 8 64 48 4`
smoke scene reports `hiz_cam=0` in both modes (nothing fully occluded at
that scale), so it measures the same query/build cost, not savings. Hi-Z
only pays off on overdraw-heavy scenes where whole boxes hide behind stored
depth; the default stays on because the cost is small and bounded, and any
regression risk is covered by the checksum gate plus the layered-quad test.

Iterative query follow-up: `depth_hierarchy_min_rect` now decomposes the
clamped tile-local rectangle into aligned pyramid cells in a row sweep
instead of recursing from the root (`hiz_min_node` deleted). Equivalence is
proven against brute force over ~38k rectangles (partial-tile pattern plus
full-tile constant) in `src/raster/hiz_test.odin`; all eight `pbr-profile`
checksums and `scene-cull` bracket counters are unchanged. Same-session
A/B (`taskset -c 2-5`, `pbr-profile 640 480 11 full 4`, 5 interleaved
rounds, medians): pre-edit HZ-on minus HZ-off was +1.25/+6.22(outlier)/
+1.17 ms; post-edit +16.11(outlier)/+0.59/+0.72/+1.15/+0.94 ms. Typical gap
narrowed from ~+1.2 ms to ~+0.9 ms against a ~17–18 ms frame — inside
session-to-session noise, so no absolute claim beyond removing the
per-node call overhead. `scene-cull 128 640 480 128 facing-chunked 4 5`
bracket fields are byte-identical pre/post (`hiz_cam=0` at this size, so
counter equivalence there is vacuous; checksums carry the gate).

## Tiled deferred shading

New mode in the tiled path (`Tile_Render_State.use_deferred_shading`,
default on; `RASTER_NO_DEFERRED=1` disables in bench renderers). Geometry
pass reuses the forward rasterizer/depth/Hi-Z sequence and scatters
interpolated attributes into a tile-local G-buffer; the shade pass runs
the existing store kernels over covered quads. Mip LODs are derived from
each winner quad's stored UVs (per-lane singular calls for mixed-winner
quads) so derivatives match forward shading exactly — a first version
that gathered per-pixel UVs drifted on mipmapped textures and was caught
by the tiled-vs-serial gates. All eight `pbr-profile` checksums are
identical with deferred on and off, `scene-cull` bracket counters are
unchanged, and deferred-vs-forward framebuffer equality is unit-tested
for diffuse, PBR (with shadow sampling), and partial edge tiles.

Same-session A/B (`taskset -c 2-5`, `pbr-profile 640 480 11 full 4`,
3 interleaved rounds, deferred on vs `RASTER_NO_DEFERRED=1`): deferred
26.37/26.52/26.64 ms vs forward 23.34/22.55/22.73 ms — consistently
~15–17% slower on full material (G-buffer write+read traffic plus
per-lane calls on mixed quads). Deferred stays default-on because the
milestone is the shading architecture, not speed; forward remains one
env var away. (Absolute ms drift between sessions on this machine is
large — forward medians were 16.5–18.4 ms in earlier sessions — so only
same-session ratios are meaningful.)

Deferred performance follow-up: three exactness-preserving changes —
mixed-quad lanes are now grouped by winner-quad UV signature (1–2 store
calls per mixed quad instead of up to 4 replicated-sample calls), the
deferred diffuse G-buffer drops the never-read tangent (slim sample +
slim interpolate), and G-buffers are thread-local reusable scratch (only
the covered mask is reset per tile instead of zeroing ~25 KB). Same-session
A/B (`taskset -c 2-5`, `pbr-profile 640 480 11 full 4`, 5 interleaved
rounds): pre-edit deferred medians 20.72/36.75/26.60/20.67/21.14 ms vs
forward 17.02/17.25/33.44/17.38/17.90 ms (median-of-medians overhead
+21.6%, two outlier rounds); post-edit deferred 17.22/16.99/16.96/17.08/
17.24 ms vs forward 17.06/17.06/17.14/16.95/17.11 ms (overhead +0.1% —
inside noise). The conditional per-quad UV slot-table phase was skipped
under the pre-set ≤8% gate. All eight HDR-off checksums still equal the
pinned table with deferred on and off; HDR-on `full` remains
`f1416264edd086c1` in both modes; `scene-cull` counters unchanged.

Since the tiled pass batches all draws, Hi-Z is off by default
(`use_hierarchical_z = false`; bench opts in with `RASTER_HIZ=1`): skipping
it gave the lowest sum of `bench frame` medians (640x480, 8 workers) over
Duck, DamagedHelmet, BrainStem, Lantern and VertexColorTest, ahead of
enabling it for bins of at least 0, 8, 32 or 128 triangles (52.9 ms against
55.6–60.4 ms).

`depth_hierarchy_min_rect` skipped rows below narrower nodes and could cull
visible triangles (BrainStem differed from a Hi-Z-off render). With that
fixed, Hi-Z on and off match on every model measured above; the medians
predate the fix, which only makes Hi-Z cull less.

## HDR pipeline (float buffer, ACES at present)

Store kernels optionally write unclamped linear RGB into
`Framebuffer.hdr` (nil = legacy LDR path, bit-identical); `present_tonemap`
applies the Narkowicz ACES fitted curve (exposure 1.0) + sRGB encode into
the u32 display buffer. SDL/terminal app enables HDR by default; bench
`pbr-profile` is opt-in via `RASTER_HDR=1` (tonemap excluded from medians)
so the pinned HDR-off table above remains the default gate. HDR-off
checksums reproduce the pinned table exactly; HDR-on (`pbr-profile
640 480 3 all`, deferred default-on) checksums, deterministic across runs:

| Variant | HDR-on checksum |
|---|---|
| direct only | `dbd25a59e88e212f` |
| metallic-roughness only | `4eb8f77337fb8c69` |
| normal map only | `3892039f83ffa2f8` |
| diffuse IBL only | `1cce67f1f2ce1f16` |
| specular IBL only | `90bbdc992b2ae029` |
| full material | `f1416264edd086c1` |
| diffuse baseline | `2e9a0858b3a41600` |
| diffuse with sRGB base | `8942c5a86faea6d4` |

`RASTER_HDR=1 RASTER_NO_DEFERRED=1` reproduces the HDR-on `full` checksum
(`f1416264edd086c1`), and deferred-vs-forward parity under HDR is
unit-tested after tonemap. Cleared pixels take the sRGB-decoded clear
color through ACES, so the app background shifts slightly vs LDR mode.

## Near-integer mip blends sample one level

Trilinear blends within 1/32 of a mip level now sample only that level
(`mip_blend` in `src/memory/texture/load.odin`): about 11% off the `full`
`pbr-profile` median. The output is visually identical rather than
bit-identical (worst case over the bundled models at 640x480 and 1920x1080:
PSNR 77 dB, max channel difference 8), so the `full` anchor moved from
`9beff7c1d4f42477` to `e7c5ee0dd55c50e1`.

## Triangle setup, shadow preparation and PBR shading

Output-preserving changes, with the figures measured at each commit:

- `c41d18f`, `1798122`: fixed-point rounding is inlined and the clip fan is no
  longer zeroed for every source triangle.
- `849e73d`: the tiled shadow pass prepares positions only (BrainStem shadow
  about 5 ms to 2.3 ms).
- `a44a660`: the draw-constant material is built once per tile or triangle
  (12–16% on PBR-heavy frames).
- `7cac314`: the core metallic-roughness model shades four lanes at a time
  (10–15% on PBR-heavy frames).

## Normal maps and shared texel footprints

`41be052` loads glTF normal maps, which were looked up in the wrong object and
never applied; frames that use them cost 13–27% more. `5fa7003` shares texel
offsets and fractions between material textures of equal shape (5–9% on
textured PBR frames, output unchanged).

## Tonemap and tile clearing

`6892fbe` makes the sRGB threshold step branch-free and `fcce102` reuses the
previous block when eight pixels repeat: tonemap is 2–5x faster on the bench
scenes, which are mostly background. `3f52499` leaves empty tiles that are
already clear alone, and `ae5e84b` stops filling the colour plane of HDR
framebuffers (about 4% of draw time on mostly-background scenes). Output is
unchanged. With an HDR plane, colour is defined only after the tonemap.

## Environment lighting for glTF scenes

glTF scenes are lit by `assets/textures/pbr_env.ibl` instead of the flat
ambient term, so metals have something to reflect. Medians of 7 alternating
`bench frame` runs with 8 workers, in ms, and the new checksums:

| Scene | 640x480 before | after | checksum | 1920x1080 before | after | checksum |
|---|---|---|---|---|---|---|
| Duck | 1.96 | 2.88 | `dd964c8742ccd27e` | 9.23 | 12.81 | `9e2183e2699fa258` |
| Lantern | 2.35 | 3.35 | `d6be5a3667e5a669` | 12.21 | 17.19 | `2a96efd12c40fd4f` |
| Avocado | 5.13 | 7.42 | `b9127ac08f689909` | 25.36 | 39.96 | `0930e63062fc8882` |
| BoomBox | 6.83 | 9.26 | `bcdb72ee1ebfef17` | 27.73 | 41.56 | `89536cb4cd3dfc61` |
| DamagedHelmet | 7.93 | 10.65 | `500d5c22705299f6` | 32.18 | 45.23 | `207a65863afe20ea` |
| BrainStem | 9.72 | 11.28 | `f72c8b87459c93e8` | 26.80 | 34.85 | `a974f60ed9de4b2d` |
| VertexColorTest | 7.58 | 11.74 | `8ba948dae5acc290` | 41.48 | 62.50 | `808f01abe79674e1` |

The checksums are superseded by "Environment maps fold at their border".

## Four-lane point and spot lights, clearcoat and sheen

`shade_pbr4` now covers these too, bit-identical to `shade_pbr`. Unlit,
anisotropic, iridescent and transmissive draws stay scalar. New `pbr-profile`
variants, 640x480, medians of 7 alternating runs in ms:

| Variant | serial before | after | 8 workers before | after | HDR-off checksum | HDR-on checksum |
|---|---|---|---|---|---|---|
| `punctual` | 86.56 | 75.55 | 24.19 | 21.72 | `965507800a0b3078` | `ea8b492c59b9f448` |
| `clearcoat` | 80.96 | 75.75 | 25.04 | 23.33 | `8ddca80676b03379` | `2b82349135d66f0f` |
| `sheen` | 87.18 | 79.71 | 24.97 | 23.06 | `fc84ff526a353d47` | `1694141aaeac56e3` |

## Dynamic resolution

The window and the terminal render below the output size when the median of
eight frames exceeds 90% of the frame budget (60 fps, or a lower `--fps`), down
to half size per axis, and return to full size once the view is still. Sixel
output and `--fixed-resolution` always use the full size. BrainStem in a
1920x1080 window over 240 frames, with SDL's dummy video driver: 32.5 fps
fixed, 49.4 fps scaled (lowest size 960x540, start-up included).

## Environment maps fold at their border

The octahedral environment maps were filtered with `Repeat`, which blends the
opposite edge of the map into directions facing away from +Z: a streak on the
DamagedHelmet dome and light bands on the Duck. They now use
`texture.Wrap.Octahedral`, where an edge continues at itself, mirrored. Only
lookups that cross the border change (0.02-0.55% of pixels at 1920x1080 differ
by more than 2; none in VertexColorTest). Quads whose texels all lie inside a
level take a branch-free offset path for both wrap modes, so frame times stay
within about 2.5% of the previous ones.

Current glTF checksums (VertexColorTest is unchanged):

| Scene | 640x480 | 1920x1080 |
|---|---|---|
| Duck | `b1b8d1502456ce89` | `f4c0e2e87b4d16e2` |
| Lantern | `a7468e0ec9935bb7` | `4397106c7ee2eb98` |
| Avocado | `3c68501a184196a8` | `8ca6b36f47511829` |
| BoomBox | `4c8f41adfef82e5d` | `6400078623962c6b` |
| DamagedHelmet | `89f6af92aebccd0d` | `8aa6072b90644d2c` |
| BrainStem | `00f9233f8c87730f` | `4cc0a7f9965c4115` |

Current `pbr-profile` checksums at 640x480:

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

## Edge anti-aliasing

`memory.antialias_rows` smooths edges in the tonemapped image (FXAA-style,
blending in linear light), on by default in the window and in terminal image
modes. `RASTER_AA=1` turns it on in `bench frame`, which otherwise leaves it
off so its checksums stay comparable. Medians of 9 alternating runs with 8
workers, in ms:

| Scene | 640x480 frame off | on | filter | 1920x1080 frame off | on | filter |
|---|---|---|---|---|---|---|
| DamagedHelmet | 9.21 | 9.25 | 0.46 | 40.60 | 41.90 | 1.94 |
| BrainStem | 10.69 | 11.40 | 0.32 | 34.43 | 35.83 | 1.25 |
| VertexColorTest | 11.54 | 12.09 | 0.59 | 61.93 | 66.16 | 2.03 |

Against a 16x supersampled render at 640x480, outline PSNR rises from 16.7 to
19.3 dB (DamagedHelmet), 19.1 to 23.1 (BrainStem), 20.7 to 22.6 (Lantern) and
18.5 to 26.1 (Duck). Bright specks along mesh seams, such as the DamagedHelmet
visor, stay partly visible.

## Soft shadows

The window and terminal draw sun shadows from a 512x512 map fitted around the
scene, filtered over 8x8 texels (`floor.soft_shadow_visibility`).
`--hard-shadows` restores the 1024x1024 single-sample map that always spans 32
units; that path is unchanged, so the current checksums above still apply.
`RASTER_SOFT_SHADOWS=1` turns soft shadows on in `bench frame`. Medians of 7
alternating runs with 8 workers, in ms, and the soft checksums (2 frames,
640x480):

| Scene | 640x480 hard | soft | 1920x1080 hard | soft | soft checksum |
|---|---|---|---|---|---|
| obj | 4.64 | 5.70 | 27.26 | 32.33 | `50a2401ad2adf2d4` |
| Duck | 2.87 | 2.77 | 12.89 | 12.93 | `315fdcb4a466a6d6` |
| Lantern | 3.14 | 3.31 | 16.56 | 17.56 | `a7071b7a73940ad6` |
| DamagedHelmet | 9.57 | 9.63 | 43.17 | 44.57 | `cf56f8fcf3af7798` |
| BrainStem | 10.82 | 12.87 | 36.02 | 41.26 | `cfc8c3510eecdc70` |

BrainStem is animated, so it redraws its map every frame: 1.8 to 3.6 ms at
640x480. A 1024x1024 fitted map took about 8 ms there. The softness is the same
everywhere, about 1.5% of the scene's size.

## Shared mip levels and decoded environment maps

Output-preserving. `4de9892` computes the mip level once per texture size and
quad, and returns the colour of 1x1 textures directly. `726b2fb` looks up
environment light in `texture.Environment_Map`: levels decoded to floats, with
a one-texel border holding the mirrored edge. It replaces
`texture.Wrap.Octahedral`. Medians of 7 alternating `bench frame` runs with 8
workers and soft shadows, in ms:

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

## PBR quads shaded in SIMD lanes end to end

Output-preserving. `store_pbr_quad4` (`763f51b`, prepared by `83625a9`) keeps a
quad in lanes from the texture filter to the framebuffer and replaces
`shade_pbr4`. Unlit, anisotropic, iridescent and transmissive draws stay on
`store_pbr_quad_scalar`, which is also its reference in tests. Medians of 7
alternating `bench frame` runs with 8 workers and soft shadows, in ms:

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

Serial `pbr-profile` at 640x480: `full` 48.01 to 42.75, `clearcoat` 53.90 to
46.85, `sheen` 59.75 to 51.76, `punctual` 52.17 to 44.98.

## Environment lookups and soft shadows four lanes at a time

Output-preserving. `sample_environment4` (`465f9c0`) and
`soft_shadow_visibility4` (`0461961`) do the setup of a quad in lanes; the
per-pixel forms are wrappers over them. Medians of 9 alternating `bench frame`
runs with 8 workers and soft shadows, in ms:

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

Serial `pbr-profile` at 640x480: `full` 41.86 to 37.46, `clearcoat` 45.25 to
39.15, `sheen` 50.69 to 47.15, `punctual` 43.40 to 39.88.

Not kept: applying the horizontal shadow weights once after the rows, with or
without an early exit for fully lit points. About 1% faster, within noise, and
it changes one colour byte of `obj` at 1920x1080 by 1.

## Texture quads fetched and filtered in SIMD lanes

`sample_bilinear4` (`877fc44`) replaces the two per-channel bilinear bodies,
checks bounds once per fetch and also serves the `Linear` and
`Linear_Mipmap_Nearest` filters. Output-preserving. `952c6d6` then reads glTF
filters 9985 and 9986 the right way round, which changes Duck only: it now uses
nearest filtering, still sampled one pixel at a time. Medians of 9 alternating
`bench frame` runs over both commits, with 8 workers and soft shadows, in ms:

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

Serial `pbr-profile` at 640x480: `full` 40.41 to 37.74, `clearcoat` 43.69 to
41.65, `sheen` 50.22 to 48.02, `punctual` 42.63 to 39.90.

Duck checksums from here on, `bench frame` with 2 frames, hard and soft shadows:
640x480 `52a5000c6beac61f`, `5f5912144f0d9626`; 1920x1080 `32b46bd19b336f51`,
`2476656fc8f80c22`.

No consistent gain from hardware gather instructions, for the sRGB table or for
the texels.

## Quads rasterized in SIMD lanes

Output-preserving. `6708187` keeps each edge function as one vector per quad, so
an empty quad costs a single test, and the shadow pass stops after the depth
write. It replaces the AVX2 wide-pair walk. `ff68077` checks clip positions for
NaN and infinity with one comparison. Medians of 9 alternating `bench frame`
runs over both commits, with 8 workers and soft shadows, in ms. Avocado and
DamagedHelmet at 1920x1080 are medians of 21, because the first 9 were noisy
(16.90 to 16.53 and 23.47 to 22.96):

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

BrainStem's shadow stage: 4.05 to 2.33 at 1920x1080. Serial `pbr-profile` at
640x480: `full` 33.29 to 30.03, `clearcoat` 32.81 to 30.22, `sheen` 42.03 to
38.76, `punctual` 37.02 to 33.44.

No gain from rejecting triangles that miss a tile before walking it, writing the
depth of fully covered quads as a block, or converting vertices to fixed point
in lanes.

## Attributes blended once per visible pixel

Output-preserving. `eadd201` makes the deferred pass record which triangle won
each pixel and its weights, and blends vertex attributes in SIMD lanes when the
tile is shaded, so covered triangles are never blended. Medians of 11
alternating `bench frame` runs with 8 workers and soft shadows, in ms. Both
builds use Odin `dev-2026-12-nightly:0cb00f8`, so the "before" times are not
comparable with the tables above:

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

Serial `pbr-profile` at 640x480, medians of 3 runs: `full` 28.30 to 25.27,
`clearcoat` 31.86 to 28.85, `sheen` 38.23 to 35.83, `punctual` 32.39 to 30.02.

No consistent gain from blending two attributes per 256-bit vector, or from
skipping tangents for materials without a normal map.

## Environment levels looked up in lanes, shadow sums reduced together

Output-preserving. `718f63e` adds up the soft-shadow filters of a quad's four
pixels together. `19be14d` keeps all levels of an environment map in one slice,
loads the four level records of a quad as vectors, checks bounds once per
lookup, and reads irradiance without mip selection. Medians of 11 alternating
`bench frame` runs over both commits, with 8 workers and soft shadows, in ms:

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

No gain from loading two neighbouring texels as one 256-bit row, clamping the
coordinates once for both levels, `simd.floor` for the first texel, or applying
the row weight after the depth comparison.

## One texture lookup shared by the textures of a quad

Output-preserving. `a128484` plans the mip levels and finds the texel offsets of
a quad once for all textures of the same shape, instead of once per texture. It
also divides bytes by 255 without a division, and plans nearest filtering once
per quad. Medians of 15 alternating `bench frame` runs with 8 workers and soft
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

`obj`, BrainStem and VertexColorTest have at most one filtered texture per
material, so nothing is shared there.

CPU cycles of one worker at 1280x720, loading included, medians of 5:
DamagedHelmet -9.4%, BoomBox -9.0%, Duck -7.2%, Avocado -7.0%, Lantern -4.9%,
BrainStem -2.5%, VertexColorTest -2.0%, `obj` -1.5%.

No consistent gain from loading two neighbouring texels at once, decoding sRGB
from scalar texels, blending both mip levels in one 256-bit vector, or a
separate filter per color space. Storing the four blend weights instead of the
two fractions makes `obj` 2% slower with 8 workers.

## PBR pixels shaded two quads at a time

Output-preserving. `3db74e5` collects the quads of a draw in pairs and shades
each pair in eight lanes, with eight-lane environment and soft-shadow lookups.
`82033f1` prepares it: the vector math takes any number of lanes, and the
split-sum fit computes `expf` in lanes instead of calling the C library. The
new `wide.exp` returns the same bits as glibc for every float from -6.5 to 0.
Medians of 11 alternating `bench frame` runs over both commits, with 8 workers
and soft shadows, in ms:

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

Serial `pbr-profile` at 640x480, medians of 5: `full` 27.34 to 24.32,
`clearcoat` 30.83 to 26.43, `sheen` 38.12 to 33.69, `punctual` 31.27 to 26.36.
Forward drawing gains the same, 10-16%, because it pairs the quads of each
triangle; without pairing it is 9-18% slower than before.

Unlit, anisotropic, iridescent and transmissive materials still shade one pixel
at a time and lose 1.5-2%, measured by forcing every material onto that path.

No gain from separate procedures for materials with and without coat and sheen,
or from inlining the direct light.

## Diffuse pixels shaded two quads at a time

Output-preserving. `e6e37dc` keeps filtered texels in lanes and encodes them to
sRGB there, instead of packing each pixel and unpacking it again. `918109c`
shades two diffuse quads per call, through the same batch as PBR, and tests the
hard shadow map in lanes for both shaders. Medians of alternating `bench frame`
runs over both commits with 8 workers, 11 runs for `obj` and 9 for the others,
in ms:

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

Only `obj` uses diffuse shading; the others gain from the shadow test. With soft
shadows Duck loses about 1.5%: 4.21 to 4.28 over 41 runs, 1.3% more CPU cycles.
BrainStem's cycles are unchanged.

Serial `pbr-profile` at 640x480, medians of 5: `diffuse` 12.27 to 10.07,
`diffuse-srgb` 14.09 to 11.34. Forward drawing gains the same.

No gain from wrapping texel offsets in lanes, or from one square root instead of
two in `mip_lod`. Skipping the alpha channel for opaque draws gives 1%, too
little for a second filter path.

## Fully lit points skip the soft-shadow filter

`c1d7167` keeps, for every 8x8 texels of the soft shadow map, a tilted plane at
least as high as the depths a footprint starting there can read. A receiver
above that plane is lit without filtering. It changes no output. Tilting is what
makes it work: a flat highest depth recognized at most 21% of points, tilted
planes up to 93%.

It needs a fully lit point to read exactly 1, and the rounded filter weights
often gave 0.99999994. `20d0cdd` fixes that first. One pixel of `obj` at
1920x1080 changes by one colour step; its soft-shadow checksum is now
`2650864adee9448d`.

Medians of 11 alternating `bench frame` runs over both commits, with 8 workers
and soft shadows, in ms:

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
VertexColorTest -6.7%, Avocado -3.2%, BoomBox -3.0%, DamagedHelmet -1.1%,
BrainStem +2.2%. BrainStem is animated, so the planes are rebuilt every frame,
and few of its points can be skipped.

No gain from skipping fully shadowed points the same way, from 4x4 blocks, from
one test shared by a pair of quads, or from fitting the slopes to half the rows.

## Tonemapping eight pixels in lanes

Most of the tonemap pass was the sRGB encode, one channel at a time. `d744bb9`
keeps one table word per bucket in place of a byte table and a threshold table,
and `0bd061c` tonemaps and encodes each channel of eight pixels in one register.
Output is unchanged.

Medians of 11 alternating `bench frame` runs over both commits, with 8 workers,
in ms; the tonemap columns are medians of 5:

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

The new table with the old pixel-at-a-time loop, or the old tables with the lane
loop, gave about half the gain. `simd_gather` was no better than eight scalar
loads.

## Supersampling still views

The bright dotted lines along seams such as the DamagedHelmet visor are bevels
in the model that are narrower than a pixel and reflect the environment. They
are not cracks in the rasterizer: depth is continuous there, and they fill in as
a line when rendered at higher resolution.

`--supersample` (`ae99ed9`, `89f343f`) draws a still view at twice the width and
height and averages each four samples after the tonemap curve. The dotted line
becomes much fainter, with some unevenness left. It is off by default, so no
output changes without it. `RASTER_SSAA=1` turns it on in `bench frame`.

Medians of 3 runs with 8 workers and soft shadows, in ms, against the normal
frame with anti-aliasing:

| Scene | 640x480 off | on | 1280x960 off | on | 1920x1080 off | on |
|---|---|---|---|---|---|---|
| obj | 3.41 | 11.99 | 12.18 | 43.33 | 15.95 | 57.82 |
| DamagedHelmet | 5.68 | 16.84 | 17.87 | 49.96 | 22.12 | 64.49 |
| BrainStem | 9.52 | 15.74 | 15.87 | 35.58 | 18.38 | 45.02 |
| VertexColorTest | 4.68 | 14.66 | 16.46 | 57.66 | 20.92 | 76.29 |

## Optional x86-64-v4 build

`3ee2432` gives `build` and `bench` a microarch parameter defaulting to
x86-64-v3: `just build x86-64-v4`. Passing it as `microarch=x86-64-v4` silently
builds v3 (positional parameter), which cost one bogus A/B round. Medians of
11 alternating runs, 1920x1080, in ms; checksums unchanged:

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

## Terminal cell encode

`8ee6fe9`, `b68dcfa` and `d74a6ca`: whole-pixel box averages when the fit
divides evenly, cell glyphs picked from subset sums, and digit-table color
and cursor writing. Emitted bytes are unchanged (`bench present` checksums
and byte counts identical). Duck at 200x50, medians of 11 after a warmup
invocation (first-invocation numbers are frequency ramp-up and read several
times higher): Quadrant 1.34 to 0.55 ms, Half 0.90 to 0.31, Braille 1.44 to
0.41. The PNG path (Kitty/iTerm2, ~4 ms) is untouched: a lower deflate level
would change the byte stream, which needs a decode-and-compare gate.

## Texture creation and mip building

`1a06f17` hoists texel layout math out of the per-texel loops, `9377101`
encodes mip averages with the sRGB table instead of `powf`, `2f1d454` packs
decoded images four pixels at a time, and `bf695b0` copies texels tile by
tile. Mip levels are byte-identical to the old algorithm (new reference test
on odd sizes in every layout and color space). Load wall time
(`bench gltf`, taskset one core, medians of 7):

| Model | before | after |
|---|---|---|
| DamagedHelmet | 442 ms | 232 ms |
| BoomBox | 485 ms | 281 ms |
| Lantern | 441 ms | 280 ms |
| Avocado | 295 ms | 168 ms |

Parallel texture creation was not done: JPEG decode is about a third of the
remaining load, but the sixteen texture call sites are interleaved with
material error handling and share one arena allocator, so it needs a
restructure of the glTF material build rather than an executor call.

## Skinned animation in lanes (negative)

Skinning eight vertices at a time in SIMD lanes doubled the `anim` stage on
BrainStem (0.34 to 0.68 ms at 1920x1080, 0.35 to 0.73 at 1280x720, medians
of 11): the joint-matrix gather and transposes cost more than they save,
and the scalar loop was already being vectorized. Output was unchanged.
Dropped and reverted; the ceiling was only ~3% of frame anyway.

## Texture prefetch (negative)

Prefetching the paired second quad's texel lines while shading the first
(draw stage, DamagedHelmet/Avocado/BoomBox, medians of 15 alternating runs)
made draw 8-21% slower at 1 and 8 workers: the latency window is one slot
sample, and the hardware prefetcher already covers the tiled texel runs.
Dropped; it lived only in scratch.

## Parallel texture build

The glTF loader decodes and mip-builds textures on up to eight threads before
the material decoder takes them, so material error handling is unchanged.
Loaded texels are unchanged (`bench gltf` checksums). `bench gltf` wall time on
8 cores, medians of 7 alternating runs:

| Model | serial | parallel |
|---|---|---|
| DamagedHelmet | 254 ms | 110 ms |
| BoomBox | 291 ms | 115 ms |
| Lantern | 307 ms | 116 ms |
| Avocado | 170 ms | 78 ms |
| Duck (one texture) | 15 ms | 15 ms |
