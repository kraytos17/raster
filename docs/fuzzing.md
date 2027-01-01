# Fuzzing

Coverage-guided fuzzing with libFuzzer, on Linux x86-64. Each target is an Odin
package in `fuzz/`. `scripts/fuzz.sh` has Odin emit LLVM IR, lets clang add
coverage and AddressSanitizer, and links libFuzzer. It needs clang, llvm,
compiler-rt and python3; seeds also need `draco_encoder` and `basisu`.

## Targets

| Target | Input | Checks beyond crashing |
|---|---|---|
| `gltf` | glTF and GLB files | indices in range, chunks valid, animation applies |
| `meshopt` | `EXT_meshopt_compression` streams | decoding twice agrees |
| `images` | PNG, JPEG, WebP, KTX2 | pixel count matches the size |
| `tga` | TGA files | a write and read round trip |
| `hdr` | Radiance files | size and finite values |
| `obj` | OBJ files | indices and stream lengths, chunks |
| `draco` | Draco meshes | reads every attribute |
| `rmat` | material and environment manifests | factors in range |
| `lod_cache` | level-of-detail cache files | level counts and indices |
| `input` | terminal input bytes | split reads decode alike |
| `text` | log filters, catalogues, preferences, arguments, replies | round trips |
| `simd` | scenes and floats | SIMD paths equal the scalar ones |
| `raster` | triangles | clipping and coverage stay in bounds |
| `encoders` | frames | terminal encoders decode to their input |

## Commands

| Command | What it does |
|---|---|
| `just fuzz-build [t]` | Build one target, or all |
| `just fuzz t [seconds]` | Fuzz one target; `JOBS=8` runs eight processes on one corpus |
| `just fuzz-all [seconds]` | Fuzz every target in turn |
| `just fuzz-replay [t]` | Run the seeds and regressions once each |
| `just fuzz-min t` | Shrink the corpus |
| `just fuzz-cov t` | List our functions the corpus never calls (`bin/fuzz/logs/<t>.coverage.txt` has the full report) |
| `just fuzz-seeds [--force]` | Regenerate `fuzz/seeds` (not committed) |
| `just fuzz-afl t` | Build the target for AFL++ |

The corpus grows in `bin/fuzz/corpus`, failing inputs land in `bin/fuzz/artifacts`.
CI replays and fuzzes every target for 30 seconds on each push, and for 30 minutes
weekly.

## Reproducing a failure

```sh
bin/fuzz/gltf/fuzz path/to/input
bin/fuzz/gltf/fuzz -minimize_crash=1 -runs=100000 path/to/input
OPT=none sh scripts/fuzz.sh build gltf   # does it depend on optimisation?
```

Fix the cause, copy the input to `fuzz/regressions/<target>/` and add a unit test.

## Limits

- AddressSanitizer sees the heap but not overflows inside arenas, which hold the
  glTF document, OBJ meshes and materials. Odin's bounds checks cover those, so
  never fuzz with `-no-bounds-check`.
- The system `libdraco` and `libwebp` are not instrumented.
- libdraco sizes buffers from counts in the header: 64 bytes can ask for 6 GB.
  The shim rejects a mesh whose allocation fails, but where the system grants it,
  the memory is used until the decode ends. The `draco` target restarts after such
  a stop.

## Throughput

Executions per second on an 8-thread machine, one process:

| Target | exec/s | Target | exec/s |
|---|---|---|---|
| `tga` | 107000 | `gltf` | 4200 |
| `input` | 51000 | `obj` | 3700 |
| `draco` | 32000 | `rmat` | 790 |
| `raster` | 22000 | `images` | 420 |
| `hdr` | 21000 | `simd` | 310 |
| `meshopt` | 14000 | `encoders` | 75 |
| `lod_cache` | 8700 | | |
| `text` | 7600 | | |

`obj` and `simd` are below the goals of 5000 and 500. `simd` is bound by
AddressSanitizer's bookkeeping, `encoders` by the sixel palette table, which each
input builds twice.

No input took more than a second. In builds without sanitizers the time goes to
the decoders' own loops; removing bounds checks from the two largest
(`texture.init` and `meshopt.Decode`) gained nothing.

## Heap poisoning

The fuzzer's allocator fills fresh blocks with `0xCD` and freed ones with
`0xAB`. The three growing virtual-memory arenas (glTF document, material and
OBJ) keep their usual behaviour: an overflow from one arena allocation into
the next is not caught, though a use after the arena is destroyed faults
because the mapping is gone.

## Coverage gaps

`just fuzz-cov` on the grown corpora (337, 194, 266, 355, 192, 199, 37, 297, 158,
199, 305, 353, 283 and 247 uncovered functions in total per target, most of them
libraries). In our own code:

- `simd`: `texture.lane_mip_lods`, the derivative-based mixed quad sampling.
- `draco`: the integer attribute conversions in the shim; the seeds only carry
  float positions.
- `gltf`: `environment.destroy_ibl` is not on that path.
