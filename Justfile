odin := env("ODIN_BIN", "odin")
collection := "-collection:src=src"

default:
	@just --list

# Verify toolchain and SDL3 runtime.
doctor:
	@{{ odin }} version
	@ldconfig -p | grep -m1 libSDL3.so || (echo "missing libSDL3 runtime" >&2 && exit 1)
	@ldconfig -p | grep -m1 libwebp.so || (echo "missing libwebp" >&2 && exit 1)
	@ldconfig -p | grep -m1 libSDL3_ttf.so || (echo "missing libSDL3_ttf runtime" >&2 && exit 1)
	@command -v ld.lld >/dev/null || (echo "missing the lld linker" >&2 && exit 1)
	@ldconfig -p | grep -m1 libdraco.so || (echo "missing libdraco" >&2 && exit 1)
	@test -f /usr/lib/libbasisu_encoder.a || (echo "missing basis-universal" >&2 && exit 1)
	@echo "SDL3 runtime OK"

# Compile the C++ wrappers for the Draco and KTX2 decoders.
native:
	@sh scripts/native.sh

# Build the program, skipping the work if nothing changed. Link-time
# optimization compiles the packages in parallel, about twice as fast as
# `release` for a few percent more frame time and the same output. Pass
# x86-64-v4 (just build x86-64-v4) on an AVX-512 CPU.
build microarch="x86-64-v3": native
	@sh scripts/build.sh bin/raster src/main -o:speed -microarch:{{ microarch }} -lto:thin-files

# The fastest binary: one compilation unit, slow to build.
release microarch="x86-64-v3": native
	@sh scripts/build.sh bin/raster src/main -o:speed -microarch:{{ microarch }}

# Compile in about a second and run, for trying a change. It renders several
# times slower than `build`.
dev *args: native
	@sh scripts/build.sh bin/raster-dev src/main -o:minimal -microarch:x86-64-v3
	./bin/raster-dev {{ args }}

# Parse, type-check, and vet every package, several at once.
check:
	@key="$({{ odin }} version) $(find src fuzz scripts/check.sh -printf '%T@\n' | sort -nr | head -1)"; CHECK_KEY="$key" find src fuzz -name '*.odin' -exec dirname {} + | sort -u | xargs -P "$(nproc)" -I DIR sh -c 'CHECK_KEY="$1" sh scripts/check.sh "$2"' _ "$key" DIR

# Run the tests of every package that has them, several packages at once. Each
# package's output is printed when it finishes.
test: native
	#!/usr/bin/env sh
	mkdir -p bin/test
	find src fuzz -name '*_test.odin' -exec dirname {} + | sort -u | xargs -P "$(nproc)" -I DIR sh -c '
		name=$(echo DIR | tr / -)
		output=$({{ odin }} test DIR {{ collection }} -microarch:x86-64-v3 -out:bin/test/$name 2>&1)
		status=$?
		printf "%s: %s\n" DIR "$output"
		exit $status'

# Run one package's tests: `just test-one render`, `just test-one term/cells`.
test-one pkg: native
	{{ odin }} test src/{{ pkg }} {{ collection }} -microarch:x86-64-v3

# Full verification: type-check, all tests, app, bench and tools builds.
verify: check test
	@just build & p1=$!; just bench & p2=$!; just build-tools & p3=$!; s=0; wait $p1 || s=1; wait $p2 || s=1; wait $p3 || s=1; exit $s

# Coverage-guided fuzzing of the parsers and the differential paths (Linux):
# `just fuzz-build gltf`, `just fuzz gltf 300`, `just fuzz-replay`.
fuzz-build t="all": native
	@sh scripts/fuzz.sh build {{ t }}

# Regenerate the ignored seed files: `just fuzz-seeds --force`.
fuzz-seeds *args:
	@python3 scripts/fuzz-seeds.py {{ args }}

fuzz t seconds="60": native
	@sh scripts/fuzz.sh run {{ t }} {{ seconds }}

fuzz-all seconds="60": native
	@for t in gltf meshopt images tga hdr obj draco rmat lod_cache input text simd raster encoders render lod meshprep openness; do sh scripts/fuzz.sh run $t {{ seconds }} || exit 1; done

fuzz-replay t="all": native
	@sh scripts/fuzz.sh replay {{ t }}

fuzz-min t: native
	@sh scripts/fuzz.sh min {{ t }}

fuzz-cov t: native
	@sh scripts/fuzz.sh cov {{ t }}

fuzz-afl t: native
	@sh scripts/fuzz.sh afl {{ t }}

# Build the pbr-profile benchmark. Builds need x86-64-v3 (Haswell or newer)
# unless x86-64-v4 is passed on an AVX-512 CPU.
bench microarch="x86-64-v3": native
	@sh scripts/build.sh bin/bench src/bench -o:speed -microarch:{{ microarch }}

# Open the window: `just run`, `just run -- --frames 2`. The core sample models
# are fetched first; without a network it opens with what assets/models holds.
run *args: build
	-@sh scripts/fetch-assets.sh scripts/assets-core.txt
	./bin/raster {{ args }}

# Run the app in a terminal: `just run-terminal`, `just run-terminal -- --frames 2`.
# `--fps N` caps the frame rate (default 60, 0 = uncapped).
run-terminal *args: build
	./bin/raster --terminal {{ args }}

# Show the log of the last run.
log:
	@less "$(ls -t "${XDG_STATE_HOME:-$HOME/.local/state}"/raster-odin/logs/raster-*.log | head -n 1)"

# Open a glTF model in the window: `just run-gltf assets/models/triangle.gltf`.
run-gltf path *args: build
	./bin/raster --gltf {{ path }} {{ args }}

# Run a glTF model in the terminal: `just run-terminal-gltf assets/models/triangle.gltf -- --frames 2`.
run-terminal-gltf path *args: build
	./bin/raster --terminal --gltf {{ path }} {{ args }}

# Build the development tools (asset generators, ANSI decoder, terminal check).
build-tools microarch="x86-64-v3": native
	@sh scripts/build.sh bin/tools src/tools -o:speed -microarch:{{ microarch }} -lto:thin-files

# Run a development tool: `just tools ansi-to-png frame.ansi frame.png`.
tools *args: build-tools
	./bin/tools {{ args }}

# Regenerate the committed PBR textures.
gen-assets: build-tools
	./bin/tools env-map
	./bin/tools normal-map

# Rewrite the model tables of docs/sample-models.md from the catalogue.
catalogue: build-tools
	./bin/tools catalogue

# Terminal presenter pty regression (wheel/arrow storms, resize, idle, ESC quit):
# `just terminal-check`, `just terminal-check assets/models/Duck.glb`.
terminal-check *args: build build-tools
	RASTER_LOG_FILE=off ./bin/tools terminal-check {{ args }}

# Quick headless smoke check: OBJ + glTF terminal frames and bench glTF.
smoke: build bench
	RASTER_LOG_FILE=off timeout 60 ./bin/raster --terminal --frames 1 </dev/null >/dev/null
	RASTER_LOG_FILE=off timeout 60 ./bin/raster --terminal --gltf assets/models/triangle.gltf --frames 1 </dev/null >/dev/null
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
	./bin/bench fetch {{ args }}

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

# Download the core sample models (about 85 MB; see docs/sample-models.md).
fetch-models:
	sh scripts/fetch-assets.sh scripts/assets-core.txt

# Download the showcase too: 60 more models, 11 panoramas and 12 materials, about
# 655 MB.
fetch-showcase: fetch-models
	sh scripts/fetch-assets.sh scripts/assets-showcase.txt

# Check that every sample asset is there, is the one listed, and loads.
check-assets: build-tools
	./bin/tools check-assets

# Remove build outputs.
clean:
	rm -rf bin

# Install the git pre-commit hook.
hooks-install:
	bash scripts/hooks-install.sh
