package backdrop

import "core:math"
import "core:testing"
import "src:camera"

@(test)
test_display_to_hdr_table_matches_the_curve :: proc(t: ^testing.T) {
	worst: f32
	for i in 0 ..= 4000 {
		v := f32(i) / 4000 * 0.98
		exact := hdr_exact(v)
		got := hdr_from_display({v, v, v}).x
		worst = max(worst, abs(got - exact) / max(exact, 0.01))
	}
	testing.expectf(t, worst < 0.002, "off by %v of the value", worst)
}

// Orbiting a model that stands on the floor: the floor is whole in the usual
// views, gone from underneath and upside down, and never changes in a jump.
@(test)
test_floor_fades_smoothly_around_an_orbit :: proc(t: ^testing.T) {
	ground := Ground {
		center = {0, 1, 0},
		radius = 1.5,
		height = 0,
	}
	strength :: proc(ground: ^Ground, pitch: f32) -> f32 {
		forward, up := camera.direction({pitch = pitch})
		return floor_strength(ground.center - forward * 5, up, ground)
	}

	testing.expect_value(t, strength(&ground, -0.22), f32(1))
	testing.expect_value(t, strength(&ground, -math.PI / 2), f32(1))
	testing.expect_value(t, strength(&ground, 0.6), f32(0))
	testing.expect_value(t, strength(&ground, -2.4), f32(0))

	STEP :: 0.005
	previous := strength(&ground, -math.PI)
	for pitch := f32(-math.PI); pitch <= math.PI; pitch += STEP {
		current := strength(&ground, pitch)
		testing.expectf(
			t,
			abs(current - previous) < 0.05,
			"pitch %v: %v to %v",
			pitch,
			previous,
			current,
		)
		previous = current
	}
}
