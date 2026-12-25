package bench

import "core:fmt"
import "core:math/rand"
import "core:slice"
import "core:time"
import "src:assets"
import "src:memory"
import tex "src:memory/texture"
import "src:render/camera"
import "src:render/tiled"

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
	renderer: tiled.Tile_Renderer,
}

aging_renderer_init :: proc(aging: ^Aging_Renderer, width, height: int) -> bool {
	fb, fb_err := memory.framebuffer_init(width, height)
	if fb_err != .None {
		return false
	}

	aging.fb = fb
	if !tiled.tile_renderer_init(&aging.renderer, 4) {
		memory.framebuffer_destroy(&aging.fb)
		return false
	}

	aging.renderer.state.use_hierarchical_z = bench_hierarchical_z_enabled()
	aging.renderer.state.use_deferred_shading = bench_deferred_enabled()
	return true
}

aging_renderer_destroy :: proc(aging: ^Aging_Renderer) {
	tiled.tile_renderer_destroy(&aging.renderer)
	memory.framebuffer_destroy(&aging.fb)
}

aging_render :: proc(
	aging: ^Aging_Renderer,
	mesh: ^assets.Mesh,
	textures: ^tiled.Pbr_Scene_Textures,
	cam: camera.FREE_LOOK_CAMERA,
) -> bool {
	return tiled.scene_tiled(
		&aging.fb,
		mesh,
		textures,
		{},
		cam,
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

	texture, tex_err := tex.init(16, 16, pixels, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		bench_fail("heap-aging texture build failed")
	}

	defer tex.destroy(&texture)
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
	camera := camera.FREE_LOOK_CAMERA {
		position = {0.1, -0.2, 3.5},
		yaw      = 0.07,
		pitch    = 0.03,
	}
	textures := tiled.Pbr_Scene_Textures {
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
