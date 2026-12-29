package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import cameras "src:camera"
import "src:framebuffer"
import "src:logs"
import meshes "src:mesh"
import "src:pbr"
import "src:render"
import "src:shade"
import shadows "src:shadow"
import "src:texture"
import "src:tiled"

// The contrast up to which surfaces are shaded coarsely; 0 without the variable.
@(private)
bench_coarse_contrast :: proc() -> f32 {
	text := os.get_env_alloc("RASTER_COARSE", context.temp_allocator)
	contrast, _ := strconv.parse_f32(text)
	return contrast
}

// Decimal digits only; anything else, or a value beyond int, is rejected.
parse_count :: proc(text: string) -> (value: int, ok: bool) {
	for character in text {
		if character < '0' || character > '9' {
			return 0, false
		}

		digit := int(character - '0')
		if value > (max(int) - digit) / 10 {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, len(text) > 0
}

// The fallback when the argument is absent; a usage error when it is invalid.
parse_extent :: proc(args: []string, index: int, fallback: int, minimum := 1) -> int {
	if index >= len(args) {
		return fallback
	}

	value, ok := parse_count(args[index])
	if !ok || value < minimum {
		bench_usage_error(
			fmt.tprintf("invalid argument '%s': expected an integer >= %d", args[index], minimum),
		)
	}
	return value
}

@(rodata)
LAYOUT_KEYS := [texture.Layout]string {
	.Row_Major = "row-major",
	.Tiled_4x4 = "tiled4x4",
	.Morton    = "morton",
}

check_layout_key :: proc(key: string) {
	if key == "" {
		return
	}
	for layout in texture.Layout {
		if LAYOUT_KEYS[layout] == key {
			return
		}
	}
	bench_usage_error(
		fmt.tprintf("unknown layout '%s': expected row-major, tiled4x4 or morton", key),
	)
}

// One render through either path. All scratch is caller-owned; the task
// only borrows it for the duration of the benchmark.
Render_Task :: struct {
	fb:              ^framebuffer.Framebuffer,
	mesh:            ^meshes.Mesh,
	textures:        ^tiled.Pbr_Scene_Textures,
	material:        pbr.Material,
	camera:          cameras.Camera,
	shadow:          ^shadows.Map,
	prepared:        ^[dynamic]shade.Prepared_Triangle,
	renderer:        ^tiled.Renderer,
	shadows_enabled: bool,
	workers:         int,
	shading:         shade.Shading,
	diagnostics:     ^shade.Stats,
	chunks:          []meshes.Chunk,
}

// One serial diffuse render, the path the scene benchmarks measure.
Diffuse_Task :: struct {
	fb:          ^framebuffer.Framebuffer,
	mesh:        ^meshes.Mesh,
	texture:     ^texture.Texture,
	camera:      cameras.Camera,
	shadow:      ^shadows.Map,
	prepared:    ^[dynamic]shade.Prepared_Triangle,
	diagnostics: ^shade.Stats,
	chunks:      []meshes.Chunk,
}

diffuse_task_once :: proc(task: ^Diffuse_Task) -> bool {
	return render.scene_diffuse(
		task.fb,
		task.mesh,
		task.texture,
		task.camera,
		task.shadow,
		task.prepared,
		true,
		task.diagnostics,
		task.chunks,
	)
}

render_task_once :: proc(task: ^Render_Task) -> bool {
	if task.workers == 0 {
		return render.scene_pbr(
			task.fb,
			task.mesh,
			task.textures,
			task.material,
			task.camera,
			task.shadow,
			task.prepared,
			task.shadows_enabled,
			task.shading,
		)
	}
	return tiled.draw_mesh(
		task.fb,
		{task.mesh, task.textures^, task.material, task.chunks},
		task.camera,
		&task.renderer.state,
		{task.shading, task.shadows_enabled, true, 0, 0, task.diagnostics},
	)
}

Mode :: enum {
	Pbr_Profile,
	Raster_Stages,
	Shade_Only,
	Fetch,
	Scene,
	Scene_Threads,
	Scene_Stress,
	Scene_Cull,
	Heap_Aging,
	Gltf,
	Frame,
	Moving,
	Present,
	Compare,
}

Command :: struct {
	name:  string,
	usage: string,
	run:   proc(args: []string),
}

@(rodata)
COMMANDS := [Mode]Command {
	.Pbr_Profile = {
		name = "pbr-profile",
		usage = "  pbr-profile [width height reps variant workers wait]\n" +
		"      variant: all, direct, mr, normal, diffuse-ibl, specular-ibl, full, diffuse,\n" +
		"               diffuse-srgb, clearcoat, sheen, punctual\n" +
		"      workers: 0 renders serially\n",
		run = run_pbr_profile,
	},
	.Raster_Stages = {
		name = "raster-stages",
		usage = "  raster-stages [width height reps]\n",
		run = run_raster_stages,
	},
	.Shade_Only = {
		name = "shade-only",
		usage = "  shade-only [columns width height reps]\n",
		run = run_shade_only,
	},
	.Fetch = {
		name = "fetch",
		usage = "  fetch [row-major|tiled4x4|morton] [sequential|shuffled]\n",
		run = run_fetch,
	},
	.Scene = {name = "scene", usage = "  scene [row-major|tiled4x4|morton]\n", run = run_scene},
	.Scene_Threads = {
		name = "scene-threads",
		usage = "  scene-threads\n",
		run = run_scene_threads,
	},
	.Scene_Stress = {
		name = "scene-stress",
		usage = "  scene-stress [columns width height]\n",
		run = run_scene_stress,
	},
	.Scene_Cull = {
		name = "scene-cull",
		usage = "  scene-cull [columns width height triangles-per-chunk only workers warmups]\n" +
		"      only: clear-only, facing, facing-chunked, behind, behind-chunked; \"\" is all\n" +
		"      workers: 0 renders serially\n",
		run = run_scene_cull,
	},
	.Heap_Aging = {
		name = "heap-aging",
		usage = "  heap-aging [width height chain-nodes churn-seed]\n",
		run = run_heap_aging,
	},
	.Gltf = {name = "gltf", usage = "  gltf <path>\n", run = run_gltf},
	.Frame = {
		name = "frame",
		usage = "  frame <obj|path.glb> [width height frames workers dump.tga]\n" +
		"      workers: 0 picks the default worker count\n",
		run = run_frame,
	},
	.Moving = {
		name = "moving",
		usage = "  moving <path.glb> <turn|strafe|fly|orbit> [width height frames workers dump-prefix]\n" +
		"      RASTER_REUSE: how far a colour may be off to be reused, 0.1 by default\n" +
		"      RASTER_VIEW: the first view, as \"x y z yaw pitch fov near far\"\n",
		run = run_moving,
	},
	.Present = {
		name = "present",
		usage = "  present <obj|path.glb> [cols rows reps]\n",
		run = run_present,
	},
	.Compare = {name = "compare", usage = "  compare <a.tga> <b.tga>\n", run = run_compare},
}

usage :: proc() {
	fmt.eprint("usage: bench <mode> [arguments]\n")
	for command in slice.enumerated_array(&COMMANDS) {
		fmt.eprint(command.usage)
	}
}

// 4096x4096 two-color checker, 16px cells.
make_checker_4k :: proc(allocator := context.allocator) -> []u32 {
	pixels := make([]u32, 4096 * 4096, allocator)
	for y in 0 ..< 4096 {
		for x in 0 ..< 4096 {
			white := ((x / 16) + (y / 16)) % 2 == 0
			pixels[y * 4096 + x] = 0xFFFFFFFF if white else 0xFF101010
		}
	}
	return pixels
}

bench_fail :: proc(message: string) {
	fmt.eprintf("bench: %s\n", message)
	os.exit(1)
}

bench_usage_error :: proc(message: string) {
	fmt.eprintf("bench: %s\n", message)
	os.exit(2)
}

main :: proc() {
	logs.init({console = logs.everything(.Warning), file = logs.everything(.Off)})
	args := os.args
	if len(args) < 2 {
		usage()
		os.exit(2)
	}
	for command in slice.enumerated_array(&COMMANDS) {
		if command.name == args[1] {
			command.run(args[2:])
			return
		}
	}

	fmt.eprintf("bench: unknown mode '%s'\n", args[1])
	usage()
	os.exit(2)
}
