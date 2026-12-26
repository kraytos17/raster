package vmath

import "core:testing"

@(test)
test_dot_and_cross_hand_cases :: proc(t: ^testing.T) {
	testing.expect_value(t, dot(Vec2{1, 2}, Vec2{3, 5}), f32(13))
	testing.expect_value(t, dot(Vec3{1, 2, 3}, Vec3{4, 5, 7}), f32(35))
	testing.expect_value(t, dot(Vec4{1, 2, 3, 4}, Vec4{5, 6, 7, 9}), f32(74))
	testing.expect_value(t, cross(Vec3{1, 0, 0}, Vec3{0, 1, 0}), Vec3{0, 0, 1})
	testing.expect_value(t, cross(Vec3{0, 1, 0}, Vec3{1, 0, 0}), Vec3{0, 0, -1})
	testing.expect_value(t, cross(Vec3{1, 2, 3}, Vec3{4, 5, 6}), Vec3{-3, 6, -3})
	testing.expect_value(t, length(Vec3{2, 3, 6}), f32(7))
}

// Unit length, each component divided by the length; zero stays zero, not NaN.
@(test)
test_normalize :: proc(t: ^testing.T) {
	testing.expect_value(t, normalize(Vec3{}), Vec3{})
	testing.expect_value(t, normalize(Vec3{3, 0, -4}), Vec3{0.6, 0, -0.8})
	testing.expect_value(t, normalize(Vec3{0, 0, 1e-12}), Vec3{0, 0, 1})
}

@(test)
test_lerp_and_saturate :: proc(t: ^testing.T) {
	testing.expect_value(t, lerp(Vec3{0, 2, 4}, Vec3{4, 2, 0}, 0.25), Vec3{1, 2, 3})
	testing.expect_value(t, lerp(f32(2), f32(6), 1), f32(6))
	for c in ([][2]f32{{-1, 0}, {0.25, 0.25}, {2, 1}}) {
		testing.expectf(t, saturate(c.x) == c.y, "saturate(%v)", c.x)
	}
}
