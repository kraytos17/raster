package raster

import "src:vmath"

Setup_Error :: enum {
	None,
	Backfacing,
	Degenerate,
}

Screen_Point :: struct {
	x, y: f32,
}

// Per-pixel interpolation weights. l0/l1/l2 are the screen-space weights
// from the unbiased edge values; a0/a1/a2 are the perspective-correct
// weights built from per-vertex cached inv_w.
Pixel_Barycentrics :: struct {
	l0, l1, l2: f32,
	a0, a1, a2: f32,
}

Quad_Barycentrics :: struct {
	lanes:         [4]Pixel_Barycentrics,
	coverage_mask: u32,
	visible_mask:  u32,
}

// Pre-evaluated half-space setup for one front-facing triangle. All edge
// accumulators are 28.8 fixed-point 64-bit values; stepping a full pixel
// costs exactly one integer addition per edge. inv_w holds the cached
// 1/w_c per vertex and z_ndc the reverse-Z NDC depth; defaults of 1/0
// reproduce the plain screen-space behavior.
Screen_Triangle :: struct {
	row_start: [3]i64, // edge values at (min_x, min_y) center
	step_x:    [3]i64, // delta for one pixel right
	step_y:    [3]i64, // delta for one pixel down
	bias:      [3]i64, // top-left fill bias (0 or +1)
	inv_w:     [3]f32,
	z_ndc:     [3]f32,
	inv_area:  f32,
	min_x:     i32, // bounding box, inclusive, pixels
	min_y:     i32,
	max_x:     i32, // bounding box, exclusive, pixels
	max_y:     i32,
}

make_screen_triangle :: proc {
	make_screen_triangle_points,
	make_screen_triangle_abc,
	make_screen_triangle_simple,
}

// Builds the screen-space setup for triangle A -> B -> C from
// post-viewport pixel coordinates plus per-vertex cached inv_w (1/w_c) and
// reverse-Z NDC depth. Front-facing triangles are counter-clockwise as seen
// in NDC (y-up), which is negative shoelace area in y-down pixels.
make_screen_triangle_points :: proc(
	points: [3]Screen_Point,
	inv_w: [3]f32,
	z_ndc: [3]f32,
) -> (
	tri: Screen_Triangle,
	err: Setup_Error,
) {
	// Scalar conversion matches the packed SIMD path lane-for-lane by
	// construction (identical rounding); the wide batch conversion comes
	// with the SIMD port.
	fixed := [6]i32 {
		vmath.to_fixed(points[0].x),
		vmath.to_fixed(points[0].y),
		vmath.to_fixed(points[1].x),
		vmath.to_fixed(points[1].y),
		vmath.to_fixed(points[2].x),
		vmath.to_fixed(points[2].y),
	}

	ax, ay := fixed[0], fixed[1]
	bx, by := fixed[2], fixed[3]
	cx, cy := fixed[4], fixed[5]
	area := vmath.edge_function(ax, ay, bx, by, i64(cx), i64(cy))
	if area == 0 {
		return {}, .Degenerate
	}
	if area > 0 {
		return {}, .Backfacing
	}

	tri.inv_w = inv_w
	tri.z_ndc = z_ndc
	tri.inv_area = 1.0 / f32(area)
	tri.bias = {
		vmath.edge_bias(ax, ay, bx, by),
		vmath.edge_bias(bx, by, cx, cy),
		vmath.edge_bias(cx, cy, ax, ay),
	}
	tri.step_x = {vmath.edge_step_x(ay, by), vmath.edge_step_x(by, cy), vmath.edge_step_x(cy, ay)}
	tri.step_y = {vmath.edge_step_y(ax, bx), vmath.edge_step_y(bx, cx), vmath.edge_step_y(cx, ax)}

	min_fixed_x := min(ax, bx, cx)
	min_fixed_y := min(ay, by, cy)
	max_fixed_x := max(ax, bx, cx)
	max_fixed_y := max(ay, by, cy)

	tri.min_x = vmath.pixel_floor(min_fixed_x)
	tri.min_y = vmath.pixel_floor(min_fixed_y)
	tri.max_x = vmath.pixel_floor(max_fixed_x) + 1
	tri.max_y = vmath.pixel_floor(max_fixed_y) + 1

	origin_x := i64(vmath.pixel_center(tri.min_x))
	origin_y := i64(vmath.pixel_center(tri.min_y))
	tri.row_start = {
		vmath.edge_function(ax, ay, bx, by, origin_x, origin_y),
		vmath.edge_function(bx, by, cx, cy, origin_x, origin_y),
		vmath.edge_function(cx, cy, ax, ay, origin_x, origin_y),
	}
	return tri, .None
}

make_screen_triangle_abc :: proc(
	a, b, c: Screen_Point,
	inv_w: [3]f32,
	z_ndc: [3]f32,
) -> (
	tri: Screen_Triangle,
	err: Setup_Error,
) {
	return make_screen_triangle_points({a, b, c}, inv_w, z_ndc)
}

// Plain screen-space triangle (screen-linear depth of 0, inv_w of 1).
make_screen_triangle_simple :: proc(
	a, b, c: Screen_Point,
) -> (
	tri: Screen_Triangle,
	err: Setup_Error,
) {
	return make_screen_triangle_points({a, b, c}, {1, 1, 1}, {0, 0, 0})
}

// Maps NDC (-1..1, +Y up) to top-down pixel coordinates.
viewport_to_screen :: proc(
	ndc_x, ndc_y: f32,
	viewport_width, viewport_height: int,
) -> Screen_Point {
	width := f32(viewport_width)
	height := f32(viewport_height)
	return {(ndc_x + 1) * 0.5 * width, (1 - ndc_y) * 0.5 * height}
}

// A pixel center is covered when all biased edge values are on the
// interior side. Interior edge values are <= 0 for front-facing triangles
// (negative twice-signed area), so the test is <= 0.
covers_pixel :: proc(edge, bias: [3]i64) -> bool {
	return (edge[0] + bias[0]) <= 0 && (edge[1] + bias[1]) <= 0 && (edge[2] + bias[2]) <= 0
}

// Conservative trivial-coverage test for a half-open pixel region
// [x_begin, x_end) x [y_begin, y_end): true only if every pixel center in
// the region passes the biased edge tests. Linearity of the edge functions
// means the four extreme centers decide it.
region_is_trivially_covered :: proc(
	tri: Screen_Triangle,
	x_begin, y_begin, x_end, y_end: i32,
) -> bool {
	if x_begin >= x_end || y_begin >= y_end {
		return false
	}

	corner_dx := [4]i64 {
		i64(x_begin - tri.min_x),
		i64(x_end - 1 - tri.min_x),
		i64(x_begin - tri.min_x),
		i64(x_end - 1 - tri.min_x),
	}
	corner_dy := [4]i64 {
		i64(y_begin - tri.min_y),
		i64(y_begin - tri.min_y),
		i64(y_end - 1 - tri.min_y),
		i64(y_end - 1 - tri.min_y),
	}
	for corner in 0 ..< 4 {
		for edge_index in 0 ..< 3 {
			value :=
				tri.row_start[edge_index] +
				tri.step_x[edge_index] * corner_dx[corner] +
				tri.step_y[edge_index] * corner_dy[corner]
			if value + tri.bias[edge_index] > 0 {
				return false
			}
		}
	}
	return true
}
