odin := env("ODIN_BIN", "odin")
collection := "-collection:src=src"

default:
	@just --list

# Verify toolchain and SDL3 runtime.
doctor:
	@{{ odin }} version
	@ldconfig -p | grep -m1 libSDL3.so || (echo "missing libSDL3 runtime" >&2 && exit 1)
	@ldconfig -p | grep -m1 libwebp.so || (echo "missing libwebp" >&2 && exit 1)
	@echo "SDL3 runtime OK"

# Build the SDL shell. Pass x86-64-v4 (just build x86-64-v4) on an AVX-512 CPU.
build microarch="x86-64-v3":
	mkdir -p bin
	{{ odin }} build src/main {{ collection }} -out:bin/raster -o:speed -microarch:{{ microarch }}

# Parse, type-check, and vet every package (examples-repo CI flags).
check:
	{{ odin }} check src/main {{ collection }} -strict-style -vet -warnings-as-errors
	{{ odin }} check src/bench {{ collection }} -strict-style -vet -warnings-as-errors
	{{ odin }} check src/vmath {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/assets {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/assets/gltf {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/memory {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/memory/texture {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/raster {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/render {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/render/floor {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/render/meshprep {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/render/camera {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/render/tiled {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/pbr {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/wide {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/presenter {{ collection }} -strict-style -vet -warnings-as-errors -no-entry-point
	{{ odin }} check src/tools {{ collection }} -strict-style -vet -warnings-as-errors

# Run all package tests.
# Build and test one package at a time; lib packages are verified through
# `odin test` (the runner supplies the entry point, so plain `odin check`
# on them is not meaningful).
test:
	{{ odin }} test src/vmath {{ collection }}
	{{ odin }} test src/assets {{ collection }}
	{{ odin }} test src/assets/gltf {{ collection }}
	{{ odin }} test src/memory {{ collection }}
	{{ odin }} test src/memory/texture {{ collection }}
	{{ odin }} test src/raster {{ collection }}
	{{ odin }} test src/render {{ collection }}
	{{ odin }} test src/render/floor {{ collection }}
	{{ odin }} test src/render/camera {{ collection }}
	{{ odin }} test src/render/tiled {{ collection }}
	{{ odin }} test src/pbr {{ collection }}
	{{ odin }} test src/wide {{ collection }}
	{{ odin }} test src/presenter {{ collection }}
	{{ odin }} test src/main {{ collection }}
	{{ odin }} test src/tools {{ collection }}

# Run one package's tests: `just test-one render`, `just test-one assets`.
test-one pkg:
	{{ odin }} test src/{{ pkg }} {{ collection }}

# Full verification: type-check, all tests, app, bench and tools builds.
verify: check test build bench build-tools

# Build the pbr-profile benchmark. Builds need x86-64-v3 (Haswell or newer)
# unless x86-64-v4 is passed on an AVX-512 CPU.
bench microarch="x86-64-v3":
	mkdir -p bin
	{{ odin }} build src/bench {{ collection }} -out:bin/bench -o:speed -microarch:{{ microarch }}

# Run the app (SDL): `just run`, `just run -- --frames 2`.
run *args: build
	./bin/raster {{ args }}

# The interactive showcase: orbit viewer over every model in assets/models
# (fetched first). `just demo --gltf path.glb --supersample`.
demo *args: build fetch-models
	./bin/raster --demo {{ args }}

# Run the app in a terminal: `just run-terminal`, `just run-terminal -- --frames 2`.
# `--fps N` caps the frame rate (default 60, 0 = uncapped).
run-terminal *args: build
	./bin/raster --terminal {{ args }}

# Run a glTF model in SDL: `just run-gltf assets/models/triangle.gltf`.
run-gltf path *args: build
	./bin/raster --gltf {{ path }} {{ args }}

# Run a glTF model in the terminal: `just run-terminal-gltf assets/models/triangle.gltf -- --frames 2`.
run-terminal-gltf path *args: build
	./bin/raster --terminal --gltf {{ path }} {{ args }}

# Build the development tools (asset generators, ANSI decoder, terminal check).
build-tools microarch="x86-64-v3":
	mkdir -p bin
	{{ odin }} build src/tools {{ collection }} -out:bin/tools -o:speed -microarch:{{ microarch }}

# Run a development tool: `just tools ansi-to-png frame.ansi frame.png`.
tools *args: build-tools
	./bin/tools {{ args }}

# Regenerate the committed prop models and PBR textures.
gen-assets: build-tools
	./bin/tools env-map
	./bin/tools normal-map
	./bin/tools props

# Terminal presenter pty regression (wheel/arrow storms, resize, idle, ESC quit):
# `just terminal-check`, `just terminal-check assets/models/Duck.glb`.
terminal-check *args: build build-tools
	./bin/tools terminal-check {{ args }}

# Quick headless smoke check: OBJ + glTF terminal frames and bench glTF.
smoke: build bench
	timeout 60 ./bin/raster --terminal --frames 1 </dev/null >/dev/null
	timeout 60 ./bin/raster --terminal --gltf assets/models/triangle.gltf --frames 1 </dev/null >/dev/null
	timeout 60 ./bin/bench gltf assets/models/triangle.gltf >/dev/null

# Profile PBR variants (640x480 checksums by default):
# `just pbr-profile`, `just pbr-profile 640 480 11 full`,
# `just pbr-profile 640 480 11 all 4`.
pbr-profile *args: bench
	./bin/bench pbr-profile {{ args }}

# Time rasterizer stages (1920x1080 by default):
# `just raster-stages`, `just raster-stages 64 48 3`.
raster-stages *args: bench
	./bin/bench raster-stages {{ args }}

# Full-scene diffuse shading (224x224 grid at 640x480 by default):
# `just shade-only`, `just shade-only 8 64 48 3`.
shade-only *args: bench
	./bin/bench shade-only {{ args }}

# Raw texel fetch across layouts (defaults: all layouts, both orders):
# `just fetch`, `just fetch tiled4x4 sequential`.
fetch *args: bench
	./bin/bench {{ args }}

# Layout comparison on the sphere scene (defaults: all layouts).
scene *args: bench
	./bin/bench scene {{ args }}

# Serial vs tiled scaling on the sphere scene.
scene-threads: bench
	./bin/bench scene-threads

# Serial vs tiled scaling on the procedural grid (defaults: 224 cols, 1920x1080).
scene-stress *args: bench
	./bin/bench scene-stress {{ args }}

# Chunk culling timing and diagnostics (defaults: 500 cols, 1920x1080).
scene-cull *args: bench
	./bin/bench scene-cull {{ args }}

# Heap-aging diagnostic (defaults: 640x480, 65536 nodes, seed 681681).
heap-aging *args: bench
	./bin/bench heap-aging {{ args }}

# Load and render one glTF file: `just gltf assets/models/triangle.gltf`.
gltf *args: bench
	./bin/bench gltf {{ args }}

# Download sample glTF models into assets/models (gitignored, SHA-256 verified;
# see docs/sample-models.md).
fetch-models:
	sh scripts/fetch-sample-models.sh

# Remove build outputs.
clean:
	rm -rf bin

# Install the git pre-commit hook.
hooks-install:
	bash scripts/hooks-install.sh
