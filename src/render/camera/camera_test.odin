package camera

import "core:testing"
import "src:vmath"

@(test)
test_free_look_movement_speed_scales_with_focus :: proc(t: ^testing.T) {
	near := FREE_LOOK_CAMERA {
		position  = {0, 0, 0.1},
		focus     = {0, 0, 0},
		has_focus = true,
	}
	testing.expect(t, abs(free_look_movement_speed(near) - 0.08) < 1e-6, "sub-unit focus speed")

	far := FREE_LOOK_CAMERA {
		position  = {0, 0, 2},
		focus     = {0, 0, 0},
		has_focus = true,
	}
	testing.expect(t, abs(free_look_movement_speed(far) - 1.6) < 1e-6, "unit-scale focus speed")

	legacy := FREE_LOOK_CAMERA {
		position = {0, 0, 3.5},
	}
	testing.expect(t, abs(free_look_movement_speed(legacy) - 2.8) < 1e-6, "legacy clamp unchanged")

	// Held-W simulation at Avocado scale: 120 steps of 1/60 s must not
	// tunnel through the focus plane (the old 2.5 u/s floor crossed the
	// 0.065 framed distance in about two frames).
	cam := FREE_LOOK_CAMERA {
		position  = {0, 0.031, 0.065},
		focus     = {0, 0.031, 0},
		has_focus = true,
	}
	previous_z := cam.position.z
	for _ in 0 ..< 120 {
		step := free_look_movement_speed(cam) * (1.0 / 60.0)
		cam.position.z -= step
		testing.expect(t, cam.position.z < previous_z, "held W keeps approaching")
		previous_z = cam.position.z
	}
	testing.expect(t, cam.position.z > 0.005, "held W does not tunnel through subject")
}

@(test)
test_free_look_camera_from_forward :: proc(t: ^testing.T) {
	cam := free_look_camera_from_forward({0, 0, 5}, {0, 0, -1}, 0.5, 0.1, 50)
	testing.expect_value(t, cam.yaw, f32(0))
	testing.expect_value(t, cam.pitch, f32(0))
	testing.expect_value(t, cam.focus, vmath.Vec3{0, 0, 4})
	testing.expect(t, cam.has_focus, "authored camera has focus")
	testing.expect_value(t, cam.fov_y, f32(0.5))
	testing.expect_value(t, cam.near_plane, f32(0.1))
	testing.expect_value(t, cam.far_plane, f32(50))

	left := free_look_camera_from_forward({0, 0, 0}, {-1, 0, 0}, 0, 0, 0)
	testing.expect(t, abs(left.yaw - (-1.5707964)) < 1e-6, "forward -X yaw")

	up := free_look_camera_from_forward({0, 0, 0}, {0, 1, 0}, 0, 0, 0)
	testing.expect(t, abs(up.pitch - 1.5707964) < 1e-6, "forward +Y pitch")
}
