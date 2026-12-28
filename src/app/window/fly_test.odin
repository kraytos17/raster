package window

import "core:math"
import "core:testing"
import cameras "src:camera"
import "src:vmath"

// Movement follows the heading and stays level, whatever the pitch, and is as fast
// with several keys as with one.
@(test)
test_fly_move_follows_the_heading :: proc(t: ^testing.T) {
	Case :: struct {
		keys: bit_set[Fly_Key],
		want: vmath.Vec3,
	}
	cases := []Case {
		{{.Forward}, {1, 0, 0}},
		{{.Back}, {-1, 0, 0}},
		{{.Right, .Up}, {0, math.SQRT_TWO / 2, math.SQRT_TWO / 2}},
		{{.Left, .Down}, {0, -math.SQRT_TWO / 2, -math.SQRT_TWO / 2}},
		{{.Left, .Right}, {}},
	}
	for c in cases {
		camera := cameras.Camera {
			yaw   = math.PI / 2,
			pitch = -1,
		}
		velocity: vmath.Vec3
		moved := fly_move(&camera, &velocity, c.keys, 4, 5)
		testing.expect_value(t, moved, c.want != {})
		off := vmath.length(velocity - c.want * 4)
		testing.expectf(t, off < 1e-4, "%v: %v, want %v", c.keys, velocity, c.want)
	}
}

// It starts and stops gradually, gets as far at any frame rate, and comes to rest.
@(test)
test_flight_eases_the_same_at_any_frame_rate :: proc(t: ^testing.T) {
	fly :: proc(frames: int) -> (camera: cameras.Camera, velocity: vmath.Vec3) {
		for _ in 0 ..< frames {
			fly_move(&camera, &velocity, {.Forward}, 1, 0.5 / f32(frames))
		}
		return camera, velocity
	}
	slow, slow_velocity := fly(5)
	fast, _ := fly(100)
	testing.expectf(
		t,
		vmath.length(slow.position - fast.position) < 1e-4,
		"%v and %v",
		slow.position,
		fast.position,
	)

	_, early := fly(1)
	testing.expect(t, vmath.length(early) < 1, "not at full speed at once")
	camera, velocity := slow, slow_velocity
	testing.expect(t, fly_move(&camera, &velocity, {}, 1, 0.01), "glides on")
	for _ in 0 ..< 100 {
		fly_move(&camera, &velocity, {}, 1, 0.01)
	}
	testing.expect(t, !fly_move(&camera, &velocity, {}, 1, 0.01), "at rest")
	testing.expect_value(t, velocity, vmath.Vec3{})
}

@(test)
test_flying_speed_stays_in_bounds :: proc(t: ^testing.T) {
	testing.expect(t, fly_speed(1, 1) > 1 && fly_speed(1, -1) < 1, "up is faster")
	testing.expect(t, fly_speed(1, 1000) == fly_speed(1, 2000), "most")
	testing.expect(t, fly_speed(1, -1000) > 0, "least")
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
