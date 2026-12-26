package camera

import "core:math"
import "core:testing"
import "src:vmath"

@(test)
test_free_look_movement_speed_scales_with_focus :: proc(t: ^testing.T) {
	near := Camera {
		position  = {0, 0, 0.1},
		focus     = {0, 0, 0},
		has_focus = true,
	}
	testing.expect(t, abs(movement_speed(near) - 0.08) < 1e-6, "sub-unit focus speed")

	far := Camera {
		position  = {0, 0, 2},
		focus     = {0, 0, 0},
		has_focus = true,
	}
	testing.expect(t, abs(movement_speed(far) - 1.6) < 1e-6, "unit-scale focus speed")

	unfocused := Camera {
		position = {0, 0, 3.5},
	}
	testing.expect(t, abs(movement_speed(unfocused) - 2.8) < 1e-6, "origin-based speed")

	// Held-W simulation at Avocado scale: 120 steps of 1/60 s must not
	// tunnel through the focus plane (the old 2.5 u/s floor crossed the
	// 0.065 framed distance in about two frames).
	cam := Camera {
		position  = {0, 0.031, 0.065},
		focus     = {0, 0.031, 0},
		has_focus = true,
	}
	previous_z := cam.position.z
	for _ in 0 ..< 120 {
		step := movement_speed(cam) * (1.0 / 60.0)
		cam.position.z -= step
		testing.expect(t, cam.position.z < previous_z, "held W keeps approaching")
		previous_z = cam.position.z
	}
	testing.expect(t, cam.position.z > 0.005, "held W does not tunnel through subject")
}

@(test)
test_free_look_camera_from_forward :: proc(t: ^testing.T) {
	cam := from_forward({0, 0, 5}, {0, 0, -1}, 0.5, 0.1, 50)
	testing.expect_value(t, cam.yaw, f32(0))
	testing.expect_value(t, cam.pitch, f32(0))
	testing.expect_value(t, cam.focus, vmath.Vec3{0, 0, 4})
	testing.expect(t, cam.has_focus, "authored camera has focus")
	testing.expect_value(t, cam.fov_y, f32(0.5))
	testing.expect_value(t, cam.near_plane, f32(0.1))
	testing.expect_value(t, cam.far_plane, f32(50))

	left := from_forward({0, 0, 0}, {-1, 0, 0}, 0, 0, 0)
	testing.expect(t, abs(left.yaw - (-1.5707964)) < 1e-6, "forward -X yaw")

	up := from_forward({0, 0, 0}, {0, 1, 0}, 0, 0, 0)
	testing.expect(t, abs(up.pitch - 1.5707964) < 1e-6, "forward +Y pitch")
}

// Tipping the view over the top or under the bottom never jumps: forward and up
// stay perpendicular unit vectors that move no faster than the angle does.
@(test)
test_view_basis_is_continuous_through_every_pitch :: proc(t: ^testing.T) {
	STEP :: 0.005
	for yaw in ([]f32{0, 0.7, 2.5, -1.9}) {
		_, previous := direction({yaw = yaw, pitch = -math.TAU})
		for pitch := f32(-math.TAU); pitch <= math.TAU; pitch += STEP {
			forward, up := direction({yaw = yaw, pitch = pitch})
			testing.expect(t, abs(vmath.dot(forward, up)) < 1e-5, "perpendicular")
			testing.expect(t, abs(vmath.length(up) - 1) < 1e-5, "unit up")
			jump := vmath.length(up - previous)
			testing.expectf(t, jump < 1.5 * STEP, "yaw %v pitch %v: jumps %v", yaw, pitch, jump)
			previous = up
		}
	}
}
