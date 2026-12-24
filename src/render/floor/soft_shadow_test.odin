package floor

import "core:slice"
import "core:testing"
import "src:vmath"

// Seen along +Z through a view whose clip coordinates are world coordinates,
// except that depth is halved as in a fitted view.
@(private = "file")
test_shadow :: proc(depth: []f32) -> Soft_Shadow {
	return {
		depth = depth,
		view = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 0.5, 0}, {0, 0, 0.5, 1}},
		texel = 2.0 / SOFT_SHADOW_SIZE,
	}
}

@(private = "file")
TOWARD :: vmath.Vec3{0, 0, 1}

@(test)
test_soft_shadow_fades_across_an_edge :: proc(t: ^testing.T) {
	depth := make([]f32, SOFT_SHADOW_SIZE * SOFT_SHADOW_SIZE)
	defer delete(depth)
	shadow := test_shadow(depth)
	look :: proc(shadow: ^Soft_Shadow, texel_x: f32, normal := TOWARD) -> f32 {
		clip := vmath.Vec4{texel_x / (SOFT_SHADOW_SIZE / 2) - 1, 0, 0.5, 1}
		return soft_shadow_visibility(shadow, clip, normal, TOWARD)
	}
	testing.expect_value(t, look(&shadow, 200), f32(1))
	testing.expect_value(t, look(&shadow, 200, -TOWARD), f32(0))

	// Something nearer the light covers texels left of 256.
	for &value, i in depth {
		value = 1 if i % SOFT_SHADOW_SIZE < 256 else 0
	}
	testing.expect_value(t, look(&shadow, 251), f32(0))
	testing.expect_value(t, look(&shadow, 256), f32(0.5))
	testing.expect_value(t, look(&shadow, 261), f32(1))
	previous: f32
	for step in 0 ..= 40 {
		visibility := look(&shadow, 251 + f32(step) / 4)
		testing.expect(t, visibility >= previous, "fades in one direction")
		previous = visibility
	}

	slice.fill(depth, 1)
	testing.expect_value(t, look(&shadow, 256), f32(0))
	testing.expect_value(t, look(&shadow, 2), f32(1)) // filter leaves the map
	testing.expect_value(t, look(&shadow, 511), f32(1))
}

// A tilted plane is the only thing in the map: it must not shadow itself.
@(test)
test_soft_shadow_plane_does_not_shadow_itself :: proc(t: ^testing.T) {
	depth := make([]f32, SOFT_SHADOW_SIZE * SOFT_SHADOW_SIZE)
	defer delete(depth)
	shadow := test_shadow(depth)
	for tilt in ([][2]f32{{0, 0}, {1, 0}, {0, -2}, {-5, 3}, {7, 7}}) {
		// World z = tilt.x * x + tilt.y * y, up to 82 degrees from the light.
		for &value, i in depth {
			x := (f32(i % SOFT_SHADOW_SIZE) + 0.5) / (SOFT_SHADOW_SIZE / 2) - 1
			y := 1 - (f32(i / SOFT_SHADOW_SIZE) + 0.5) / (SOFT_SHADOW_SIZE / 2)
			value = (tilt.x * x + tilt.y * y) * 0.5 + 0.5
		}
		normal := vmath.normalize(vmath.Vec3{-tilt.x, -tilt.y, 1})
		for i in 0 ..< 200 {
			x := f32(i) / 250 - 0.4
			y := f32(i * 7 % 200) / 250 - 0.4
			clip := vmath.Vec4{x, y, (tilt.x * x + tilt.y * y) * 0.5 + 0.5, 1}
			visibility := soft_shadow_visibility(&shadow, clip, normal, TOWARD)
			testing.expectf(t, visibility > 0.999, "tilt %v at (%v, %v): %v", tilt, x, y, visibility)
		}
	}
}
