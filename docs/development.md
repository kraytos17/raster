# Development

This page covers the `just` recipes, type checking, tests, running without a display,
CI, the pre-commit hook and the development tools. Requirements and building are in
[building.md](building.md), the code's structure and rules in
[architecture.md](architecture.md), fuzzing in [fuzzing.md](fuzzing.md).

## Recipes

Run `just` alone to list them. Run everything from the repository root. `ODIN_BIN`
selects the Odin compiler. `[microarch]` defaults to `x86-64-v3`.

### Build and run

| Recipe | What it does |
|---|---|
| `just doctor` | Print the compiler version and check libraries and the `lld` linker |
| `just native` | Compile the C++ code in `native/` into a static library, if out of date |
| `just build [microarch]` | Build `bin/raster` with link-time optimization |
| `just release [microarch]` | Build `bin/raster` as one compilation unit: fastest to run, slow to build |
| `just dev [ARGS]` | Build `bin/raster-dev` with minimal optimization and run it |
| `just run [ARGS]` | Build, fetch the core sample models, open the window |
| `just run-terminal [ARGS]` | Build and run in the terminal |
| `just run-gltf PATH [ARGS]` | Build and open a glTF file in the window |
| `just run-terminal-gltf PATH [ARGS]` | Build and draw a glTF file in the terminal |
| `just log` | Page through the log of the last run |
| `just clean` | Remove `bin/` |

The build recipes do nothing if the binary already matches the compiler, the flags and
everything under `src/`, `native/` and `assets/fonts/`.

### Check and test

| Recipe | What it does |
|---|---|
| `just check` | Type-check and vet every package, several at once |
| `just test` | Run the tests of every package that has them, several at once |
| `just test-one PKG` | Test one package, for example `just test-one term/cells` |
| `just verify` | `check`, `test`, `build`, `bench` and `build-tools` |
| `just smoke` | Build the app and benchmarks; draw one terminal frame of the built-in scene and of a test model, and load that model in the benchmark |
| `just terminal-check [MODEL]` | Drive the terminal mode in a real pseudo-terminal |

### Benchmarks

`just bench [microarch]` builds `bin/bench`. The recipes `pbr-profile`, `raster-stages`,
`shade-only`, `fetch`, `scene`, `scene-threads`, `scene-stress`, `scene-cull`,
`heap-aging` and `gltf` build it and run the mode of the same name. Their arguments and
what they measure are in [performance.md](performance.md).

### Assets and tools

| Recipe | What it does |
|---|---|
| `just build-tools [microarch]` | Build `bin/tools` |
| `just tools COMMAND [ARGS]` | Build and run a tool |
| `just gen-assets` | Regenerate the committed environment maps and normal map |
| `just catalogue` | Rewrite the model tables of [sample-models.md](sample-models.md) |
| `just fetch-models` | Download the core sample models |
| `just fetch-showcase` | Download the core and showcase assets |
| `just check-assets` | Check that every sample asset is there, is the one listed and loads |
| `just hooks-install` | Enable the pre-commit hook |

[assets.md](assets.md) describes the assets and their download.

## Check flags

```text
-vet -vet-shadowing -vet-tabs -vet-atomic-access
-strict-style -disallow-do -warnings-as-errors
```

These are the flags of `ols.json`, so the editor reports what `just check` rejects.
Packages without a `main` procedure are checked with `-no-entry-point`.

## Tests

Tests sit next to the code they cover, in `*_test.odin` files. `just test` puts the test
binaries in `bin/test/`. The main kinds are:

- **Equivalence tests:** two paths must give the same bits, such as SIMD against scalar
  shading, deferred against forward, tiled against serial, and different thread counts.
- **Pinned checksums:** `src/render/gate_test.odin` holds the framebuffer checksums of
  reference scenes, recorded in [perf-history.md](perf-history.md). A change meant only
  to make things faster must not alter them.
- **Format tests:** glTF edge cases and errors, compressed data, image files.
- **Terminal tests:** encoders, the input parser, frame diffing.
- **Behaviour tests:** cameras, input, the model list, preferences, adaptive resolution
  and other logic of the window.

## Terminal check

`just terminal-check` runs `./bin/raster --terminal` in a pseudo-terminal, once for each
of the `unicode`, `kitty`, `sixel` and `iterm2` protocols, all at the same time. Without
a model it uses the built-in scene. It checks that:

- the alternate screen and mouse reporting are enabled;
- each protocol draws with its own framing, over the whole grid;
- bursts of wheel and arrow input, and an arrow sequence split after `Esc`, do not quit;
- a resize clears and redraws the screen;
- an idle still scene sends nothing (skipped for animated models);
- a lone `Esc` exits with status 0 and restores the terminal.

The check is Linux only.

## Running without a display

SDL's dummy video driver opens the window in memory:

```sh
SDL_VIDEO_DRIVER=dummy ./bin/raster --frames 2
```

With `--frames` the window also leaves the saved settings alone. To capture terminal
output without a terminal, see [terminal.md](terminal.md).

## Continuous integration

`.github/workflows/ci.yml` runs on pushes to `main` and on pull requests, except those
that only change Markdown, `docs/`, `LICENSE` or `.editorconfig`. Both jobs run in an
Arch Linux container with an Odin release pinned by version and checksum.

| Job | Steps |
|---|---|
| `test` | `just doctor`, `just check test` |
| `build` | Build the app, benchmarks and tools; `just smoke`; `just terminal-check`; a two-frame window run under the dummy driver |

The `build` job caches the binaries and reuses them while the compiler, the installed
packages and everything that goes into them are unchanged.

## Pre-commit hook

`just hooks-install` sets the repository's `core.hooksPath` to `.githooks`; it leaves a
different existing value alone and fails. The hook:

1. rejects whitespace errors in the staged changes;
2. runs `odin check`, with the flags above, on each package that has a staged `.odin`
   file.

It runs no tests.

## Tools

`bin/tools` holds the offline tools. Run them with `just tools COMMAND ...`, from the
repository root.

| Command | What it does |
|---|---|
| `env-map [DIR]` | Generate the sky and studio lighting (default `assets/textures`) |
| `normal-map [DIR]` | Generate the demo normal map (default `assets/textures`) |
| `catalogue` | Rewrite the model tables of `docs/sample-models.md` |
| `check-assets` | Check that the sample assets are complete and load |
| `ansi-to-png IN OUT [SCALE]` | Draw captured terminal output as a PNG (default scale 4) |
| `terminal-check [MODEL]` | The terminal check above, against `./bin/raster` |
