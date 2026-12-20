package bench

import "core:fmt"
import "core:math"
import "core:slice"
import "core:time"
import "src:assets"
import "src:memory"
import "src:render"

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
