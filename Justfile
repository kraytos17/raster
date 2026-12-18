odin := env("ODIN_BIN", "odin")
collection := "-collection:src=src"

default:
    @just --list

# Verify toolchain and SDL3 runtime.
doctor:
    @{{ odin }} version
    @ldconfig -p | grep -m1 libSDL3.so || (echo "missing libSDL3 runtime" >&2 && exit 1)
    @echo "SDL3 runtime OK"

# Build the SDL shell.
build:
    {{ odin }} build src/main {{ collection }} -out:raster -o:speed

# Parse and type-check every package with an entry point (lib packages are
# covered by `odin test` compilation).
check:
    {{ odin }} check src/main {{ collection }}
    {{ odin }} check src/bench {{ collection }}

# Run all package tests.
# Build and test one package at a time; lib packages are verified through
# `odin test` (the runner supplies the entry point, so plain `odin check`
# on them is not meaningful).
test:
    {{ odin }} test src/vmath {{ collection }}
    {{ odin }} test src/assets {{ collection }}
    {{ odin }} test src/memory {{ collection }}
    {{ odin }} test src/raster {{ collection }}
    {{ odin }} test src/render {{ collection }}
    {{ odin }} test src/pbr {{ collection }}
    {{ odin }} test src/wide {{ collection }}
    {{ odin }} test src/terminal {{ collection }}

# Build the pbr-profile benchmark.
bench:
    {{ odin }} build src/bench {{ collection }} -out:bench -o:speed

# Profile PBR variants (640x480 checksums by default):
# `just pbr-profile`, `just pbr-profile 640 480 11 full`,
# `just pbr-profile 640 480 11 all 4`.
pbr-profile *args: bench
    ./bench pbr-profile {{ args }}

# Time rasterizer stages (1920x1080 by default):
# `just raster-stages`, `just raster-stages 64 48 3`.
raster-stages *args: bench
    ./bench raster-stages {{ args }}

# Full-scene diffuse shading (224x224 grid at 640x480 by default):
# `just shade-only`, `just shade-only 8 64 48 3`.
shade-only *args: bench
    ./bench shade-only {{ args }}

# Raw texel fetch across layouts (defaults: all layouts, both orders).
fetch *args: bench
    ./bench {{ args }}

# Layout comparison on the sphere scene (defaults: all layouts).
scene *args: bench
    ./bench scene {{ args }}

# Serial vs tiled scaling on the sphere scene.
scene-threads: bench
    ./bench scene-threads

# Serial vs tiled scaling on the procedural grid (defaults: 224 cols, 1920x1080).
scene-stress *args: bench
    ./bench scene-stress {{ args }}

# Chunk culling timing and diagnostics (defaults: 500 cols, 1920x1080).
scene-cull *args: bench
    ./bench scene-cull {{ args }}

# Heap-aging diagnostic (defaults: 640x480, 65536 nodes, seed 681681).
heap-aging *args: bench
    ./bench heap-aging {{ args }}

# Remove build outputs.
clean:
    rm -f raster bench

# Install the git pre-commit hook.
hooks-install:
    git config core.hooksPath .githooks
    @echo "hooks installed"
