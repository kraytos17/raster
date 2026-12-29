package main

import "core:fmt"
import "core:math"
import "src:camera"
import "src:framebuffer"
import meshes "src:mesh"
import "src:shade"
import shadows "src:shadow"
import tex "src:texture"
import "src:tiled"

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
	layout: tex.Layout,
	checker: []u32,
	mesh: ^meshes.Mesh,
	width, height: int,
) -> f64 {
	texture, tex_err := tex.init(4096, 4096, checker, layout, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("scene texture build failed")
	}

	defer tex.destroy(&texture)
	cam := camera.Camera {
		position = {0, 0, 3},
	}

	fb, fb_err := framebuffer.init(width, height)
	if fb_err != .None {
		bench_fail("scene framebuffer build failed")
	}

	defer framebuffer.destroy(&fb)
	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)

	task := Diffuse_Task {
		fb       = &fb,
		mesh     = mesh,
		texture  = &texture,
		camera   = cam,
		shadow   = &shadow,
		prepared = &prepared,
	}

	times: [3]f64
	median, ok := sample_ms(Diffuse_Task, 1, times[:], &task, diffuse_task_once)
	if !ok {
		bench_fail("scene benchmark render failed")
	}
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
	check_layout_key(filter)
	mesh := load_sphere()

	defer meshes.destroy(&mesh)
	checker := make_checker_4k(context.temp_allocator)
	times := [tex.Layout]f64 {
		.Row_Major = -1,
		.Tiled_4x4 = -1,
		.Morton    = -1,
	}
	for layout in tex.Layout {
		key := LAYOUT_KEYS[layout]
		if filter != "" && filter != key {
			continue
		}

		label := fmt.tprintf("%s scene", key)
		if layout == .Morton {
			label = "Morton scene"
		}
		times[layout] = run_scene_layout(label, layout, checker, &mesh, 640, 480)
	}
	if filter == "" {
		fmt.printf(
			"scene relative to row-major: tiled %.2f x, Morton %.2f x\n",
			times[.Row_Major] / times[.Tiled_4x4],
			times[.Row_Major] / times[.Morton],
		)
	}
}

run_thread_scaling :: proc(
	label: string,
	mesh: ^meshes.Mesh,
	texture: ^tex.Texture,
	cam: camera.Camera,
	width, height, warmups, measured: int,
) {
	// The baseline pays for its shadow map and triangle buffer every frame.
	serial_render :: proc(task: ^Diffuse_Task) -> bool {
		shadow := shadows.init()
		defer shadows.destroy(&shadow)
		prepared: [dynamic]shade.Prepared_Triangle
		defer delete(prepared)
		defer task.shadow, task.prepared = nil, nil
		task.shadow, task.prepared = &shadow, &prepared
		return diffuse_task_once(task)
	}

	fb, fb_err := framebuffer.init(width, height)
	if fb_err != .None {
		bench_fail("thread scaling framebuffer build failed")
	}

	defer framebuffer.destroy(&fb)
	baseline := Diffuse_Task {
		fb      = &fb,
		mesh    = mesh,
		texture = texture,
		camera  = cam,
	}

	times := make([]f64, measured, context.temp_allocator)
	serial_median, serial_ok := sample_ms(Diffuse_Task, warmups, times, &baseline, serial_render)
	if !serial_ok {
		bench_fail("serial render failed")
	}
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
		renderer: tiled.Renderer
		if !bench_renderer_init(&renderer, concurrency) {
			bench_fail("threaded render failed")
		}

		defer tiled.renderer_destroy(&renderer)
		tiled_fb, tiled_err := framebuffer.init(width, height)
		if tiled_err != .None {
			bench_fail("threaded render failed")
		}

		defer framebuffer.destroy(&tiled_fb)
		textures := tiled.Pbr_Scene_Textures {
			slots = #partial{.Base_Color = texture},
		}

		task := Render_Task {
			fb              = &tiled_fb,
			mesh            = mesh,
			textures        = &textures,
			camera          = cam,
			renderer        = &renderer,
			shadows_enabled = true,
			workers         = concurrency,
			shading         = .Diffuse,
		}

		tiled_times := make([]f64, measured, context.temp_allocator)
		threaded_median, ok := sample_ms(
			Render_Task,
			warmups,
			tiled_times,
			&task,
			render_task_once,
		)
		if !ok {
			bench_fail("threaded render failed")
		}
		fmt.printf(
			"tile concurrency %d: median %.3f ms/frame, %.2fx serial (%d runs)\n",
			concurrency,
			threaded_median,
			serial_median / threaded_median,
			measured,
		)
	}
}

run_scene_threads :: proc(args: []string) {
	_ = args
	mesh := load_sphere()
	defer meshes.destroy(&mesh)

	checker := make_checker_4k(context.temp_allocator)
	texture, tex_err := tex.init(4096, 4096, checker, .Tiled_4x4, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("scene-threads texture build failed")
	}

	defer tex.destroy(&texture)
	cam := camera.Camera {
		position = {0, 0, 3},
	}
	run_thread_scaling("tiled-layout baseline", &mesh, &texture, cam, 640, 480, 2, 7)
}

CULL_WARMUP_DEFAULT :: 1

CULL_MEASURED :: 5

run_scene_cull_config :: proc(
	label: string,
	mesh: ^meshes.Mesh,
	texture: ^tex.Texture,
	cam: camera.Camera,
	chunks: []meshes.Chunk,
	threads: int,
	width, height, warmups: int,
	diagnostics: ^shade.Stats,
) -> f64 {
	fb, fb_err := framebuffer.init(width, height)
	if fb_err != .None {
		bench_fail("scene-cull framebuffer build failed")
	}

	defer framebuffer.destroy(&fb)
	times: [CULL_MEASURED]f64
	median: f64
	ok: bool
	if threads == 0 {
		shadow := shadows.init()
		defer shadows.destroy(&shadow)
		prepared: [dynamic]shade.Prepared_Triangle
		defer delete(prepared)
		task := Diffuse_Task {
			fb          = &fb,
			mesh        = mesh,
			texture     = texture,
			camera      = cam,
			shadow      = &shadow,
			prepared    = &prepared,
			diagnostics = diagnostics,
			chunks      = chunks,
		}
		median, ok = sample_ms(Diffuse_Task, warmups, times[:], &task, diffuse_task_once)
	} else {
		renderer: tiled.Renderer
		if !bench_renderer_init(&renderer, threads) {
			bench_fail("scene-cull render failed")
		}

		defer tiled.renderer_destroy(&renderer)
		textures := tiled.Pbr_Scene_Textures {
			slots = #partial{.Base_Color = texture},
		}
		task := Render_Task {
			fb              = &fb,
			mesh            = mesh,
			textures        = &textures,
			camera          = cam,
			renderer        = &renderer,
			shadows_enabled = true,
			workers         = threads,
			shading         = .Diffuse,
			diagnostics     = diagnostics,
			chunks          = chunks,
		}
		median, ok = sample_ms(Render_Task, warmups, times[:], &task, render_task_once)
	}
	if !ok {
		bench_fail("scene-cull render failed")
	}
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
	columns := parse_extent(args, 0, 500)
	width := parse_extent(args, 1, 1920)
	height := parse_extent(args, 2, 1080)
	triangles_per_chunk := parse_extent(args, 3, 128)
	only := "" if len(args) <= 4 else args[4]
	switch only {
	case "", "clear-only", "facing", "facing-chunked", "behind", "behind-chunked":
	case:
		bench_usage_error(fmt.tprintf("unknown scene-cull configuration '%s'", only))
	}

	threads := parse_extent(args, 5, 0, 0)
	warmups := parse_extent(args, 6, 1)
	checker := make_checker_4k(context.temp_allocator)
	texture, tex_err := tex.init(4096, 4096, checker, .Tiled_4x4, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("scene-cull texture build failed")
	}

	defer tex.destroy(&texture)
	mesh := meshes.make_grid_tiled(columns, columns, 30, -0.5, -90, 8, 8)
	defer meshes.destroy(&mesh)
	chunks := meshes.make_chunks(&mesh, triangles_per_chunk)
	defer delete(chunks)

	triangle_count := len(mesh.indices) / 3
	fmt.printf(
		"scene-cull: %d triangles in %d chunks at %dx%d\n",
		triangle_count,
		len(chunks),
		width,
		height,
	)

	facing_camera := camera.Camera {
		position = {0, 6, 6},
		yaw      = 0,
		pitch    = -0.19,
	}
	behind_camera := camera.Camera {
		position = {0, 6, 6},
		yaw      = math.PI,
		pitch    = -0.19,
	}

	empty_mesh := meshes.Mesh{}
	defer meshes.destroy(&empty_mesh)

	run_config :: proc(
		label: string,
		mesh: ^meshes.Mesh,
		chunks: []meshes.Chunk,
		cam: camera.Camera,
		threads, width, height, warmups: int,
		texture: ^tex.Texture,
	) -> f64 {
		diagnostics: shade.Stats
		return run_scene_cull_config(
			label,
			mesh,
			texture,
			cam,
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
	columns := parse_extent(args, 0, 224)
	width := parse_extent(args, 1, 1920)
	height := parse_extent(args, 2, 1080)

	mesh := meshes.make_grid(columns, columns, 30, -0.5, -90, 8)
	defer meshes.destroy(&mesh)

	checker := make_checker_4k(context.temp_allocator)
	texture, tex_err := tex.init(4096, 4096, checker, .Tiled_4x4, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("scene-stress texture build failed")
	}

	defer tex.destroy(&texture)
	cam := camera.Camera {
		position = {0, 6, 6},
		yaw      = 0,
		pitch    = -0.19,
	}
	run_thread_scaling("grid stress", &mesh, &texture, cam, width, height, 1, 3)
}
