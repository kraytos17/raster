package bench

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:time"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:raster"
import "src:render"

@(private = "file")
bench_hierarchical_z_enabled :: proc() -> bool {
	_, disabled := os.lookup_env_alloc("RASTER_NO_HIZ", context.temp_allocator)
	return !disabled
}

@(private = "file")
bench_deferred_enabled :: proc() -> bool {
	_, disabled := os.lookup_env_alloc("RASTER_NO_DEFERRED", context.temp_allocator)
	return !disabled
}

@(private = "file")
bench_hdr_enabled :: proc() -> bool {
	_, enabled := os.lookup_env_alloc("RASTER_HDR", context.temp_allocator)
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
	shading:            render.Floor_Shading,
}

VARIANTS := [8]Variant {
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
}

VARIANT_KEYS := [9]string {
	"all",
	"direct",
	"mr",
	"normal",
	"diffuse-ibl",
	"specular-ibl",
	"full",
	"diffuse",
	"diffuse-srgb",
}

matches_variant :: proc(key: string, variant: Variant) -> bool {
	switch key {
	case "all":
		return true
	case "direct":
		return variant.name == "direct only"
	case "mr":
		return variant.name == "metallic-roughness only"
	case "normal":
		return variant.name == "normal map only"
	case "diffuse-ibl":
		return variant.name == "diffuse IBL only"
	case "specular-ibl":
		return variant.name == "specular IBL only"
	case "full":
		return variant.name == "full material"
	case "diffuse":
		return variant.name == "diffuse baseline"
	case "diffuse-srgb":
		return variant.name == "diffuse with sRGB base"
	}
	return false
}

// Positive decimal digits, else fallback; zero falls back like the C++
// parse_extent.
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

variant_textures :: proc(
	loaded: ^assets.Loaded_Pbr_Material,
	encoded_base: ^memory.Texture2D,
	variant: Variant,
) -> (
	textures: render.Pbr_Scene_Textures,
	material: pbr.Material,
) {
	base := &loaded.base_color_texture
	if variant.base_encoded {
		base = encoded_base
	}

	textures = render.Pbr_Scene_Textures {
		base = base,
	}
	if variant.use_mr {
		textures.metallic_roughness = &loaded.metallic_roughness_texture
	}
	if variant.use_normal {
		textures.normal_map = &loaded.normal_map_texture
	}
	if variant.use_env {
		textures.environment = &loaded.environment
	}

	material = loaded.factors
	material.env_specular_scale = variant.env_specular_scale
	return textures, material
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
	fb:              ^memory.Framebuffer,
	mesh:            ^assets.Mesh,
	textures:        ^render.Pbr_Scene_Textures,
	material:        pbr.Material,
	camera:          render.FREE_LOOK_CAMERA,
	shadow:          ^render.Shadow_Map,
	prepared:        ^[dynamic]render.Prepared_Triangle,
	renderer:        ^render.Tile_Renderer,
	shadows_enabled: bool,
	workers:         int,
	shading:         render.Floor_Shading,
}

render_task_once :: proc(task: ^Render_Task) -> bool {
	if task.workers == 0 {
		return render.render_scene_pbr(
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
	return render.render_scene_tiled(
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
		"  variant: all, direct, mr, normal, diffuse-ibl, specular-ibl, full, diffuse, diffuse-srgb\n" +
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

run_shade_only :: proc(args: []string) {
	columns := parse_extent(args, 2, 224)
	width := parse_extent(args, 3, 640)
	height := parse_extent(args, 4, 480)
	repetitions := max(parse_extent(args, 5, 11), 3)
	checker := make_checker_4k(context.temp_allocator)
	texture, tex_err := memory.texture_init(4096, 4096, checker, .Tiled_4x4, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("shade-only texture build failed")
	}

	defer memory.texture_destroy(&texture)
	mesh := assets.make_grid_mesh(columns, columns, 30, -0.5, -90, 8)
	defer assets.mesh_destroy(&mesh)
	camera := render.FREE_LOOK_CAMERA {
		position = {0, 6, 6},
		yaw      = 0,
		pitch    = -0.19,
	}

	fb, fb_err := memory.framebuffer_init(width, height)
	if fb_err != .None {
		bench_fail("shade-only framebuffer build failed")
	}

	defer memory.framebuffer_destroy(&fb)
	shadow := render.shadow_map_init()
	defer render.shadow_map_destroy(&shadow)
	prepared: [dynamic]render.Prepared_Triangle
	defer delete(prepared)

	render_once :: proc(
		fb: ^memory.Framebuffer,
		mesh: ^assets.Mesh,
		texture: ^memory.Texture2D,
		camera: render.FREE_LOOK_CAMERA,
		shadow: ^render.Shadow_Map,
		prepared: ^[dynamic]render.Prepared_Triangle,
	) -> bool {
		return render.render_scene_diffuse(fb, mesh, texture, camera, shadow, prepared, true)
	}

	for _ in 0 ..< 2 {
		if !render_once(&fb, &mesh, &texture, camera, &shadow, &prepared) {
			bench_fail("shade-only render failed")
		}
	}

	times := make([]f64, repetitions, context.temp_allocator)
	for i in 0 ..< repetitions {
		start := time.now()
		if !render_once(&fb, &mesh, &texture, camera, &shadow, &prepared) {
			bench_fail("shade-only render failed")
		}
		times[i] = time.duration_milliseconds(time.since(start))
	}

	slice.sort(times)
	checksum := checksum_framebuffer(fb.color)
	fmt.printf(
		"shade-only serial: %d triangles at %dx%d, median %.3f ms/frame (%d runs, 2 warmups), checksum=%016x\n",
		len(mesh.indices) / 3,
		width,
		height,
		times[len(times) / 2],
		repetitions,
		checksum,
	)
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

make_quad_order :: proc(randomized: bool, allocator := context.allocator) -> [dynamic]Quad_Origin {
	order := make([dynamic]Quad_Origin, 0, FETCH_QUADS, allocator)
	for y in 0 ..< FETCH_GRID {
		for x in 0 ..< FETCH_GRID {
			append(&order, Quad_Origin{u32(x * 2), u32(y * 2)})
		}
	}
	if randomized {
		state: u32 = 0x52415354
		next_random :: proc(state: ^u32) -> u32 {
			s := state^
			s = s ~ (s << 13)
			s = s ~ (s >> 17)
			s = s ~ (s << 5)
			state^ = s
			return s
		}

		index := len(order)
		for index > 1 {
			swap_index := int(next_random(&state) % u32(index))
			order[index - 1], order[swap_index] = order[swap_index], order[index - 1]
			index -= 1
		}
	}
	return order
}

run_fetch_pass :: proc(
	layout: memory.Texture_Layout,
	order: []Quad_Origin,
	texels: []u32,
	checksum: ^u64,
) -> f64 {
	start := time.now()
	for quad in order {
		x := int(quad.x)
		y := int(quad.y)
		checksum^ += u64(texels[memory.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y, x)])
		checksum^ += u64(texels[memory.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y, x + 1)])
		checksum^ += u64(texels[memory.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y + 1, x)])
		checksum^ += u64(
			texels[memory.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y + 1, x + 1)],
		)
	}
	return time.duration_milliseconds(time.since(start))
}

run_fetch_layout :: proc(name: string, layout: memory.Texture_Layout, order: []Quad_Origin) {
	span := memory.layout_span(layout, FETCH_WIDTH, FETCH_HEIGHT)
	storage := make([]u32, span, context.temp_allocator)
	for y in 0 ..< FETCH_HEIGHT {
		for x in 0 ..< FETCH_WIDTH {
			storage[memory.layout_index(layout, FETCH_WIDTH, FETCH_HEIGHT, y, x)] =
				u32(x * 17) ~ u32(y * 31)
		}
	}

	checksum: u64
	run_fetch_pass(layout, order, storage, &checksum)
	times := make([]f64, 7, context.temp_allocator)
	for i in 0 ..< 7 {
		times[i] = run_fetch_pass(layout, order, storage, &checksum)
	}

	slice.sort(times)
	median_ms := times[len(times) / 2]
	fmt.printf(
		"%s: median %.3f ms/pass, %.3f ns/quad (7 runs), checksum=%d\n",
		name,
		median_ms,
		median_ms * 1e6 / f64(FETCH_QUADS),
		checksum,
	)
}

run_scene_layout :: proc(
	name: string,
	layout: memory.Texture_Layout,
	checker: []u32,
	mesh: ^assets.Mesh,
	width, height: int,
) -> f64 {
	texture, tex_err := memory.texture_init(4096, 4096, checker, layout, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("scene texture build failed")
	}
	defer memory.texture_destroy(&texture)

	camera := render.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}
	fb, fb_err := memory.framebuffer_init(width, height)
	if fb_err != .None {
		bench_fail("scene framebuffer build failed")
	}
	defer memory.framebuffer_destroy(&fb)
	shadow := render.shadow_map_init()
	defer render.shadow_map_destroy(&shadow)
	prepared: [dynamic]render.Prepared_Triangle
	defer delete(prepared)

	render_once :: proc(
		fb: ^memory.Framebuffer,
		mesh: ^assets.Mesh,
		texture: ^memory.Texture2D,
		camera: render.FREE_LOOK_CAMERA,
		shadow: ^render.Shadow_Map,
		prepared: ^[dynamic]render.Prepared_Triangle,
	) -> bool {
		return render.render_scene_diffuse(fb, mesh, texture, camera, shadow, prepared, true)
	}
	for _ in 0 ..< 1 {
		if !render_once(&fb, mesh, &texture, camera, &shadow, &prepared) {
			bench_fail("scene benchmark warmup render failed")
		}
	}
	times := make([]f64, 3, context.temp_allocator)
	for i in 0 ..< 3 {
		start := time.now()
		if !render_once(&fb, mesh, &texture, camera, &shadow, &prepared) {
			bench_fail("scene benchmark render failed")
		}
		times[i] = time.duration_milliseconds(time.since(start))
	}
	slice.sort(times)
	median := times[len(times) / 2]
	fmt.printf(
		"%s: 4K texture + %d triangles at %dx%d, median %.3f ms/frame (3 runs)\n",
		name,
		len(mesh.indices) / 3,
		width,
		height,
		median,
	)
	return median
}

run_scene :: proc(args: []string) {
	filter := "" if len(args) < 1 else args[0]

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	if mesh_err != .None {
		bench_fail("could not load bundled clipping sphere OBJ")
	}
	defer assets.mesh_destroy(&mesh)

	checker := make_checker_4k(context.temp_allocator)

	row_major_ms, tiled_ms, morton_ms := -1.0, -1.0, -1.0
	if filter == "" || filter == "row-major" {
		row_major_ms = run_scene_layout("layout_right scene", .Row_Major, checker, &mesh, 640, 480)
	}
	if filter == "" || filter == "tiled4x4" {
		tiled_ms = run_scene_layout("tiled4x4 scene", .Tiled_4x4, checker, &mesh, 640, 480)
	}
	if filter == "" || filter == "morton" {
		morton_ms = run_scene_layout("Morton scene", .Morton, checker, &mesh, 640, 480)
	}
	if filter == "" {
		fmt.printf(
			"scene relative to layout_right: tiled %.2f x, Morton %.2f x\n",
			row_major_ms / tiled_ms,
			row_major_ms / morton_ms,
		)
	}
}

run_thread_scaling :: proc(
	label: string,
	mesh: ^assets.Mesh,
	texture: ^memory.Texture2D,
	camera: render.FREE_LOOK_CAMERA,
	width, height, warmups, measured: int,
) {
	serial_render :: proc(
		fb: ^memory.Framebuffer,
		mesh: ^assets.Mesh,
		texture: ^memory.Texture2D,
		camera: render.FREE_LOOK_CAMERA,
	) -> bool {
		shadow := render.shadow_map_init()
		defer render.shadow_map_destroy(&shadow)
		prepared: [dynamic]render.Prepared_Triangle
		defer delete(prepared)
		return render.render_scene_diffuse(fb, mesh, texture, camera, &shadow, &prepared, true)
	}

	fb, fb_err := memory.framebuffer_init(width, height)
	if fb_err != .None {
		bench_fail("thread scaling framebuffer build failed")
	}
	defer memory.framebuffer_destroy(&fb)
	for _ in 0 ..< warmups {
		if !serial_render(&fb, mesh, texture, camera) {
			bench_fail("serial render failed")
		}
	}
	times := make([]f64, measured, context.temp_allocator)
	for i in 0 ..< measured {
		start := time.now()
		if !serial_render(&fb, mesh, texture, camera) {
			bench_fail("serial render failed")
		}
		times[i] = time.duration_milliseconds(time.since(start))
	}
	slice.sort(times)
	serial_median := times[len(times) / 2]
	fmt.printf(
		"serial %s: %d triangles at %dx%d, median %.3f ms/frame (%d runs)\n",
		label,
		len(mesh.indices) / 3,
		width,
		height,
		serial_median,
		measured,
	)

	concurrency_levels := [?]int{1, 2, 4, 8}
	for concurrency in concurrency_levels {
		renderer: render.Tile_Renderer
		if !render.tile_renderer_init(&renderer, concurrency) {
			bench_fail("threaded render failed")
		}

		renderer.state.use_hierarchical_z = bench_hierarchical_z_enabled()
		renderer.state.use_deferred_shading = bench_deferred_enabled()
		defer render.tile_renderer_destroy(&renderer)
		tiled_fb, tiled_err := memory.framebuffer_init(width, height)
		if tiled_err != .None {
			bench_fail("threaded render failed")
		}

		defer memory.framebuffer_destroy(&tiled_fb)
		textures := render.Pbr_Scene_Textures {
			base = texture,
		}

		tiled_render :: proc(
			fb: ^memory.Framebuffer,
			mesh: ^assets.Mesh,
			textures: ^render.Pbr_Scene_Textures,
			camera: render.FREE_LOOK_CAMERA,
			renderer: ^render.Tile_Renderer,
		) -> bool {
			return render.render_scene_tiled(
				fb,
				mesh,
				textures,
				{},
				camera,
				&renderer.state,
				true,
				.Diffuse,
			)
		}
		for _ in 0 ..< warmups {
			if !tiled_render(&tiled_fb, mesh, &textures, camera, &renderer) {
				bench_fail("threaded render failed")
			}
		}

		tiled_times := make([]f64, measured, context.temp_allocator)
		for i in 0 ..< measured {
			start := time.now()
			if !tiled_render(&tiled_fb, mesh, &textures, camera, &renderer) {
				bench_fail("threaded render failed")
			}
			tiled_times[i] = time.duration_milliseconds(time.since(start))
		}

		slice.sort(tiled_times)
		threaded_median := tiled_times[len(tiled_times) / 2]
		fmt.printf(
			"tile concurrency %d: median %.3f ms/frame, %.2fx serial (%d runs)\n",
			concurrency,
			threaded_median,
			serial_median / threaded_median,
			measured,
		)
	}
}

run_scene_threads :: proc() {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	if mesh_err != .None {
		bench_fail("could not load bundled clipping sphere OBJ")
	}

	defer assets.mesh_destroy(&mesh)
	checker := make_checker_4k(context.temp_allocator)
	texture, tex_err := memory.texture_init(4096, 4096, checker, .Tiled_4x4, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("scene-threads texture build failed")
	}

	defer memory.texture_destroy(&texture)
	camera := render.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}
	run_thread_scaling("tiled-layout baseline", &mesh, &texture, camera, 640, 480, 2, 7)
}

CULL_WARMUP_DEFAULT :: 1
CULL_MEASURED :: 5

run_scene_cull_config :: proc(
	label: string,
	mesh: ^assets.Mesh,
	texture: ^memory.Texture2D,
	camera: render.FREE_LOOK_CAMERA,
	chunks: []assets.SceneChunk,
	threads: int,
	width, height, warmups: int,
	diagnostics: ^render.SceneRenderDiagnostics,
) -> f64 {
	fb, fb_err := memory.framebuffer_init(width, height)
	if fb_err != .None {
		bench_fail("scene-cull framebuffer build failed")
	}

	defer memory.framebuffer_destroy(&fb)
	if threads == 0 {
		shadow := render.shadow_map_init()
		defer render.shadow_map_destroy(&shadow)
		prepared: [dynamic]render.Prepared_Triangle
		defer delete(prepared)
		run_once :: proc(
			fb: ^memory.Framebuffer,
			mesh: ^assets.Mesh,
			texture: ^memory.Texture2D,
			camera: render.FREE_LOOK_CAMERA,
			shadow: ^render.Shadow_Map,
			prepared: ^[dynamic]render.Prepared_Triangle,
			diagnostics: ^render.SceneRenderDiagnostics,
			chunks: []assets.SceneChunk,
		) -> bool {
			return render.render_scene_diffuse(
				fb,
				mesh,
				texture,
				camera,
				shadow,
				prepared,
				true,
				diagnostics,
				chunks,
				camera.position,
			)
		}
		for _ in 0 ..< warmups {
			if !run_once(&fb, mesh, texture, camera, &shadow, &prepared, diagnostics, chunks) {
				bench_fail("scene-cull render failed")
			}
		}

		times := make([]f64, CULL_MEASURED, context.temp_allocator)
		for i in 0 ..< CULL_MEASURED {
			start := time.now()
			if !run_once(&fb, mesh, texture, camera, &shadow, &prepared, diagnostics, chunks) {
				bench_fail("scene-cull render failed")
			}
			times[i] = time.duration_milliseconds(time.since(start))
		}

		slice.sort(times)
		median := times[len(times) / 2]
		fmt.printf(
			"scene-cull %s: median %.3f ms/frame (%d runs) [src=%d rej_tri=%d clipped=%d prep=%d submitted=%d src_chunks=%d rej_chunks=%d hiz_cam=%d]\n",
			label,
			median,
			CULL_MEASURED,
			diagnostics.source_triangles,
			diagnostics.frustum_rejected_triangles,
			diagnostics.clipped_triangles,
			diagnostics.prepared_triangles,
			diagnostics.rasterized_triangle_submissions,
			diagnostics.source_chunks,
			diagnostics.frustum_rejected_chunks,
			diagnostics.hiz_culled_camera_submissions,
		)
		return median
	}

	renderer: render.Tile_Renderer
	if !render.tile_renderer_init(&renderer, threads) {
		bench_fail("scene-cull render failed")
	}

	renderer.state.use_hierarchical_z = bench_hierarchical_z_enabled()
	renderer.state.use_deferred_shading = bench_deferred_enabled()
	defer render.tile_renderer_destroy(&renderer)
	textures := render.Pbr_Scene_Textures {
		base = texture,
	}

	run_once := proc(
		fb: ^memory.Framebuffer,
		mesh: ^assets.Mesh,
		textures: ^render.Pbr_Scene_Textures,
		camera: render.FREE_LOOK_CAMERA,
		renderer: ^render.Tile_Renderer,
		diagnostics: ^render.SceneRenderDiagnostics,
		chunks: []assets.SceneChunk,
	) -> bool {
		return render.render_scene_tiled(
			fb,
			mesh,
			textures,
			{},
			camera,
			&renderer.state,
			true,
			.Diffuse,
			diagnostics,
			chunks,
			camera.position,
		)
	}
	for _ in 0 ..< warmups {
		if !run_once(&fb, mesh, &textures, camera, &renderer, diagnostics, chunks) {
			bench_fail("scene-cull render failed")
		}
	}

	times := make([]f64, CULL_MEASURED, context.temp_allocator)
	for i in 0 ..< CULL_MEASURED {
		start := time.now()
		if !run_once(&fb, mesh, &textures, camera, &renderer, diagnostics, chunks) {
			bench_fail("scene-cull render failed")
		}
		times[i] = time.duration_milliseconds(time.since(start))
	}

	slice.sort(times)
	median := times[len(times) / 2]
	fmt.printf(
		"scene-cull %s: median %.3f ms/frame (%d runs) [src=%d rej_tri=%d clipped=%d prep=%d submitted=%d src_chunks=%d rej_chunks=%d hiz_cam=%d]\n",
		label,
		median,
		CULL_MEASURED,
		diagnostics.source_triangles,
		diagnostics.frustum_rejected_triangles,
		diagnostics.clipped_triangles,
		diagnostics.prepared_triangles,
		diagnostics.rasterized_triangle_submissions,
		diagnostics.source_chunks,
		diagnostics.frustum_rejected_chunks,
		diagnostics.hiz_culled_camera_submissions,
	)
	return median
}

run_scene_cull :: proc(args: []string) {
	columns := parse_extent(args, 2, 500)
	width := parse_extent(args, 3, 1920)
	height := parse_extent(args, 4, 1080)
	triangles_per_chunk := parse_extent(args, 5, 128)
	only := "" if len(args) <= 6 else args[6]
	threads := 0 if len(args) <= 7 else parse_extent(args, 7, 0)
	warmups := 1 if len(args) <= 8 else parse_extent(args, 8, 1)
	checker := make_checker_4k(context.temp_allocator)
	texture, tex_err := memory.texture_init(4096, 4096, checker, .Tiled_4x4, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("scene-cull texture build failed")
	}

	defer memory.texture_destroy(&texture)
	mesh := assets.make_grid_mesh_tiled(columns, columns, 30, -0.5, -90, 8, 8)
	defer assets.mesh_destroy(&mesh)
	chunks := assets.make_scene_chunks(&mesh, triangles_per_chunk)
	defer delete(chunks)

	triangle_count := len(mesh.indices) / 3
	fmt.printf(
		"scene-cull: %d triangles in %d chunks at %dx%d\n",
		triangle_count,
		len(chunks),
		width,
		height,
	)

	facing_camera := render.FREE_LOOK_CAMERA {
		position = {0, 6, 6},
		yaw      = 0,
		pitch    = -0.19,
	}
	behind_camera := render.FREE_LOOK_CAMERA {
		position = {0, 6, 6},
		yaw      = math.PI,
		pitch    = -0.19,
	}

	empty_mesh := assets.Mesh{}
	defer assets.mesh_destroy(&empty_mesh)

	run_config :: proc(
		label: string,
		mesh: ^assets.Mesh,
		chunks: []assets.SceneChunk,
		camera: render.FREE_LOOK_CAMERA,
		threads, width, height, warmups: int,
		texture: ^memory.Texture2D,
	) -> f64 {
		diagnostics: render.SceneRenderDiagnostics
		return run_scene_cull_config(
			label,
			mesh,
			texture,
			camera,
			chunks,
			threads,
			width,
			height,
			warmups,
			&diagnostics,
		)
	}

	runs_config :: proc(only, name: string) -> bool {
		return len(only) == 0 || only == name
	}

	clear_median, behind_plain, behind_chunked := -1.0, -1.0, -1.0
	if runs_config(only, "clear-only") {
		clear_median = run_config(
			"clear-only baseline",
			&empty_mesh,
			nil,
			facing_camera,
			threads,
			width,
			height,
			warmups,
			&texture,
		)
	}
	if runs_config(only, "facing") {
		run_config(
			"facing unchunked",
			&mesh,
			nil,
			facing_camera,
			threads,
			width,
			height,
			warmups,
			&texture,
		)
	}
	if runs_config(only, "facing-chunked") {
		run_config(
			"facing chunked",
			&mesh,
			chunks[:],
			facing_camera,
			threads,
			width,
			height,
			warmups,
			&texture,
		)
	}
	if runs_config(only, "behind") {
		behind_plain = run_config(
			"behind-camera unchunked",
			&mesh,
			nil,
			behind_camera,
			threads,
			width,
			height,
			warmups,
			&texture,
		)
	}
	if runs_config(only, "behind-chunked") {
		behind_chunked = run_config(
			"behind-camera chunked",
			&mesh,
			chunks[:],
			behind_camera,
			threads,
			width,
			height,
			warmups,
			&texture,
		)
	}
	if len(only) == 0 {
		fmt.printf(
			"scene-cull culled-away cost: unchunked %.2fx clear, chunked %.2fx clear (%d runs)\n",
			behind_plain / clear_median,
			behind_chunked / clear_median,
			CULL_MEASURED,
		)
	}
}

run_scene_stress :: proc(args: []string) {
	columns := parse_extent(args, 2, 224)
	width := parse_extent(args, 3, 1920)
	height := parse_extent(args, 4, 1080)

	mesh := assets.make_grid_mesh(columns, columns, 30, -0.5, -90, 8)
	defer assets.mesh_destroy(&mesh)

	checker := make_checker_4k(context.temp_allocator)
	texture, tex_err := memory.texture_init(4096, 4096, checker, .Tiled_4x4, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("scene-stress texture build failed")
	}

	defer memory.texture_destroy(&texture)
	camera := render.FREE_LOOK_CAMERA {
		position = {0, 6, 6},
		yaw      = 0,
		pitch    = -0.19,
	}
	run_thread_scaling("grid stress", &mesh, &texture, camera, width, height, 1, 3)
}

run_fetch :: proc(args: []string) {
	layout_key := "" if len(args) < 1 else args[0]
	order_key := "" if len(args) < 2 else args[1]
	if layout_key != "" &&
	   layout_key != "row-major" &&
	   layout_key != "tiled4x4" &&
	   layout_key != "morton" {
		bench_usage_error(
			"usage: raster_texture_benchmark [scene] [row-major|tiled4x4|morton] [sequential|shuffled]",
		)
	}
	if order_key != "" && order_key != "sequential" && order_key != "shuffled" {
		bench_usage_error(
			"usage: raster_texture_benchmark [scene] [row-major|tiled4x4|morton] [sequential|shuffled]",
		)
	}

	fmt.printf(
		"mode=fetch, %dx%d RGBA texture (64 MiB), 1 warmups, 7 measured passes; time.now median\n",
		FETCH_WIDTH,
		FETCH_HEIGHT,
	)
	sequential_order := make_quad_order(false, context.temp_allocator)
	shuffled_order := make_quad_order(true, context.temp_allocator)
	if layout_key == "" || layout_key == "row-major" {
		if order_key == "" || order_key == "sequential" {
			run_fetch_layout("layout_right sequential", .Row_Major, sequential_order[:])
		}
		if order_key == "" || order_key == "shuffled" {
			run_fetch_layout("layout_right shuffled", .Row_Major, shuffled_order[:])
		}
	}
	if layout_key == "" || layout_key == "tiled4x4" {
		if order_key == "" || order_key == "sequential" {
			run_fetch_layout("tiled4x4 sequential", .Tiled_4x4, sequential_order[:])
		}
		if order_key == "" || order_key == "shuffled" {
			run_fetch_layout("tiled4x4 shuffled", .Tiled_4x4, shuffled_order[:])
		}
	}
	if layout_key == "" || layout_key == "morton" {
		if order_key == "" || order_key == "sequential" {
			run_fetch_layout("morton sequential", .Morton, sequential_order[:])
		}
		if order_key == "" || order_key == "shuffled" {
			run_fetch_layout("morton shuffled", .Morton, shuffled_order[:])
		}
	}
}

// One rasterizer stage: 2 untimed warmups, then timed repetitions with the
// depth reset outside the timed interval, mirroring the C++ time_stage.
run_raster_stage :: proc(
	label: string,
	tri: raster.Screen_Triangle,
	width, height: int,
	depth: []f32,
	kind: raster.Raster_Stage_Kind,
	clear_depth: bool,
	counters: ^raster.Raster_Stage_Counters,
	repetitions: int,
) {
	for _ in 0 ..< 2 {
		if clear_depth {
			slice.fill(depth, 0)
		}
		raster.raster_stage_render(tri, width, height, depth, kind, counters)
	}

	times := make([]f64, repetitions, context.temp_allocator)
	for i in 0 ..< repetitions {
		if clear_depth {
			slice.fill(depth, 0)
		}

		start := time.now()
		raster.raster_stage_render(tri, width, height, depth, kind, counters)
		times[i] = time.duration_milliseconds(time.since(start))
	}

	slice.sort(times)
	fmt.printf(
		"raster-stages %s: median %.3f ms / %d runs\n",
		label,
		times[len(times) / 2],
		repetitions,
	)
}

run_raster_stages :: proc(args: []string) {
	width := parse_extent(args, 2, 1920)
	height := parse_extent(args, 3, 1080)
	repetitions := max(parse_extent(args, 4, 7), 3)
	if width < 4 || height < 4 {
		bench_fail("raster-stages requires width and height >= 4")
	}

	tri, ok := raster.make_raster_stage_triangle(width, height)
	if !ok {
		bench_fail("raster-stages triangle setup failed")
	}

	counters: raster.Raster_Stage_Counters
	depth := make([]f32, width * height, context.allocator)
	defer delete(depth)
	run_raster_stage(
		"coverage+barycentric, no-op callback",
		tri,
		width,
		height,
		nil,
		.No_Op,
		false,
		&counters,
		repetitions,
	)
	run_raster_stage(
		"coverage+barycentric+mask callback",
		tri,
		width,
		height,
		nil,
		.Mask_Count,
		false,
		&counters,
		repetitions,
	)

	fmt.printf("raster-stages mask visits: %d\n", counters.mask_visits)
	slice.fill(depth, 1.0)
	run_raster_stage(
		"coverage+depth reject",
		tri,
		width,
		height,
		depth,
		.No_Op,
		false,
		&counters,
		repetitions,
	)
	run_raster_stage(
		"coverage+depth pass+no-op callback",
		tri,
		width,
		height,
		depth,
		.No_Op,
		true,
		&counters,
		repetitions,
	)

	depth_writes: u64
	for value in depth {
		if value > 0.0 {
			depth_writes += 1
		}
	}

	fmt.printf("raster-stages depth writes: %d\n", depth_writes)
	run_raster_stage(
		"coverage+depth pass+count callback",
		tri,
		width,
		height,
		depth,
		.Quad_Count,
		true,
		&counters,
		repetitions,
	)
	fmt.printf("raster-stages callback quads: %d\n", counters.quads)
}

HEAP_SCAN_REPS :: 16
HEAP_WARMUPS :: 2
HEAP_SAMPLES :: 9

Heap_Node :: struct {
	next:    ^Heap_Node,
	payload: u64,
	padding: [2]u64,
}

make_compact_heap_chain :: proc(count: int, seed: u64) -> []Heap_Node {
	nodes := make([]Heap_Node, count, context.allocator)
	for index in 0 ..< count {
		nodes[index].payload = seed + u64(index) * 0x9E3779B97F4A7C15
	}
	for index in 0 ..< count {
		nodes[index].next = &nodes[index + 1] if index + 1 < count else nil
	}
	return nodes
}

make_scattered_heap_chain :: proc(count: int, seed: u64) -> [dynamic]^Heap_Node {
	nodes := make([dynamic]^Heap_Node, 0, count, context.allocator)
	for index in 0 ..< count {
		node := new(Heap_Node, context.allocator)
		node.payload = seed + u64(index) * 0x9E3779B97F4A7C15
		append(&nodes, node)
	}
	for index in 0 ..< count {
		nodes[index].next = nodes[index + 1] if index + 1 < count else nil
	}
	return nodes
}

scan_heap_chain_compact :: proc(nodes: []Heap_Node, repetitions: int) -> u64 {
	if len(nodes) == 0 {
		return 0
	}

	checksum: u64
	for _ in 0 ..< repetitions {
		node := &nodes[0]
		for node != nil {
			checksum = checksum * 0x100000001B3 + node.payload
			node = node.next
		}
	}
	return checksum
}

scan_heap_chain_scattered :: proc(nodes: [dynamic]^Heap_Node, repetitions: int) -> u64 {
	if len(nodes) == 0 {
		return 0
	}

	checksum: u64
	for _ in 0 ..< repetitions {
		node := nodes[0]
		for node != nil {
			checksum = checksum * 0x100000001B3 + node.payload
			node = node.next
		}
	}
	return checksum
}

HEAP_CHURN_SIZES :: [5]int{32, 64, 256, 1024, 4096}
HEAP_CHURN_BLOCKS :: 2048

heap_churn_append_block :: proc(gen: rand.Generator, ballast: ^[dynamic][]u8, live_bytes: ^int) {
	sizes := HEAP_CHURN_SIZES
	block_size := sizes[rand.uint64(gen) % 5]
	block := make([]byte, block_size, context.allocator)
	slice.fill(block, byte(rand.uint64(gen) & 0xFF))
	append(ballast, block)
	live_bytes^ += block_size
}

make_heap_churn :: proc(seed: u64) -> (ballast: [dynamic][]u8, live_bytes: int) {
	state := rand.Xoshiro256_Random_State{}
	gen := rand.xoshiro256_random_generator(&state)
	rand.reset_u64(seed, gen)
	ballast = make([dynamic][]u8, 0, HEAP_CHURN_BLOCKS + HEAP_CHURN_BLOCKS / 2, context.allocator)
	for _ in 0 ..< HEAP_CHURN_BLOCKS {
		heap_churn_append_block(gen, &ballast, &live_bytes)
	}
	for index in 0 ..< len(ballast) {
		if index % 2 != 0 {
			continue
		}

		live_bytes -= len(ballast[index])
		delete(ballast[index])
		ballast[index] = nil
	}
	for _ in 0 ..< HEAP_CHURN_BLOCKS / 2 {
		heap_churn_append_block(gen, &ballast, &live_bytes)
	}
	return ballast, live_bytes
}

heap_churn_destroy :: proc(ballast: ^[dynamic][]u8) {
	for block in ballast {
		if block != nil {
			delete(block)
		}
	}
	delete(ballast^)
}

Heap_Scan_Ctx :: struct {
	compact:       []Heap_Node,
	scattered:     [dynamic]^Heap_Node,
	use_scattered: bool,
	reps:          int,
}

heap_scan_user :: proc(user: rawptr) -> u64 {
	ctx := (^Heap_Scan_Ctx)(user)
	if ctx.use_scattered {
		return scan_heap_chain_scattered(ctx.scattered, ctx.reps)
	}
	return scan_heap_chain_compact(ctx.compact, ctx.reps)
}

median_timing_9 :: proc(sample: proc(user: rawptr) -> u64, user: rawptr) {
	for _ in 0 ..< HEAP_WARMUPS {
		_ = sample(user)
	}

	times: [HEAP_SAMPLES]u64
	checksum: u64
	for index in 0 ..< HEAP_SAMPLES {
		start := time.now()
		checksum ~= sample(user)
		times[index] = u64(time.since(start))
	}

	slice.sort(times[:])
	median := times[HEAP_SAMPLES / 2]
	deviations: [HEAP_SAMPLES]u64
	for index in 0 ..< HEAP_SAMPLES {
		deviations[index] =
			times[index] - median if times[index] > median else median - times[index]
	}

	slice.sort(deviations[:])
	mad := deviations[HEAP_SAMPLES / 2]
	fmt.printf(
		"median %.3f ms, MAD %.3f ms (%d runs), checksum=%d\n",
		f64(median) / 1e6,
		f64(mad) / 1e6,
		HEAP_SAMPLES,
		checksum,
	)
}

report_heap_paired :: proc(label: string, times_in: [HEAP_SAMPLES]u64) -> u64 {
	times := times_in
	slice.sort(times[:])
	median := times[HEAP_SAMPLES / 2]
	deviations: [HEAP_SAMPLES]u64
	for index in 0 ..< HEAP_SAMPLES {
		deviations[index] =
			times[index] - median if times[index] > median else median - times[index]
	}

	slice.sort(deviations[:])
	mad := deviations[HEAP_SAMPLES / 2]
	fmt.printf(
		"%s: median %.3f ms, MAD %.3f ms (%d alternating pairs)\n",
		label,
		f64(median) / 1e6,
		f64(mad) / 1e6,
		HEAP_SAMPLES,
	)
	return median
}

Aging_Renderer :: struct {
	fb:       memory.Framebuffer,
	renderer: render.Tile_Renderer,
}

aging_renderer_init :: proc(aging: ^Aging_Renderer, width, height: int) -> bool {
	fb, fb_err := memory.framebuffer_init(width, height)
	if fb_err != .None {
		return false
	}

	aging.fb = fb
	if !render.tile_renderer_init(&aging.renderer, 4) {
		memory.framebuffer_destroy(&aging.fb)
		return false
	}

	aging.renderer.state.use_hierarchical_z = bench_hierarchical_z_enabled()
	aging.renderer.state.use_deferred_shading = bench_deferred_enabled()
	return true
}

aging_renderer_destroy :: proc(aging: ^Aging_Renderer) {
	render.tile_renderer_destroy(&aging.renderer)
	memory.framebuffer_destroy(&aging.fb)
}

aging_render :: proc(
	aging: ^Aging_Renderer,
	mesh: ^assets.Mesh,
	textures: ^render.Pbr_Scene_Textures,
	camera: render.FREE_LOOK_CAMERA,
) -> bool {
	return render.render_scene_tiled(
		&aging.fb,
		mesh,
		textures,
		{},
		camera,
		&aging.renderer.state,
		true,
		.Diffuse,
	)
}

parse_heap_extent :: proc(args: []string, index: int, fallback: int) -> int {
	if index >= len(args) {
		return fallback
	}

	value: u64
	for byte in args[index] {
		if byte < '0' || byte > '9' {
			bench_fail("heap-aging arguments must be positive integers")
		}

		digit := u64(byte - '0')
		if value > (18446744073709551615 - digit) / 10 {
			bench_fail("heap-aging integer argument overflows size_t")
		}
		value = value * 10 + digit
	}
	if value == 0 {
		bench_fail("heap-aging arguments must be positive integers")
	}
	return int(value)
}

run_heap_aging :: proc(args: []string) {
	pixels := make([]u32, 16 * 16, context.temp_allocator)
	for y in 0 ..< 16 {
		for x in 0 ..< 16 {
			pixels[y * 16 + x] = 0xFFE08030 if (x + y) & 1 == 0 else 0xFF3050C0
		}
	}

	texture, tex_err := memory.texture_init(16, 16, pixels, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		bench_fail("heap-aging texture build failed")
	}

	defer memory.texture_destroy(&texture)
	width := parse_heap_extent(args, 2, 640)
	height := parse_heap_extent(args, 3, 480)
	chain_nodes := parse_heap_extent(args, 4, 65536)
	churn_seed := parse_heap_extent(args, 5, 681681)
	if width > 4096 || height > 4096 || chain_nodes > 1000000 {
		bench_fail("heap-aging limits: width/height <= 4096, chain_nodes <= 1000000")
	}

	fmt.printf(
		"heap-aging: nodes=%d (32 B), churn seed=%d, scan repetitions=%d, warmups=%d, samples=%d (diagnostic; no thresholds)\n",
		chain_nodes,
		churn_seed,
		HEAP_SCAN_REPS,
		HEAP_WARMUPS,
		HEAP_SAMPLES,
	)

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	if mesh_err != .None {
		bench_fail("could not load bundled clipping sphere OBJ")
	}

	defer assets.mesh_destroy(&mesh)
	camera := render.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	textures := render.Pbr_Scene_Textures {
		base = &texture,
	}

	compact := make_compact_heap_chain(chain_nodes, 0x434F4D50414354)
	defer delete(compact)
	compact_ctx := Heap_Scan_Ctx {
		compact = compact,
		reps    = HEAP_SCAN_REPS,
	}

	compact_checksum := scan_heap_chain_compact(compact, HEAP_SCAN_REPS)
	fmt.println("contiguous chain before churn:")
	median_timing_9(heap_scan_user, &compact_ctx)

	fixture_before: Aging_Renderer
	if !aging_renderer_init(&fixture_before, width, height) {
		bench_fail("heap-aging renderer baseline failed")
	}

	defer aging_renderer_destroy(&fixture_before)
	if !aging_render(&fixture_before, &mesh, &textures, camera) {
		bench_fail("heap-aging renderer baseline failed")
	}

	expected_color := make([]u32, len(fixture_before.fb.color))
	copy(expected_color, fixture_before.fb.color)
	defer delete(expected_color)
	expected_depth := make([]f32, len(fixture_before.fb.depth))
	copy(expected_depth, fixture_before.fb.depth)
	defer delete(expected_depth)

	ballast, live_bytes := make_heap_churn(u64(churn_seed))
	defer heap_churn_destroy(&ballast)

	fixture_after: Aging_Renderer
	if !aging_renderer_init(&fixture_after, width, height) {
		bench_fail("heap-aging renderer baseline failed")
	}

	defer aging_renderer_destroy(&fixture_after)
	for _ in 0 ..< HEAP_WARMUPS {
		if !aging_render(&fixture_before, &mesh, &textures, camera) ||
		   !aging_render(&fixture_after, &mesh, &textures, camera) {
			bench_fail("paired renderer warmup failed")
		}
	}

	before_times: [HEAP_SAMPLES]u64
	after_times: [HEAP_SAMPLES]u64
	for sample in 0 ..< HEAP_SAMPLES {
		if sample & 1 == 0 {
			start := time.now()
			if !aging_render(&fixture_before, &mesh, &textures, camera) {
				bench_fail("paired heap-aging render failed")
			}

			before_times[sample] = u64(time.since(start))
			start = time.now()
			if !aging_render(&fixture_after, &mesh, &textures, camera) {
				bench_fail("paired heap-aging render failed")
			}
			after_times[sample] = u64(time.since(start))
		} else {
			start := time.now()
			if !aging_render(&fixture_after, &mesh, &textures, camera) {
				bench_fail("paired heap-aging render failed")
			}

			after_times[sample] = u64(time.since(start))
			start = time.now()
			if !aging_render(&fixture_before, &mesh, &textures, camera) {
				bench_fail("paired heap-aging render failed")
			}
			before_times[sample] = u64(time.since(start))
		}
		if !slice.equal(fixture_before.fb.color, expected_color) ||
		   !slice.equal(fixture_before.fb.depth, expected_depth) ||
		   !slice.equal(fixture_after.fb.color, expected_color) ||
		   !slice.equal(fixture_after.fb.depth, expected_depth) {
			bench_fail("heap-aging render output changed")
		}
	}

	before_ns := report_heap_paired("renderer fixture allocated before churn", before_times)
	after_ns := report_heap_paired("renderer fixture allocated after churn", after_times)
	fmt.printf(
		"post-churn/pre-churn fixture ratio: %.3f (paired diagnostic only)\n",
		f64(after_ns) / f64(before_ns),
	)

	fmt.println("same contiguous chain after churn:")
	median_timing_9(heap_scan_user, &compact_ctx)

	post_churn_checksum := scan_heap_chain_compact(compact, HEAP_SCAN_REPS)
	fmt.println("retained compact chain after mixed-size churn:")
	median_timing_9(heap_scan_user, &compact_ctx)
	if post_churn_checksum != compact_checksum {
		bench_fail("compact chain checksum changed across scan phases")
	}

	scattered := make_scattered_heap_chain(chain_nodes, 0x414745442D434841)
	defer {
		for node in scattered {
			free(node)
		}
		delete(scattered)
	}
	scattered_ctx := Heap_Scan_Ctx {
		scattered     = scattered,
		use_scattered = true,
		reps          = HEAP_SCAN_REPS,
	}
	fmt.println("post-churn per-node chain (placement control):")
	median_timing_9(heap_scan_user, &scattered_ctx)
	if !aging_render(&fixture_after, &mesh, &textures, camera) {
		bench_fail("post-churn warmed render failed")
	}
	fmt.printf(
		"churn blocks live=%d, bytes=%d; allocation invariant is checked by the dedicated Catch2 test\n",
		len(ballast),
		live_bytes,
	)
}

run_gltf :: proc(args: []string) {
	if len(args) < 3 {
		bench_fail("gltf path required")
	}

	path := args[2]
	submeshes, load_err := assets.load_gltf(path)
	if load_err != .None {
		bench_fail(fmt.tprintf("gltf load failed: %v", load_err))
	}

	defer assets.gltf_submeshes_destroy(&submeshes)
	total_vertices := 0
	total_triangles := 0
	for i in 0 ..< len(submeshes) {
		total_vertices += len(submeshes[i].mesh.positions)
		total_triangles += len(submeshes[i].mesh.indices) / 3
	}

	first_material := submeshes[0].material
	fmt.printf(
		"gltf %s: %d vertices, %d triangles, %d submeshes, base=(%.3f %.3f %.3f) metallic=%.3f roughness=%.3f textured=%s\n",
		path,
		total_vertices,
		total_triangles,
		len(submeshes),
		first_material.factors.base_color.x,
		first_material.factors.base_color.y,
		first_material.factors.base_color.z,
		first_material.factors.metallic,
		first_material.factors.perceptual_roughness,
		"yes" if first_material.has_base_color_texture else "no",
	)

	mins := submeshes[0].mesh.positions[0]
	maxs := mins
	for i in 0 ..< len(submeshes) {
		for position in submeshes[i].mesh.positions {
			mins.x = min(mins.x, position.x)
			mins.y = min(mins.y, position.y)
			mins.z = min(mins.z, position.z)
			maxs.x = max(maxs.x, position.x)
			maxs.y = max(maxs.y, position.y)
			maxs.z = max(maxs.z, position.z)
		}
	}

	center := (mins + maxs) * 0.5
	tan_half_y := f32(math.tan(render.SCENE_FOV_Y / 2))
	tan_half_x := tan_half_y * (f32(640) / f32(480))
	xs := [2]f32{mins.x, maxs.x}
	ys := [2]f32{mins.y, maxs.y}
	zs := [2]f32{mins.z, maxs.z}
	dist: f32 = 0.01
	for corner_x in xs {
		for corner_y in ys {
			for corner_z in zs {
				dx := abs(corner_x - center.x)
				dy := abs(corner_y - center.y)
				dz := corner_z - center.z
				need := max(dz + dx / (0.85 * tan_half_x), dz + dy / (0.85 * tan_half_y))
				dist = max(dist, need)
			}
		}
	}
	camera := render.FREE_LOOK_CAMERA {
		position = {center.x, center.y, center.z + dist},
	}

	fb, fb_err := memory.framebuffer_init(640, 480)
	if fb_err != .None {
		bench_fail("gltf framebuffer build failed")
	}

	defer memory.framebuffer_destroy(&fb)
	renderer: render.Tile_Renderer
	if !render.tile_renderer_init(&renderer, 4) {
		bench_fail("gltf render failed")
	}

	defer render.tile_renderer_destroy(&renderer)
	renderer.state.use_hierarchical_z = bench_hierarchical_z_enabled()
	renderer.state.use_deferred_shading = bench_deferred_enabled()
	if !render.render_shadow_map_tiled_multi(
		&renderer.state,
		render.scene_light_view_projection(),
		&submeshes,
	) {
		bench_fail("gltf render failed")
	}

	white_tex, tex_err := memory.texture_init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		bench_fail("gltf texture build failed")
	}

	white := white_tex
	defer memory.texture_destroy(&white)

	render_all := proc(
		fb: ^memory.Framebuffer,
		submeshes: ^[dynamic]assets.Gltf_Submesh,
		white: ^memory.Texture2D,
		camera: render.FREE_LOOK_CAMERA,
		renderer: ^render.Tile_Renderer,
	) -> bool {
		for i in 0 ..< len(submeshes^) {
			sub := &submeshes^[i]
			textures := render.Pbr_Scene_Textures{}
			if sub.material.has_base_color_texture {
				textures.base = &sub.material.base_color_texture
			} else {
				textures.base = white
			}
			if !render.render_scene_tiled(
				fb,
				&sub.mesh,
				&textures,
				{},
				camera,
				&renderer.state,
				true,
				.Diffuse,
				nil,
				nil,
				{},
				i == 0,
				true,
			) {
				return false
			}
		}
		return true
	}
	for _ in 0 ..< 2 {
		if !render_all(&fb, &submeshes, &white, camera, &renderer) {
			bench_fail("gltf render failed")
		}
	}

	start := time.now()
	if !render_all(&fb, &submeshes, &white, camera, &renderer) {
		bench_fail("gltf render failed")
	}
	fmt.printf(
		"gltf render: %.3f ms/frame, checksum=%016x\n",
		time.duration_milliseconds(time.since(start)),
		checksum_framebuffer(fb.color),
	)
}

main :: proc() {
	args := os.args
	if len(args) < 2 {
		run_fetch(args[1:])
		return
	}
	switch args[1] {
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

run_pbr_profile :: proc(args: []string) {
	width := parse_extent(args, 2, 640)
	height := parse_extent(args, 3, 480)
	repetitions := max(parse_extent(args, 4, 11), 3)
	key := "all" if len(args) <= 5 else args[5]
	workers := 0 if len(args) <= 6 else parse_extent(args, 6, 0)
	wait_for_profiler := len(args) > 7 && args[7] == "wait"
	valid_key := false
	for candidate in VARIANT_KEYS {
		if key == candidate {
			valid_key = true
			break
		}
	}
	if !valid_key {
		fmt.eprintf(
			"pbr-profile variant must be all, direct, mr, normal, diffuse-ibl, specular-ibl, full, diffuse, or diffuse-srgb\n",
		)
		os.exit(1)
	}

	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	if mesh_err != .None {
		fmt.eprintln("could not load bundled clipping sphere OBJ")
		os.exit(1)
	}

	defer assets.mesh_destroy(&mesh)
	loaded, load_err := assets.load_pbr_material("assets/materials/pbr_demo.rmat")
	if load_err != .None {
		fmt.eprintln("could not load bundled PBR demo material")
		os.exit(1)
	}

	defer assets.loaded_pbr_material_destroy(&loaded)
	if !loaded.has_base_color_texture {
		fmt.eprintln("pbr-profile requires a base-color texture")
		os.exit(1)
	}

	// Encoded base: mip-0 texels of the sRGB base rearranged to row-major,
	// re-encoded as byte-domain (mirrors the bench's encoded_base image).
	base_level := loaded.base_color_texture.levels[0]
	pixels := make([]u32, base_level.width * base_level.height, context.temp_allocator)
	for row in 0 ..< base_level.height {
		for col in 0 ..< base_level.width {
			pixels[row * base_level.width + col] =
				base_level.texels[memory.layout_index(.Tiled_4x4, base_level.width, base_level.height, row, col)]
		}
	}

	encoded_base, encoded_err := memory.texture_init(
		base_level.width,
		base_level.height,
		pixels,
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	if encoded_err != .None {
		fmt.eprintln("could not re-encode base texture")
		os.exit(1)
	}

	defer memory.texture_destroy(&encoded_base)
	_, no_shadow := os.lookup_env_alloc("RASTER_NO_SHADOW", context.temp_allocator)
	shadows_enabled := !no_shadow
	dump_directory := os.get_env_alloc("RASTER_PBR_DUMP_DIR", context.temp_allocator)
	dump_frames := len(dump_directory) != 0
	if dump_frames {
		if err := os.make_directory_all(dump_directory); err != nil {
			fmt.eprintf("pbr-profile: could not create dump directory '{}'\n", dump_directory)
		}
	}

	camera := render.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}

	fb, fb_err := memory.framebuffer_init_ex(width, height, bench_hdr_enabled())
	if fb_err != .None {
		fmt.eprintln("could not allocate framebuffer")
		os.exit(1)
	}

	defer memory.framebuffer_destroy(&fb)
	execution := "serial" if workers == 0 else fmt.tprintf("tiled/%d workers", workers)
	fmt.printf(
		"pbr-profile: %d triangles at %dx%d, 2 warmups + %d measured, %s; variants isolate optional PBR maps and include diffuse controls\n",
		len(mesh.indices) / 3,
		width,
		height,
		repetitions,
		execution,
	)

	renderer: render.Tile_Renderer
	renderer_active := false
	if workers > 0 {
		if !render.tile_renderer_init(&renderer, workers) {
			fmt.eprintln("could not start tile renderer")
			os.exit(1)
		}

		renderer.state.use_hierarchical_z = bench_hierarchical_z_enabled()
		renderer.state.use_deferred_shading = bench_deferred_enabled()
		renderer_active = true
	}
	defer if renderer_active {
		render.tile_renderer_destroy(&renderer)
	}
	if renderer_active {
		// Warm the shared pool once up front so early variants don't
		// absorb thread ramp-up.
		for variant in VARIANTS {
			if !matches_variant(key, variant) {
				continue
			}

			textures, material := variant_textures(&loaded, &encoded_base, variant)
			task := Render_Task {
				fb              = &fb,
				mesh            = &mesh,
				textures        = &textures,
				material        = material,
				camera          = camera,
				renderer        = &renderer,
				shadows_enabled = shadows_enabled,
				workers         = workers,
				shading         = variant.shading,
			}
			for _ in 0 ..< 5 {
				if !render_task_once(&task) {
					fmt.eprintln("PBR tiled warmup render failed")
					os.exit(1)
				}
			}
			break
		}
	}

	shadow := render.shadow_map_init()
	defer render.shadow_map_destroy(&shadow)
	prepared: [dynamic]render.Prepared_Triangle
	defer delete(prepared)
	for variant in VARIANTS {
		if !matches_variant(key, variant) {
			continue
		}

		textures, material := variant_textures(&loaded, &encoded_base, variant)
		task := Render_Task {
			fb              = &fb,
			mesh            = &mesh,
			textures        = &textures,
			material        = material,
			camera          = camera,
			shadow          = &shadow,
			prepared        = &prepared,
			renderer        = &renderer,
			shadows_enabled = shadows_enabled,
			workers         = workers,
			shading         = variant.shading,
		}
		if wait_for_profiler {
			for _ in 0 ..< 2 {
				if !render_task_once(&task) {
					fmt.eprintln("PBR profiler warmup render failed")
					os.exit(1)
				}
			}

			fmt.eprintf(
				"pbr-profile ready: variant=%s (attach perf to this process, then send newline)\n",
				key,
			)
			pause: [1]u8
			_, _ = os.read(os.stdin, pause[:])
		} else {
			for _ in 0 ..< 2 {
				if !render_task_once(&task) {
					fmt.eprintln("PBR warmup render failed")
					os.exit(1)
				}
			}
		}

		times := make([]f64, repetitions, context.temp_allocator)
		for i in 0 ..< repetitions {
			start := time.now()
			if !render_task_once(&task) {
				fmt.eprintln("PBR stage render failed")
				os.exit(1)
			}
			times[i] = time.duration_milliseconds(time.since(start))
		}

		slice.sort(times)
		memory.present_tonemap(&fb)
		checksum := checksum_framebuffer(fb.color)
		fmt.printf(
			"pbr-profile %s: median %.3f ms/frame, checksum=%016x\n",
			variant.name,
			times[len(times) / 2],
			checksum,
		)
		if dump_frames {
			path, join_err := filepath.join(
				{dump_directory, fmt.tprintf("pbr-%s-%dx%d.tga", variant.slug, width, height)},
				context.temp_allocator,
			)
			if join_err != nil {
				fmt.eprintf("pbr-profile: failed to join dump path\n")
				continue
			}

			frame := assets.Tga_Image {
				width  = width,
				height = height,
				pixels = fb.color,
			}
			if err := assets.write_tga(path, frame); err != .None {
				fmt.eprintf("pbr-profile: failed to dump '{}'\n", path)
			} else {
				fmt.eprintf("pbr-profile: dumped '{}'\n", path)
			}
		}
	}
}
