package main

import "core:fmt"
import "core:os"
import "core:strconv"
import cameras "src:camera"
import "src:framebuffer"
import "src:gltf"
import "src:logs"
import meshes "src:mesh"
import "src:pbr"
import "src:render"
import "src:shade"
import shadows "src:shadow"
import "src:tiled"
import "src:vmath"

@(private)
bench_hierarchical_z_enabled :: proc() -> bool {
	_, enabled := os.lookup_env_alloc("RASTER_HIZ", context.temp_allocator)
	return enabled
}

@(private)
bench_deferred_enabled :: proc() -> bool {
	_, disabled := os.lookup_env_alloc("RASTER_NO_DEFERRED", context.temp_allocator)
	return !disabled
}

@(private)
bench_hdr_enabled :: proc() -> bool {
	_, enabled := os.lookup_env_alloc("RASTER_HDR", context.temp_allocator)
	return enabled
}

@(private)
bench_antialias_enabled :: proc() -> bool {
	_, enabled := os.lookup_env_alloc("RASTER_AA", context.temp_allocator)
	return enabled
}

@(private)
bench_supersample_enabled :: proc() -> bool {
	_, enabled := os.lookup_env_alloc("RASTER_SSAA", context.temp_allocator)
	return enabled
}

@(private)
bench_soft_shadows_enabled :: proc() -> bool {
	_, enabled := os.lookup_env_alloc("RASTER_SOFT_SHADOWS", context.temp_allocator)
	return enabled
}

// Whether models block reflections of the studio, which then lights them.
@(private)
bench_openness_enabled :: proc() -> bool {
	_, enabled := os.lookup_env_alloc("RASTER_OPENNESS", context.temp_allocator)
	return enabled
}

// The contrast up to which surfaces are shaded coarsely; 0 without the variable.
@(private)
bench_coarse_contrast :: proc() -> f32 {
	text := os.get_env_alloc("RASTER_COARSE", context.temp_allocator)
	contrast, _ := strconv.parse_f32(text)
	return contrast
}

// One rendered configuration: optional PBR maps plus a diffuse control.
Variant :: struct {
	name:               string,
	slug:               string,
	base_encoded:       bool,
	use_mr:             bool,
	use_normal:         bool,
	use_env:            bool,
	env_specular_scale: f32,
	shading:            shade.Shading,
	clearcoat:          f32,
	sheen:              vmath.Vec3,
	lights:             []gltf.Light,
}

// A non-empty list needs a directional light, or the sun is off.
@(private = "file")
PUNCTUAL_LIGHTS := [4]gltf.Light {
	{kind = .Directional, color = {1, 1, 1}, intensity = 0.6, direction = {0, -0.6, -0.8}},
	{kind = .Point, color = {1, 1, 1}, intensity = 4, range = 10, position = {2, 1, 2}},
	{kind = .Point, color = {1, 1, 1}, intensity = 4, range = 10, position = {-2, 1, 2}},
	{
		kind = .Spot,
		color = {1, 1, 1},
		intensity = 8,
		position = {0, 2, 3},
		direction = {0, -0.5547002, -0.8320503},
		inner_cone = 0.2,
		outer_cone = 0.5,
	},
}

VARIANTS := [11]Variant {
	{name = "direct only", slug = "direct-only", shading = .Pbr},
	{
		name = "metallic-roughness only",
		slug = "metallic-roughness-only",
		use_mr = true,
		shading = .Pbr,
	},
	{name = "normal map only", slug = "normal-map-only", use_normal = true, shading = .Pbr},
	{name = "diffuse IBL only", slug = "diffuse-ibl-only", use_env = true, shading = .Pbr},
	{
		name = "specular IBL only",
		slug = "specular-ibl-only",
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
	},
	{
		name = "full material",
		slug = "full-material",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
	},
	{
		name = "diffuse baseline",
		slug = "diffuse-baseline",
		base_encoded = true,
		shading = .Diffuse,
	},
	{name = "diffuse with sRGB base", slug = "diffuse-srgb", shading = .Diffuse},
	{
		name = "clearcoat",
		slug = "clearcoat",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		clearcoat = 1,
	},
	{
		name = "sheen",
		slug = "sheen",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		sheen = {0.8, 0.6, 0.4},
	},
	{
		name = "punctual lights",
		slug = "punctual",
		use_mr = true,
		use_normal = true,
		use_env = true,
		env_specular_scale = 1,
		shading = .Pbr,
		lights = PUNCTUAL_LIGHTS[:],
	},
}

VARIANT_KEYS := [12]string {
	"all",
	"direct",
	"mr",
	"normal",
	"diffuse-ibl",
	"specular-ibl",
	"full",
	"diffuse",
	"diffuse-srgb",
	"clearcoat",
	"sheen",
	"punctual",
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

check_layout_key :: proc(key: string) {
	switch key {
	case "", "row-major", "tiled4x4", "morton":
	case:
		bench_usage_error(
			fmt.tprintf("unknown layout '%s': expected row-major, tiled4x4 or morton", key),
		)
	}
}

checksum_framebuffer :: proc(pixels: []u32) -> u64 {
	hash: u64
	for texel in pixels {
		hash = hash * 0x100000001B3 + u64(texel)
	}
	return hash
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
		task.mesh,
		task.textures,
		task.material,
		task.camera,
		&task.renderer.state,
		task.shadows_enabled,
		task.shading,
	)
}

usage :: proc() {
	fmt.eprint(
		"usage: bench <mode> [arguments]\n" +
		"  pbr-profile [width height reps variant workers wait]\n" +
		"      variant: all, direct, mr, normal, diffuse-ibl, specular-ibl, full, diffuse,\n" +
		"               diffuse-srgb, clearcoat, sheen, punctual\n" +
		"      workers: 0 renders serially\n" +
		"  raster-stages [width height reps]\n" +
		"  shade-only [columns width height reps]\n" +
		"  fetch [row-major|tiled4x4|morton] [sequential|shuffled]\n" +
		"  scene [row-major|tiled4x4|morton]\n" +
		"  scene-threads\n" +
		"  scene-stress [columns width height]\n" +
		"  scene-cull [columns width height triangles-per-chunk only workers warmups]\n" +
		"      only: clear-only, facing, facing-chunked, behind, behind-chunked; \"\" is all\n" +
		"      workers: 0 renders serially\n" +
		"  heap-aging [width height chain-nodes churn-seed]\n" +
		"  gltf <path>\n" +
		"  frame <obj|path.glb> [width height frames workers dump.tga]\n" +
		"      workers: 0 picks the default worker count\n" +
		"  moving <path.glb> <turn|strafe|fly|orbit> [width height frames workers dump-prefix]\n" +
		"      RASTER_REUSE: how far a colour may be off to be reused, 0.1 by default\n" +
		"      RASTER_VIEW: the first view, as \"x y z yaw pitch fov near far\"\n" +
		"  present <obj|path.glb> [cols rows reps]\n" +
		"  compare <a.tga> <b.tga>\n",
	)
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

Quad_Origin :: struct {
	x, y: u32,
}

FETCH_WIDTH :: 4096

FETCH_HEIGHT :: 4096

FETCH_GRID :: 2048

FETCH_QUADS :: FETCH_GRID * FETCH_GRID

main :: proc() {
	logs.init({console = logs.everything(.Warning), file = logs.everything(.Off)})
	args := os.args
	if len(args) < 2 {
		usage()
		os.exit(2)
	}
	switch args[1] {
	case "fetch":
		run_fetch(args[2:])
	case "frame":
		run_frame(args)
	case "moving":
		run_moving(args)
	case "present":
		run_present(args)
	case "compare":
		run_compare(args)
	case "raster-stages":
		run_raster_stages(args)
	case "pbr-profile":
		run_pbr_profile(args)
	case "shade-only":
		run_shade_only(args)
	case "scene":
		run_scene(args[2:])
	case "scene-threads":
		run_scene_threads()
	case "scene-stress":
		run_scene_stress(args)
	case "scene-cull":
		run_scene_cull(args)
	case "heap-aging":
		run_heap_aging(args)
	case "gltf":
		run_gltf(args)
	case:
		fmt.eprintf("bench: unknown mode '%s'\n", args[1])
		usage()
		os.exit(2)
	}
}
