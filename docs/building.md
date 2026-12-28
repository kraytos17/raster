# Building

This page covers what a build needs, how to build with and without `just`, the build
variants and the supported platforms. The other recipes are in
[development](development.md).

## Requirements

| Need | Details |
|---|---|
| CPU | x86-64-v3, that is AVX2: Intel Haswell or AMD Excavator and newer |
| OS | Linux; see [platforms](#platforms) |
| Odin | A recent compiler on `PATH`, or point `ODIN_BIN` at one. CI uses `dev-2026-12a` |
| C++ compiler | `clang`, which builds the decoder wrappers (`CXX` overrides it there) and links, with `ar` |
| `lld` | For the link-time optimization of `just build` and the tools |
| SDL3 | `libSDL3.so` |
| SDL3_ttf | `libSDL3_ttf.so`, for the window's overlay text |
| libwebp | `libwebp.so`, for WebP textures |
| Draco | `libdraco.so`, for compressed meshes |
| Basis Universal | `libbasisu_encoder.a`, linked statically, and `libzstd`, for KTX2 textures |
| `just` | Optional; see [building by hand](#building-by-hand) |
| `curl` | Only to [download the sample assets](assets.md#downloading) |

On Arch Linux, this is the package list CI installs, and it covers the table apart from
Odin:

```sh
sudo pacman -S --needed clang lld just sdl3 sdl3_ttf libwebp draco basis-universal git curl
```

`just doctor` prints the compiler version and checks for the SDL3, SDL3_ttf, libwebp,
Draco and Basis Universal libraries and for `ld.lld`. It looks for the Basis Universal
library at `/usr/lib/libbasisu_encoder.a`, so it reports it missing on a distribution
that installs it elsewhere. It does not check for `clang` or `libzstd`.

## Building with just

```sh
just build      # bin/raster
just run        # build, fetch the core models, open the window
```

| Recipe | Output | Use |
|---|---|---|
| `just build` | `bin/raster` | The everyday build: optimized, with link-time optimization that compiles packages in parallel. Much quicker to build than `release`, for a few percent more frame time and the same output |
| `just release` | `bin/raster` | One compilation unit: the fastest binary and the slowest build |
| `just dev [ARGS]` | `bin/raster-dev` | Minimal optimization, then runs it with `ARGS`. Compiles in moments and renders several times slower |

A build is skipped when the binary is current: made by the same compiler with the same
flags, with nothing under `src/`, `native/` or `assets/fonts/` changed since. `build` and
`release` share `bin/raster`, so switching between them rebuilds it.

## Building by hand

Two steps: compile the C++ wrappers and the meshoptimizer simplifier into
`bin/native/libraster_native.a`, then build the program, which links it.

```sh
sh scripts/native.sh
sh scripts/build.sh bin/raster src/main -o:speed -microarch:x86-64-v3 -lto:thin-files
```

`scripts/build.sh OUTPUT PACKAGE [ODIN FLAGS...]` is what the recipes call; it adds the
`src:` collection and skips a current binary. The plain `odin` command does the same
without the skip:

```sh
mkdir -p bin
sh scripts/native.sh
odin build src/main -collection:src=src -out:bin/raster -o:speed -microarch:x86-64-v3
```

Run the program from the repository root: asset paths are relative to it.

## x86-64-v4

On an AVX-512 CPU, `just build x86-64-v4` (also `release`, `bench` and `build-tools`)
builds for x86-64-v4. The value is positional: `microarch=x86-64-v4` silently builds v3.
Such a binary stops with `Illegal instruction` on a CPU without AVX-512, so v3 is the
default.

Do not expect much from it. The [performance record](perf-history.md#optional-x86-64-v4-build)
has medians of 11 alternating runs at 1920x1080 and 640x480 with identical checksums:
most scenes differ by a few percent or less, in either direction, and the best case is
about a tenth. On an i5-11320H, moving frames show no gain beyond the noise between runs.

## Platforms

Linux on x86-64 is the platform that is developed and tested, and the one CI builds on.
Windows is not supported: the terminal mode relies on POSIX terminal handling. macOS and
BSD are untested.
