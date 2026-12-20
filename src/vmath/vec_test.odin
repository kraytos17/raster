package vmath

import "core:testing"

@(test)
test_dot_matches_scalar_order :: proc(t: ^testing.T) {
	a := Vec3{0.2, 0.1, 1.0}
	b := Vec3{-0.3, 0.4, 1.0}
	// Independent derivation in the same add/mul order.
	expected := a.x * b.x + a.y * b.y + a.z * b.z
	testing.expect_value(t, dot(a, b), expected)
	testing.expect_value(t, dot(Vec2{1, 2}, Vec2{3, 4}), f32(11))
}

@(test)
test_cross_matches_hand_case :: proc(t: ^testing.T) {
	x := Vec3{1, 0, 0}
	y := Vec3{0, 1, 0}
	testing.expect_value(t, cross(x, y), Vec3{0, 0, 1})
	testing.expect_value(t, cross(y, x), Vec3{0, 0, -1})
}

@(test)
test_normalize_zero_stays_zero :: proc(t: ^testing.T) {
	testing.expect_value(t, normalize(Vec3{}), Vec3{})
	unit := normalize(Vec3{3, 0, 4})
	testing.expect_value(t, unit.x, f32(0.6))
	testing.expect_value(t, unit.z, f32(0.8))
	// Unit length up to float rounding.
	testing.expect(t, abs(length(unit) - 1.0) < 1e-6, "unit length")
}

@(test)
test_elementwise_arithmetic :: proc(t: ^testing.T) {
	a := Vec3{1, 2, 3}
	b := Vec3{4, 5, 6}
	testing.expect_value(t, a + b, Vec3{5, 7, 9})
	testing.expect_value(t, b - a, Vec3{3, 3, 3})
	testing.expect_value(t, a * 2, Vec3{2, 4, 6})
	testing.expect_value(t, a * b, Vec3{4, 10, 18})
}
