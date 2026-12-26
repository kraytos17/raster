package vmath

import cm "core:math"
import "core:testing"

// Translation sits in the last column, and `mul(a, b)` applies b first.
@(test)
test_matrix_products_use_column_vectors :: proc(t: ^testing.T) {
	point := Vec4{1, 2, 3, 1}
	testing.expect_value(t, mul(identity(), point), point)

	move := translation4f(Vec3{1, 2, 3})
	testing.expect_value(t, at(move, 0, 3), f32(1))
	testing.expect_value(t, at(move, 1, 3), f32(2))
	testing.expect_value(t, at(move, 2, 3), f32(3))
	testing.expect_value(t, mul(move, point), Vec4{2, 4, 6, 1})
	// A direction, w = 0, does not move.
	testing.expect_value(t, mul(move, Vec4{1, 2, 3, 0}), Vec4{1, 2, 3, 0})

	double := identity()
	double[0].x, double[1].y, double[2].z = 2, 2, 2
	testing.expect_value(t, mul(mul(move, double), point), Vec4{3, 6, 9, 1})
	testing.expect_value(t, mul(mul(double, move), point), Vec4{4, 8, 12, 1})
}

// Right-handed: a camera looking down -Z sees what is ahead at negative z.
@(test)
test_look_at_builds_right_handed_basis :: proc(t: ^testing.T) {
	ahead := look_at(Vec3{0, 0, 5}, Vec3{}, Vec3{0, 1, 0})
	testing.expect_value(t, mul(ahead, Vec4{0, 0, 0, 1}), Vec4{0, 0, -5, 1})
	testing.expect_value(t, mul(ahead, Vec4{5, 0, 0, 1}), Vec4{5, 0, -5, 1})
	testing.expect_value(t, mul(ahead, Vec4{0, 5, 0, 1}), Vec4{0, 5, -5, 1})

	// Looking along +X from the origin, world +Z is to the right.
	side := look_at(Vec3{}, Vec3{3, 0, 0}, Vec3{0, 1, 0})
	testing.expect_value(t, mul(side, Vec4{2, 3, 4, 1}), Vec4{4, 3, -2, 1})
}

@(test)
test_perspective_maps_near_to_one_far_to_zero :: proc(t: ^testing.T) {
	for range in ([][2]f32{{1, 2}, {2, 4}, {0.1, 1000}}) {
		proj := perspective_reverse_z(cm.PI / 2, 2, range.x, range.y)
		near := mul(proj, Vec4{0, 0, -range.x, 1})
		far := mul(proj, Vec4{0, 0, -range.y, 1})
		mid := mul(proj, Vec4{0, 0, -(range.x + range.y) / 2, 1})
		testing.expect_value(t, near.w, range.x)
		testing.expectf(t, abs(near.z / near.w - 1) < 1e-6, "near %v", range)
		testing.expectf(t, abs(far.z / far.w) < 1e-6, "far %v", range)
		testing.expectf(t, mid.z / mid.w > 0 && mid.z / mid.w < 1, "mid %v", range)
	}

	// A 90 degree view: y = distance reaches the top, x needs the aspect more.
	proj := perspective_reverse_z(cm.PI / 2, 2, 1, 10)
	corner := mul(proj, Vec4{8, 4, -4, 1})
	testing.expect(t, abs(corner.x / corner.w - 1) < 1e-6, "right edge")
	testing.expect(t, abs(corner.y / corner.w - 1) < 1e-6, "top edge")
}

@(test)
test_ortho_maps_the_box_to_clip_space :: proc(t: ^testing.T) {
	// An off-centre box.
	proj := ortho_reverse_z(1, 3, -6, -2, 2, 4)
	cases := [][2]Vec4 {
		{{1, -6, -2, 1}, {-1, -1, 1, 1}},
		{{3, -2, -4, 1}, {1, 1, 0, 1}},
		{{2, -4, -3, 1}, {0, 0, 0.5, 1}},
	}
	for c in cases {
		got := mul(proj, c[0])
		testing.expectf(t, got == c[1], "%v: %v, want %v", c[0], got, c[1])
	}
}

@(test)
test_projections_reject_invalid_parameters :: proc(t: ^testing.T) {
	nan := cm.nan_f32()
	// fov, aspect, near, far
	perspectives := [][4]f32 {
		{0, 1, 1, 2},
		{-1, 1, 1, 2},
		{cm.PI, 1, 1, 2},
		{nan, 1, 1, 2},
		{1, 0, 1, 2},
		{1, nan, 1, 2},
		{1, 1, 0, 2},
		{1, 1, -1, 2},
		{1, 1, 2, 2},
		{1, 1, 3, 2},
		{1, 1, 1, nan},
	}
	for c in perspectives {
		got := perspective_reverse_z(c[0], c[1], c[2], c[3])
		testing.expectf(t, got == identity(), "perspective %v", c)
	}

	// left, right, bottom, top, near, far
	orthos := [][6]f32 {
		{1, -1, -1, 1, 1, 2},
		{1, 1, -1, 1, 1, 2},
		{-1, 1, 1, -1, 1, 2},
		{-1, 1, -1, 1, 0, 2},
		{-1, 1, -1, 1, 2, 2},
		{-1, 1, -1, nan, 1, 2},
	}
	for c in orthos {
		got := ortho_reverse_z(c[0], c[1], c[2], c[3], c[4], c[5])
		testing.expectf(t, got == identity(), "ortho %v", c)
	}
}
