package vmath

import cm "core:math"
import "core:testing"

@(test)
test_lerp3_exact_binary_weights :: proc(t: ^testing.T) {
	testing.expect_value(t, lerp3(f32(1), 2, 3, 0.25, 0.5, 0.25), f32(2))
	testing.expect_value(
		t,
		lerp3(Vec2f{1, 0}, Vec2f{0, 2}, Vec2f{4, 4}, 0.5, 0.25, 0.25),
		Vec2f{1.5, 1.5},
	)
}

@(test)
test_xyz_drops_w :: proc(t: ^testing.T) {
	testing.expect_value(t, xyz(Vec4f{1, 2, 3, 4}), Vec3f{1, 2, 3})
}

@(test)
test_identity_leaves_points_unchanged :: proc(t: ^testing.T) {
	point := Vec4f{1, 2, 3, 1}
	testing.expect_value(t, mul(identity4f(), point), point)
}

@(test)
test_translation_column_layout :: proc(t: ^testing.T) {
	tr := translation4f(Vec3f{1, 2, 3})
	// Row/column access: translation sits in column 3.
	testing.expect_value(t, at(tr, 0, 3), f32(1))
	testing.expect_value(t, at(tr, 1, 3), f32(2))
	testing.expect_value(t, at(tr, 2, 3), f32(3))

	moved := mul(tr, Vec4f{1, 2, 3, 1})
	testing.expect_value(t, moved, Vec4f{2, 4, 6, 1})
}

@(test)
test_translation_composition_is_exact :: proc(t: ^testing.T) {
	combined := mul(translation4f(Vec3f{1, 0, 0}), translation4f(Vec3f{2, 0, 0}))
	composed := mul(combined, Vec4f{1, 2, 3, 1})
	testing.expect_value(t, composed.x, f32(4))
}

@(test)
test_rotation_zero_is_identity_diagonal :: proc(t: ^testing.T) {
	r := rotation_y4f(0)
	testing.expect_value(t, at(r, 0, 0), f32(1))
	testing.expect_value(t, at(r, 1, 1), f32(1))
	testing.expect_value(t, at(r, 2, 2), f32(1))
}

@(test)
test_look_at_builds_right_handed_basis :: proc(t: ^testing.T) {
	view := look_at4f(Vec3f{0, 0, 5}, Vec3f{0, 0, 0}, Vec3f{0, 1, 0})

	// World origin sits 5 units in front: view z must be -5 (RH contract).
	origin := mul(view, Vec4f{0, 0, 0, 1})
	testing.expect_value(t, origin, Vec4f{0, 0, -5, 1})

	// +X world stays +X view; +Y world stays +Y view.
	x_view := mul(view, Vec4f{5, 0, 0, 1})
	testing.expect_value(t, x_view.x, f32(5))
	testing.expect_value(t, x_view.z, f32(-5))
	y_view := mul(view, Vec4f{0, 5, 0, 1})
	testing.expect_value(t, y_view.y, f32(5))
	testing.expect_value(t, y_view.z, f32(-5))
}

@(test)
test_reverse_z_focal_maps_near_to_one_far_to_zero :: proc(t: ^testing.T) {
	// n=1, f=2: every depth-row entry is an exact binary float.
	proj := perspective_reverse_z_from_focal4f(1, 1, 1, 2)
	clip_near := mul(proj, Vec4f{3, -2, -1, 1})
	testing.expect_value(t, clip_near.w, f32(1))
	testing.expect_value(t, clip_near.z / clip_near.w, f32(1))

	clip_far := mul(proj, Vec4f{0, 0, -2, 1})
	testing.expect_value(t, clip_far.w, f32(2))
	testing.expect_value(t, clip_far.z, f32(0))

	mid := mul(proj, Vec4f{0, 0, -1.5, 1})
	testing.expect(t, mid.z / mid.w > 0 && mid.z / mid.w < 1, "mid depth strictly inside (0,1)")

	// Second exact configuration (n=2, f=4).
	proj2 := perspective_reverse_z_from_focal4f(1, 1, 2, 4)
	near2 := mul(proj2, Vec4f{0, 0, -2, 1})
	testing.expect_value(t, near2.z / near2.w, f32(1))
	far2 := mul(proj2, Vec4f{0, 0, -4, 1})
	testing.expect_value(t, far2.z, f32(0))

	// Realistic near/far stays within float rounding of the boundaries.
	real_proj := perspective_reverse_z_from_focal4f(1, 1, 0.1, 1000)
	real_near := mul(real_proj, Vec4f{0, 0, -0.1, 1})
	real_near_z := real_near.z / real_near.w
	testing.expect(t, real_near_z > 0.999999 && real_near_z < 1.000001, "near ~ 1")
	real_far := mul(real_proj, Vec4f{0, 0, -1000, 1})
	testing.expect_value(t, real_far.z, f32(0))
}

@(test)
test_ortho_reverse_z_maps_near_to_one_far_to_zero :: proc(t: ^testing.T) {
	// l/r/b/t = +/-1, n=2, f=4: every entry is exact.
	proj := ortho_reverse_z4f(-1, 1, -1, 1, 2, 4)
	mid := mul(proj, Vec4f{0.5, -0.5, -3, 1})
	testing.expect_value(t, mid.w, f32(1))
	testing.expect_value(t, mid.x / mid.w, f32(0.5))
	testing.expect_value(t, mid.y / mid.w, f32(-0.5))
	testing.expect_value(t, mid.z / mid.w, f32(0.5))

	near := mul(proj, Vec4f{0, 0, -2, 1})
	testing.expect_value(t, near.z / near.w, f32(1))
	far := mul(proj, Vec4f{0, 0, -4, 1})
	testing.expect_value(t, far.z, f32(0))

	edge := mul(proj, Vec4f{-1, 1, -2.5, 1})
	testing.expect_value(t, edge.x / edge.w, f32(-1))
	testing.expect_value(t, edge.y / edge.w, f32(1))

	invalid := ortho_reverse_z4f(1, -1, -1, 1, 2, 4)
	testing.expect_value(t, at(invalid, 0, 0), f32(1))
	testing.expect_value(t, at(invalid, 2, 3), f32(0))
	testing.expect_value(t, at(invalid, 3, 3), f32(1))
}

@(test)
test_reverse_z_rejects_invalid_parameters :: proc(t: ^testing.T) {
	// Zero near plane is invalid.
	invalid := perspective_reverse_z4f(PI_F32 / 2, 1, 0, 1000)
	testing.expect_value(t, at(invalid, 2, 2), f32(1))
	testing.expect_value(t, at(invalid, 2, 3), f32(0))
	testing.expect_value(t, at(invalid, 3, 3), f32(1))
}

@(test)
test_runtime_math_agrees_with_std :: proc(t: ^testing.T) {
	angle: f32 = 0.37
	testing.expect(t, abs(at(rotation_y4f(angle), 0, 0) - cm.cos(angle)) <= 1e-7, "cos")

	proj := perspective_reverse_z4f(1.1, 1.25, 0.1, 1000)
	focal := 1 / cm.tan(f32(0.55))
	testing.expect(t, abs(at(proj, 0, 0) - focal / 1.25) <= 1e-7, "focal")

	v := Vec3f{3, 4, 0}
	testing.expect_value(t, length(v), f32(5))
	testing.expect_value(t, normalize(v).x, f32(3) / f32(5))
}
