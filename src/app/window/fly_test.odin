package window

import "core:math"
import "core:testing"
import cameras "src:camera"
import "src:vmath"

// Movement follows the heading and stays level, whatever the pitch.
@(test)
test_fly_move_follows_the_heading :: proc(t: ^testing.T) {
	camera := cameras.Camera {
		yaw   = math.PI / 2,
		pitch = -1,
	}
	fly_move(&camera, {.Forward}, 4, 0.5)
	testing.expectf(t, vmath.length(camera.position - {2, 0, 0}) < 1e-5, "%v", camera.position)
	fly_move(&camera, {.Right, .Up}, 4, 0.5)
	testing.expectf(t, vmath.length(camera.position - {2, 2, 2}) < 1e-5, "%v", camera.position)
	fly_move(&camera, {.Back, .Left, .Down}, 4, 0.5)
	testing.expectf(t, vmath.length(camera.position) < 1e-5, "%v", camera.position)
}

@(test)
test_fly_look_stops_short_of_vertical :: proc(t: ^testing.T) {
	camera: cameras.Camera
	fly_look(&camera, 0, -100_000)
	testing.expectf(t, camera.pitch > 1.4 && camera.pitch < math.PI / 2, "%v", camera.pitch)
	fly_look(&camera, 0, 100_000)
	testing.expectf(t, camera.pitch < -1.4 && camera.pitch > -math.PI / 2, "%v", camera.pitch)
}

// Inside the scene the near plane stays in front of the camera, and the far
// plane beyond the scene.
@(test)
test_fly_planes_hold_the_scene :: proc(t: ^testing.T) {
	camera: cameras.Camera
	for x in ([]f32{0, 1, 50}) {
		camera.position = {x, 0, 0}
		fly_planes(&camera, {}, 2)
		testing.expectf(t, camera.near_plane > 0, "at %v: near %v", x, camera.near_plane)
		testing.expectf(t, camera.far_plane > x + 2, "at %v: far %v", x, camera.far_plane)
	}
}
