package raster

import "core:math"
import "core:math/rand"
import "core:slice"
import "core:testing"

// Per-pixel hit counter.
@(private = "file")
Coverage :: struct {
	width, height: int,
	hits:          []u32,
	bary_ok:       bool,
	covered:       int,
}

@(private = "file")
coverage_make :: proc(width, height: int) -> Coverage {
	return Coverage {
		width = width,
		height = height,
		hits = make([]u32, width * height),
		bary_ok = true,
	}
}

@(private = "file")
coverage_destroy :: proc(c: ^Coverage) {
	delete(c.hits)
}

@(private = "file")
coverage_record :: proc(user: ^Coverage, x, y: int, bary: Pixel_Barycentrics) {
	c := user
	idx := y * c.width + x
	if c.hits[idx] == 0 {
		c.covered += 1
	}

	c.hits[idx] += 1
	sum := bary.l0 + bary.l1 + bary.l2
	if !(abs(sum - 1) <= 1e-5) ||
	   math.is_nan(bary.a0) ||
	   math.is_nan(bary.a1) ||
	   math.is_nan(bary.a2) {
		c.bary_ok = false
	}
}

@(test)
test_hundred_edge_sharing_triangles_are_watertight :: proc(t: ^testing.T) {
	SIZE :: 512
	COLUMNS :: 10
	ROWS :: 5

	// Shared grid lines are computed once so neighbours reuse identical
	// rounded 28.4 vertices on their common edges.
	grid_x: [COLUMNS + 1]f32
	grid_y: [ROWS + 1]f32
	for column in 0 ..= COLUMNS {
		grid_x[column] = f32(column * SIZE) / f32(COLUMNS)
	}
	for row in 0 ..= ROWS {
		grid_y[row] = f32(row * SIZE) / f32(ROWS)
	}

	c := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&c)

	for row in 0 ..< ROWS {
		for column in 0 ..< COLUMNS {
			top_left := Screen_Point{grid_x[column], grid_y[row]}
			top_right := Screen_Point{grid_x[column + 1], grid_y[row]}
			bottom_right := Screen_Point{grid_x[column + 1], grid_y[row + 1]}
			bottom_left := Screen_Point{grid_x[column], grid_y[row + 1]}

			upper, upper_err := make_screen_triangle(top_left, bottom_right, top_right)
			lower, lower_err := make_screen_triangle(top_left, bottom_left, bottom_right)
			testing.expect_value(t, upper_err, Setup_Error.None)
			testing.expect_value(t, lower_err, Setup_Error.None)

			rasterize_triangle(Coverage, upper, SIZE, SIZE, nil, &c, coverage_record)
			rasterize_triangle(Coverage, lower, SIZE, SIZE, nil, &c, coverage_record)
		}
	}

	testing.expect(t, c.bary_ok, "barycentrics valid")
	testing.expect_value(t, c.covered, SIZE * SIZE)
	mismatched := 0
	for hits in c.hits {
		if hits != 1 {
			mismatched += 1
		}
	}
	testing.expect_value(t, mismatched, 0)
}

@(test)
test_vertical_seam_center_column_drawn_once :: proc(t: ^testing.T) {
	// Shared vertical edge at x = 0.5 passes through the centers of pixel
	// column 0. The left triangle traverses it as a left edge, so the
	// top-left rule gives the seam column to it alone.
	SIZE :: 8
	c := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&c)

	left, left_err := make_screen_triangle({0, 0}, {0.5, 4}, {0.5, 0})
	right, right_err := make_screen_triangle({0.5, 0}, {0.5, 4}, {4, 2})
	testing.expect_value(t, left_err, Setup_Error.None)
	testing.expect_value(t, right_err, Setup_Error.None)

	rasterize_triangle(Coverage, left, SIZE, SIZE, nil, &c, coverage_record)

	right_sink := Coverage {
		width   = SIZE,
		height  = SIZE,
		hits    = make([]u32, SIZE * SIZE),
		bary_ok = true,
	}
	defer delete(right_sink.hits)
	rasterize_triangle(Coverage, right, SIZE, SIZE, nil, &right_sink, coverage_record)

	// Seam column rows 0..3: left covers it, right must not.
	for y in 0 ..< 4 {
		testing.expect_value(t, c.hits[y * SIZE], u32(1))
		testing.expect_value(t, right_sink.hits[y * SIZE], u32(0))
	}
	for y in 4 ..< SIZE {
		testing.expect_value(t, c.hits[y * SIZE], u32(0))
	}
}

@(test)
test_triangle_wider_than_4096_px_has_no_overflow :: proc(t: ^testing.T) {
	// 16384 px wide: its 28.8 fixed-point area exceeds 32-bit range, which
	// is why all edge math is 64-bit.
	SIZE :: 256
	c := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&c)

	wide, err := make_screen_triangle({-8192, 100}, {0, 8192}, {8192, 100})
	testing.expect_value(t, err, Setup_Error.None)
	rasterize_triangle(Coverage, wide, SIZE, SIZE, nil, &c, coverage_record)

	testing.expect(t, c.bary_ok, "barycentrics valid")
	for y in 0 ..< SIZE {
		expected: u32 = y >= 100 ? 1 : 0
		row_total := c.hits[y * SIZE + 0] + c.hits[y * SIZE + 127] + c.hits[y * SIZE + 255]
		testing.expectf(t, row_total == expected * 3, "row %d total %d", y, row_total)
	}
	testing.expect_value(t, c.hits[100 * SIZE + 0], u32(1))
	testing.expect_value(t, c.hits[255 * SIZE + 255], u32(1))
}

@(test)
test_perspective_weights_default_to_screen_weights_when_inv_w_is_one :: proc(t: ^testing.T) {
	SIZE :: 32
	c := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&c)

	weights_identical := true
	Check :: struct {
		c:  ^Coverage,
		ok: ^bool,
	}
	check := Check{&c, &weights_identical}

	tri, err := make_screen_triangle(
		{10.25, 10.25},
		{20.25, 30.25},
		{30.25, 10.25},
		{1, 1, 1},
		{0.25, 0.5, 0.75},
	)
	testing.expect_value(t, err, Setup_Error.None)
	rasterize_triangle(
		Check,
		tri,
		SIZE,
		SIZE,
		nil,
		&check,
		proc(user: ^Check, x, y: int, bary: Pixel_Barycentrics) {
			ch := user
			coverage_record(ch.c, x, y, bary)
			ch.ok^ = ch.ok^ && bary.a0 == bary.l0 && bary.a1 == bary.l1 && bary.a2 == bary.l2
		},
	)

	testing.expect(t, c.bary_ok, "barycentrics valid")
	testing.expect(t, c.covered > 0, "covered pixels")
	testing.expect(t, weights_identical, "a == l when inv_w == 1")
}

@(test)
test_perspective_weights_match_independent_derivation :: proc(t: ^testing.T) {
	// Rasterizer: alpha_i = l_i * inv_w_i * (1 / sum(l_j * inv_w_j)).
	// Independent form: alpha_i = (l_i * inv_w_i) / sum(l_j * inv_w_j).
	SIZE :: 32
	c := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&c)

	Check :: struct {
		c:             ^Coverage,
		weights_match: bool,
		sums_to_one:   bool,
	}
	check := Check{&c, true, true}

	tri, err := make_screen_triangle(
		{10.25, 10.25},
		{20.25, 30.25},
		{30.25, 10.25},
		{1, 0.5, 2},
		{0.25, 0.75, 0.5},
	)
	testing.expect_value(t, err, Setup_Error.None)
	rasterize_triangle(
		Check,
		tri,
		SIZE,
		SIZE,
		nil,
		&check,
		proc(user: ^Check, x, y: int, bary: Pixel_Barycentrics) {
			ch := user
			coverage_record(ch.c, x, y, bary)
			w_recip := bary.l0 * 1 + bary.l1 * 0.5 + bary.l2 * 2
			ia0 := (bary.l0 * 1) / w_recip
			ia1 := (bary.l1 * 0.5) / w_recip
			ia2 := (bary.l2 * 2) / w_recip
			ch.weights_match =
				ch.weights_match &&
				abs(bary.a0 - ia0) <= 1e-6 &&
				abs(bary.a1 - ia1) <= 1e-6 &&
				abs(bary.a2 - ia2) <= 1e-6
			ch.sums_to_one = ch.sums_to_one && abs(bary.a0 + bary.a1 + bary.a2 - 1) <= 1e-5
		},
	)

	testing.expect(t, c.bary_ok, "barycentrics valid")
	testing.expect(t, c.covered > 0, "covered pixels")
	testing.expect(t, check.weights_match, "perspective weights match derivation")
	testing.expect(t, check.sums_to_one, "perspective weights sum to one")
}

@(test)
test_depth_enabled_rasterizer_skips_occluded_pixels :: proc(t: ^testing.T) {
	SIZE :: 32
	depth := make([]f32, SIZE * SIZE)
	defer delete(depth)

	c := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&c)

	far, far_err := make_screen_triangle(
		{4.25, 4.25},
		{12.25, 20.25},
		{20.25, 4.25},
		{1, 1, 1},
		{0.25, 0.25, 0.25},
	)
	near, near_err := make_screen_triangle(
		{8.25, 8.25},
		{16.25, 24.25},
		{24.25, 8.25},
		{1, 1, 1},
		{0.75, 0.75, 0.75},
	)
	testing.expect_value(t, far_err, Setup_Error.None)
	testing.expect_value(t, near_err, Setup_Error.None)

	rasterize_triangle(Coverage, far, SIZE, SIZE, depth, &c, coverage_record)
	far_shaded := c.covered
	testing.expect(t, far_shaded > 0, "far triangle shades pixels")
	for value in depth {
		testing.expect(t, value >= 0 && value <= 0.25, "far depth range")
	}

	near_before := c.covered
	rasterize_triangle(Coverage, near, SIZE, SIZE, depth, &c, coverage_record)
	testing.expect(t, c.covered > near_before, "near triangle shades pixels")
	for value in depth {
		testing.expect(t, value >= 0 && value <= 0.75, "near depth range")
	}

	// Equal far depth fails strict `z > depth`: the rerender must never
	// reach the callback.
	shaded_before := c.covered
	hits_before := 0
	for h in c.hits {
		hits_before += int(h)
	}
	rasterize_triangle(Coverage, far, SIZE, SIZE, depth, &c, coverage_record)
	hits_after := 0
	for h in c.hits {
		hits_after += int(h)
	}
	testing.expect_value(t, hits_after, hits_before)
	testing.expect_value(t, c.covered, shaded_before)
}

@(test)
test_odd_viewport_region_split_matches_full :: proc(t: ^testing.T) {
	// Odd dimensions force scalar tails (1-wide right column); interior
	// pairs take the wide path.
	W :: 33
	H :: 19
	tri, tri_err := make_screen_triangle(
		Screen_Point{-5, -3},
		Screen_Point{12, H + 2},
		Screen_Point{W + 4, 10},
	)
	testing.expect_value(t, tri_err, Setup_Error.None)

	full := coverage_make(W, H)
	defer coverage_destroy(&full)
	rasterize_triangle(Coverage, tri, W, H, nil, &full, coverage_record)
	testing.expect(t, full.covered > 0, "triangle covers pixels")

	// Split on an even boundary: regions are always even-aligned in real
	// use (16px tiles); the odd width still forces scalar tails at x=32.
	regions := [2]Raster_Region{{0, 0, 16, H}, {16, 0, W, H}}
	merged := coverage_make(W, H)
	defer coverage_destroy(&merged)
	for region in regions {
		part := coverage_make(W, H)
		defer coverage_destroy(&part)
		rasterize_triangle(Coverage, tri, W, H, nil, &part, coverage_record, region)
		testing.expect(t, part.bary_ok, "region barycentrics valid")
		for index in 0 ..< W * H {
			merged.hits[index] += part.hits[index]
		}
	}
	testing.expect(t, full.bary_ok, "full barycentrics valid")
	mismatched := 0
	for index in 0 ..< W * H {
		if merged.hits[index] != full.hits[index] {
			mismatched += 1
		}
	}
	testing.expect_value(t, mismatched, 0)
}

@(test)
test_fully_covered_viewport_covers_every_pixel_once :: proc(t: ^testing.T) {
	// Oversized watertight quad: every interior pair takes the wide path.
	SIZE :: 32
	upper, upper_err := make_screen_triangle(
		Screen_Point{-10, -10},
		Screen_Point{SIZE + 10, SIZE + 10},
		Screen_Point{SIZE + 10, -10},
	)
	testing.expect_value(t, upper_err, Setup_Error.None)
	lower, lower_err := make_screen_triangle(
		Screen_Point{-10, -10},
		Screen_Point{-10, SIZE + 10},
		Screen_Point{SIZE + 10, SIZE + 10},
	)
	testing.expect_value(t, lower_err, Setup_Error.None)

	c := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&c)
	rasterize_triangle(Coverage, upper, SIZE, SIZE, nil, &c, coverage_record)
	rasterize_triangle(Coverage, lower, SIZE, SIZE, nil, &c, coverage_record)
	testing.expect(t, c.bary_ok, "barycentrics valid")
	testing.expect_value(t, c.covered, SIZE * SIZE)
	for value in c.hits {
		testing.expect_value(t, value, u32(1))
	}
}

@(test)
test_region_walk_matches_full_walk :: proc(t: ^testing.T) {
	SIZE :: 64
	tri, tri_err := make_screen_triangle(
		Screen_Point{-10, -5},
		Screen_Point{30, SIZE + 9},
		Screen_Point{SIZE + 6, 20},
	)
	testing.expect_value(t, tri_err, Setup_Error.None)

	full := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&full)
	rasterize_triangle(Coverage, tri, SIZE, SIZE, nil, &full, coverage_record)
	testing.expect(t, full.covered > 0, "triangle covers pixels")

	half := SIZE / 2
	regions := [4]Raster_Region {
		{0, 0, half, half},
		{half, 0, SIZE, half},
		{0, half, half, SIZE},
		{half, half, SIZE, SIZE},
	}
	merged := coverage_make(SIZE, SIZE)
	defer coverage_destroy(&merged)
	for region in regions {
		part := coverage_make(SIZE, SIZE)
		defer coverage_destroy(&part)
		rasterize_triangle(Coverage, tri, SIZE, SIZE, nil, &part, coverage_record, region)
		testing.expect(t, part.bary_ok, "region barycentrics valid")
		for index in 0 ..< SIZE * SIZE {
			merged.hits[index] += part.hits[index]
		}
	}
	testing.expect(t, full.bary_ok, "full barycentrics valid")
	mismatched := 0
	for index in 0 ..< SIZE * SIZE {
		if merged.hits[index] != full.hits[index] {
			mismatched += 1
		}
	}
	testing.expect_value(t, mismatched, 0)
}

@(private = "file")
Emitted_Quad :: struct {
	x, y:              int,
	coverage, visible: u32,
	weights:           [6][4]f32, // l0, l1, l2, a0, a1, a2
}

@(private = "file")
record_quad :: proc(user: ^[dynamic]Emitted_Quad, x, y: int, quad: ^Quad_Barycentrics) {
	append(
		user,
		Emitted_Quad {
			x,
			y,
			quad.coverage_mask,
			quad.visible_mask,
			transmute([6][4]f32)[2][3]#simd[4]f32{quad.l, quad.a},
		},
	)
}

// The same walk written out pixel by pixel. `limit` is the exclusive end of the
// region; it starts at the origin.
@(private = "file")
reference_walk :: proc(
	tri: Screen_Triangle,
	width: int,
	limit: [2]int,
	depth: []f32,
	quads: ^[dynamic]Emitted_Quad,
) {
	x_end, y_end := min(int(tri.max_x), limit.x), min(int(tri.max_y), limit.y)
	for quad_y := max(int(tri.min_y), 0) &~ 1; quad_y < y_end; quad_y += 2 {
		for quad_x := max(int(tri.min_x), 0) &~ 1; quad_x < x_end; quad_x += 2 {
			quad := Emitted_Quad {
				x = quad_x,
				y = quad_y,
			}
			usable: [4]bool
			for corner in 0 ..< 4 {
				x, y := quad_x + corner % 2, quad_y + corner / 2
				edges: [3]i64
				covered := x < x_end && y < y_end
				for &edge, i in edges {
					edge =
						tri.row_start[i] +
						tri.step_x[i] * i64(x - int(tri.min_x)) +
						tri.step_y[i] * i64(y - int(tri.min_y))
					covered &&= edge + tri.bias[i] <= 0
				}
				l0, l1 := f32(edges[1]) * tri.inv_area, f32(edges[2]) * tri.inv_area
				l := [3]f32{l0, l1, 1 - (l0 + l1)}
				if covered {
					quad.coverage |= 1 << uint(corner)
					z := l[0] * tri.z_ndc[0] + l[1] * tri.z_ndc[1] + l[2] * tri.z_ndc[2]
					if z > depth[y * width + x] {
						depth[y * width + x] = z
						quad.visible |= 1 << uint(corner)
					}
				}
				sum := l[0] * tri.inv_w[0] + l[1] * tri.inv_w[1] + l[2] * tri.inv_w[2]
				usable[corner] = sum > F32_MIN_NORMAL && sum <= max(f32)
				if usable[corner] {
					w := 1 / sum
					for i in 0 ..< 3 {
						quad.weights[i][corner] = l[i]
						quad.weights[i + 3][corner] = l[i] * tri.inv_w[i] * w
					}
				}
			}
			if quad.visible == 0 {
				continue
			}
			first := 0
			for quad.visible & (1 << uint(first)) == 0 {
				first += 1
			}
			for corner in 0 ..< 4 {
				if !usable[corner] {
					for &weight in quad.weights {
						weight[corner] = weight[first]
					}
				}
			}
			append(quads, quad)
		}
	}
}

// Random triangles of every size, some with corners behind the eye, on an odd
// viewport and cut by odd regions.
@(test)
test_quad_walk_matches_a_pixel_by_pixel_walk :: proc(t: ^testing.T) {
	WIDTH :: 61
	HEIGHT :: 47
	state := rand.create(11)
	context.random_generator = rand.default_random_generator(&state)
	depth, expected_depth, depth_only: [WIDTH * HEIGHT]f32
	quads, expected: [dynamic]Emitted_Quad
	defer delete(quads)
	defer delete(expected)
	sizes := [?]f32{3, 12, 60, 4000}
	drawn, unusable := 0, 0
	for draw in 0 ..< 4000 {
		if draw % 16 == 0 {
			depth, expected_depth, depth_only = {}, {}, {}
		}
		size := sizes[draw % len(sizes)]
		center := [2]f32{rand.float32_range(-5, WIDTH + 5), rand.float32_range(-5, HEIGHT + 5)}
		points: [3]Screen_Point
		inv_w, z: [3]f32
		for i in 0 ..< 3 {
			points[i] = {
				center.x + rand.float32_range(-size, size),
				center.y + rand.float32_range(-size, size),
			}
			// Whole coordinates put pixel centers on edges.
			if draw % 3 == 0 {
				points[i] = {math.floor(points[i].x) + 0.5, math.floor(points[i].y) + 0.5}
			}
			inv_w[i] = rand.float32_range(-0.5, 1) if draw % 5 == 0 else rand.float32_range(0.1, 1)
			z[i] = rand.float32()
		}
		tri, err := make_screen_triangle(points, inv_w, z)
		if err == .Backfacing {
			points[1], points[2] = points[2], points[1]
			tri, err = make_screen_triangle(points, inv_w, z)
		}
		if err != .None {
			continue
		}
		limit := [2]int{WIDTH, HEIGHT}
		if draw % 2 == 0 {
			limit = {rand.int_max(WIDTH) + 1, rand.int_max(HEIGHT) + 1}
		}
		region := Raster_Region{0, 0, limit.x, limit.y}

		clear(&quads)
		clear(&expected)
		rasterize_triangle_quads(
			[dynamic]Emitted_Quad,
			tri,
			WIDTH,
			HEIGHT,
			depth[:],
			&quads,
			record_quad,
			region,
		)
		reference_walk(tri, WIDTH, limit, expected_depth[:], &expected)
		rasterize_triangle_quads(int, tri, WIDTH, HEIGHT, depth_only[:], nil, nil, region)
		if !slice.equal(quads[:], expected[:]) || depth != expected_depth || depth_only != depth {
			testing.expectf(t, false, "draw %d differs: %v to %v", draw, points, limit)
			return
		}
		drawn += len(quads)
		for quad in quads {
			unusable += 1 if quad.weights[0] == {} else 0
		}
	}
	testing.expect(t, drawn > 50000, "most triangles are visible")
	testing.expect(t, unusable > 0, "some quads have no usable corner")
}

// Calls emit once per visible covered pixel, quad by quad: the shape the
// coverage tests are written against.
@(private = "file")
rasterize_triangle :: proc(
	$Ctx: typeid,
	tri: Screen_Triangle,
	viewport_width, viewport_height: int,
	depth: []f32,
	user: ^Ctx,
	emit: proc(user: ^Ctx, x, y: int, bary: Pixel_Barycentrics),
	region: Raster_Region = FULL_REGION,
) {
	Sink :: struct {
		emit: proc(user: ^Ctx, x, y: int, bary: Pixel_Barycentrics),
		user: ^Ctx,
	}
	split :: proc(sink: ^Sink, quad_x, quad_y: int, quad: ^Quad_Barycentrics) {
		l, a := transmute([3][4]f32)quad.l, transmute([3][4]f32)quad.a
		for lane in 0 ..< 4 {
			if quad.visible_mask & (1 << uint(lane)) == 0 {
				continue
			}
			weights := Pixel_Barycentrics {
				l0 = l[0][lane],
				l1 = l[1][lane],
				l2 = l[2][lane],
				a0 = a[0][lane],
				a1 = a[1][lane],
				a2 = a[2][lane],
			}
			sink.emit(sink.user, quad_x + (lane & 1), quad_y + (lane >> 1), weights)
		}
	}

	sink := Sink{emit, user}
	rasterize_triangle_quads(
		Sink,
		tri,
		viewport_width,
		viewport_height,
		depth,
		&sink,
		split,
		region,
	)
}
