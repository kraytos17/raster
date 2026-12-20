package bench

import "core:fmt"
import "core:slice"
import "core:time"
import "src:assets"
import "src:memory"
import tex "src:memory/texture"
import "src:raster"
import "src:render"
import "src:render/camera"
import "src:render/floor"

run_shade_only :: proc(args: []string) {
	columns := parse_extent(args, 2, 224)
	width := parse_extent(args, 3, 640)
	height := parse_extent(args, 4, 480)
	repetitions := max(parse_extent(args, 5, 11), 3)
	checker := make_checker_4k(context.temp_allocator)
	texture, tex_err := tex.init(4096, 4096, checker, .Tiled_4x4, .Encoded_Bytes)
	if tex_err != .None {
		bench_fail("shade-only texture build failed")
	}

	defer tex.destroy(&texture)
	mesh := assets.make_grid_mesh(columns, columns, 30, -0.5, -90, 8)
	defer assets.mesh_destroy(&mesh)
	camera := camera.FREE_LOOK_CAMERA {
		position = {0, 6, 6},
		yaw      = 0,
		pitch    = -0.19,
	}

	fb, fb_err := memory.framebuffer_init(width, height)
	if fb_err != .None {
		bench_fail("shade-only framebuffer build failed")
	}

	defer memory.framebuffer_destroy(&fb)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)

	render_once :: proc(
		fb: ^memory.Framebuffer,
		mesh: ^assets.Mesh,
		texture: ^tex.Texture2D,
		cam: camera.FREE_LOOK_CAMERA,
		shadow: ^floor.Shadow_Map,
		prepared: ^[dynamic]floor.Prepared_Triangle,
	) -> bool {
		return render.scene_diffuse(fb, mesh, texture, cam, shadow, prepared, true)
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
