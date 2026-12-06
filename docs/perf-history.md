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

Reference values at 640x480, stable across every optimization so far:

| Variant | Checksum |
|---|---|
| direct only | `fe23087f57cbf7ea` |
| metallic-roughness only | `edc7cc941a2b1a3a` |
| normal map only | `e236de371151c24c` |
| diffuse IBL only | `06d88ad8d4a9f40a` |
| specular IBL only | `94a34111999c22ce` |
| full material | `9beff7c1d4f42477` |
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
