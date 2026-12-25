package main

import "core:fmt"
import "core:os"
import cameras "src:camera"
import "src:framebuffer"
import "src:gltf"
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

parse_extent :: proc(args: []string, index: int, fallback: int) -> int {
	if index >= len(args) {
		return fallback
	}

	value := 0
	for byte in args[index] {
		if byte < '0' || byte > '9' {
			return fallback
		}
		value = value * 10 + int(byte - '0')
	}
	return value if value != 0 else fallback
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
		"usage: bench pbr-profile [width [height [reps [variant [workers [wait]]]]]\n" +
		"  variant: all, direct, mr, normal, diffuse-ibl, specular-ibl, full, diffuse, diffuse-srgb, clearcoat, sheen, punctual\n" +
		"  workers: 0 renders serial, N renders tiled with N workers\n" +
		"usage: bench raster-stages [width [height [reps]]]\n" +
		"usage: bench shade-only [columns [width [height [reps]]]]\n" +
		"usage: bench [row-major|tiled4x4|morton] [sequential|shuffled]\n" +
		"usage: bench scene [row-major|tiled4x4|morton]\n" +
		"usage: bench scene-threads\n" +
		"usage: bench scene-stress [columns [width [height]]]\n",
	)
}

// 4096x4096 two-color checker, 16px cells; mirrors make_checker_4k.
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
	fmt.eprintf("texture benchmark failed: %s\n", message)
	os.exit(1)
}

bench_usage_error :: proc(message: string) {
	fmt.eprintf("texture benchmark failed: %s\n", message)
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
	args := os.args
	if len(args) < 2 {
		run_fetch(args[1:])
		return
	}
	switch args[1] {
	case "frame":
		run_frame(args)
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
		run_fetch(args[1:])
	}
}
