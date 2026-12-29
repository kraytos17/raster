package raster

import "core:simd"
import "src:vmath"

Setup_Error :: enum {
	None,
	Backfacing,
	Degenerate,
}

Screen_Point :: struct {
	x, y: f32,
}

// The interpolation weights of a 2x2 quad, one vector per weight.
// Lanes: 0 = (x, y), 1 = (x+1, y), 2 = (x, y+1), 3 = (x+1, y+1).
Quad_Barycentrics :: struct {
	l, a:          [3]simd.f32x4,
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
	return make_screen_triangle_fixed(fixed_corners(points), inv_w, z_ndc)
}

// The corners in sub-pixels, x and y of each.
fixed_corners :: proc(points: [3]Screen_Point) -> [6]i32 {
	// Scalar conversion rounds like the packed SIMD path, lane for lane.
	return {
		vmath.to_fixed(points[0].x),
		vmath.to_fixed(points[0].y),
		vmath.to_fixed(points[1].x),
		vmath.to_fixed(points[1].y),
		vmath.to_fixed(points[2].x),
		vmath.to_fixed(points[2].y),
	}
}

// Whether make_screen_triangle_fixed accepts these corners.
is_front_facing :: proc(corners: [6]i32) -> bool {
	ax, ay, bx, by := corners[0], corners[1], corners[2], corners[3]
	return vmath.edge_function(ax, ay, bx, by, i64(corners[4]), i64(corners[5])) < 0
}

// The same from corners already in sub-pixels: x and y of A, B and C.
make_screen_triangle_fixed :: proc(
	fixed: [6]i32,
	inv_w: [3]f32,
	z_ndc: [3]f32,
) -> (
	tri: Screen_Triangle,
	err: Setup_Error,
) {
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

// One clip-space vertex to its screen point, with the perspective terms the
// setup interpolates.
project :: proc(clip: vmath.Vec4, width, height: int) -> (screen: Screen_Point, inverse_w, reverse_z: f32) {
	inverse_w = 1 / clip.w
	reverse_z = clip.z * inverse_w
	screen = viewport_to_screen(clip.x * inverse_w, clip.y * inverse_w, width, height)
	return
}

// Twice the signed area of a screen triangle; the sign is its winding.
signed_area :: proc(screen: [3]Screen_Point) -> f32 {
	return (screen[1].x - screen[0].x) * (screen[2].y - screen[0].y) -
	(screen[1].y - screen[0].y) * (screen[2].x - screen[0].x)
}

// A point transformed by a matrix, column by column: m0*x + m1*y + m2*z + m3.
transform_points :: #force_inline proc(m: vmath.Mat4, p: [3]$T/#simd[$N]f32) -> [4]T {
	x, y, z := p[0], p[1], p[2]
	out: [4]T
	for c in 0 ..< 4 {
		out[c] = T(m[0][c]) * x + T(m[1][c]) * y + T(m[2][c]) * z + T(m[3][c])
	}
	return out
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
