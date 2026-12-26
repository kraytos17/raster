package shade

import "core:math"
import "core:testing"
import "src:pbr"
import "src:texture"

@(test)
test_punctual_attenuation_is_inverse_square_within_its_range :: proc(t: ^testing.T) {
	cases := []struct {
		distance, range, attenuation: f32,
	} {
		{0, 0, 0},
		{-1, 0, 0},
		{2, 0, 0.25},
		{100, 0, 0.0001},
		// (1 - (1/2)^4)^2 = 225/256 of the inverse square.
		{2, 4, 225.0 / 256 / 4},
		{4, 4, 0},
		{9, 4, 0},
	}
	for c in cases {
		got := punctual_attenuation(c.distance, c.range)
		testing.expectf(t, abs(got - c.attenuation) < 1e-7, "%v: got %v", c, got)
	}
}

@(test)
test_spot_cone_fades_smoothly_between_the_angles :: proc(t: ^testing.T) {
	cases := []struct {
		cosine, inner, outer, falloff: f32,
	} {
		{1, 0.9, 0.5, 1},
		{0.9, 0.9, 0.5, 1},
		{0.7, 0.9, 0.5, 0.5},
		{0.6, 0.9, 0.5, 0.15625},
		{0.5, 0.9, 0.5, 0},
		{-1, 0.9, 0.5, 0},
		// Equal angles are a hard edge.
		{0.8, 0.8, 0.8, 1},
		{0.79, 0.8, 0.8, 0},
	}
	for c in cases {
		got := spot_cone_falloff(c.cosine, c.inner, c.outer)
		testing.expectf(t, abs(got - c.falloff) < 1e-5, "%v: got %v", c, got)
	}
}

// KHR_texture_transform: scale, then rotate, then offset. Derivatives turn and
// scale with the coordinates.
@(test)
test_uv_transform_scales_rotates_then_offsets :: proc(t: ^testing.T) {
	transform := pbr.Uv_Transform {
		offset   = {10, 20},
		rotation = math.PI / 2,
		scale    = {2, 3},
	}
	u, v := [4]f32{0, 1, 0, 1}, [4]f32{0, 0, 1, 1}
	apply_uv_transform(&u, &v, transform)
	want_u, want_v := [4]f32{10, 10, 7, 7}, [4]f32{20, 22, 20, 22}
	for lane in 0 ..< 4 {
		testing.expectf(
			t,
			abs(u[lane] - want_u[lane]) < 1e-5 && abs(v[lane] - want_v[lane]) < 1e-5,
			"lane %d: (%v, %v)",
			lane,
			u[lane],
			v[lane],
		)
	}

	turned := transform_derivatives({duv_dx = {1, 0}, duv_dy = {0, 1}}, transform)
	want := texture.Quad_Derivatives {
		duv_dx = {0, 2},
		duv_dy = {-3, 0},
	}
	dx, dy := turned.duv_dx - want.duv_dx, turned.duv_dy - want.duv_dy
	testing.expectf(t, max(abs(dx.x), abs(dx.y), abs(dy.x), abs(dy.y)) < 1e-5, "%v", turned)

	// The zero value leaves coordinates alone.
	u, v = {0.25, 0.5, 0.75, 1}, {1, 0.75, 0.5, 0.25}
	apply_uv_transform(&u, &v, {})
	testing.expect_value(t, u, [4]f32{0.25, 0.5, 0.75, 1})
	testing.expect_value(t, v, [4]f32{1, 0.75, 0.5, 0.25})
	d := texture.Quad_Derivatives {
		duv_dx = {1, 2},
		duv_dy = {3, 4},
	}
	testing.expect_value(t, transform_derivatives(d, {}), d)
}
