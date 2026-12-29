package vmath

import "core:testing"

@(test)
test_octahedral_encode_axes_and_center :: proc(t: ^testing.T) {
	at :: proc(x, y, z: f32) -> Vec2 {
		return octahedral_encode({x, y, z})
	}
	testing.expect_value(t, at(0, 0, 1), Vec2{0.5, 0.5})
	testing.expect_value(t, at(1, 0, 0), Vec2{1, 0.5})
	testing.expect_value(t, at(-1, 0, 0), Vec2{0, 0.5})
	testing.expect_value(t, at(0, 1, 0), Vec2{0.5, 1})
	testing.expect_value(t, at(0, -1, 0), Vec2{0.5, 0})
	testing.expect_value(t, at(0, 0, -1), Vec2{1, 1})
	testing.expect_value(t, at(0, 0, 0), Vec2{0.5, 0.5})

	folded := at(0, -0.70710678, -0.70710678)
	testing.expect(t, folded.x >= 0 && folded.x <= 1, "folded x in unit square")
	testing.expect(t, folded.y >= 0 && folded.y <= 1, "folded y in unit square")

	unfolded := at(0.70710678, 0, 0.70710678)
	testing.expect_value(t, unfolded.x, f32(0.75))
	testing.expect_value(t, unfolded.y, f32(0.5))
}

@(test)
test_octahedral_encode_folds_the_lower_hemisphere :: proc(t: ^testing.T) {
	cases := []struct {
		direction: Vec3,
		uv:        Vec2,
	} {
		{{0.6, 0.2, -0.2}, {0.9, 0.7}},
		{{-0.6, 0.2, -0.2}, {0.1, 0.7}},
		{{0.2, -0.6, -0.2}, {0.7, 0.1}},
	}
	for c in cases {
		got := octahedral_encode(c.direction)
		testing.expectf(
			t,
			abs(got.x - c.uv.x) < 1e-6 && abs(got.y - c.uv.y) < 1e-6,
			"%v: %v, not %v",
			c.direction,
			got,
			c.uv,
		)
	}
}
