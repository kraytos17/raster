package window

import "core:testing"
import cameras "src:camera"
import "src:vmath"

@(private = "file")
TICK_NS :: 16_666_667

// A steady movement is foreseen, one that ends is not carried on, and a jump is no
// movement at all.
@(test)
test_a_steady_movement_is_foreseen :: proc(t: ^testing.T) {
	motion: Motion
	camera: cameras.Camera
	now: u64 = 1_000_000_000
	SPEED :: vmath.Vec3{2, 0, -1}
	for _ in 0 ..< 30 {
		now += TICK_NS
		camera.position += SPEED / 60
		camera.yaw += 1.5 / 60
		motion_follow(&motion, camera, now)
	}
	ahead := motion_ahead(&motion, camera, 0.1)
	off := vmath.length(ahead.position - camera.position - SPEED * 0.1)
	testing.expectf(t, off < 0.01, "%v beside where it goes", off)
	testing.expectf(t, abs(ahead.yaw - camera.yaw - 0.15) < 0.005, "turned by %v", ahead.yaw)

	far := motion_ahead(&motion, camera, 60)
	testing.expect(t, far.yaw - camera.yaw < 0.5, "not far ahead")
	for _ in 0 ..< 15 {
		now += TICK_NS
		motion_follow(&motion, camera, now)
	}
	ahead = motion_ahead(&motion, camera, 0.1)
	testing.expect(t, vmath.length(ahead.position - camera.position) < 0.001, "it has stopped")

	motion = {}
	camera.position += 100
	motion_follow(&motion, camera, now + TICK_NS)
	ahead = motion_ahead(&motion, camera, 0.1)
	testing.expect_value(t, ahead.position, camera.position)
}
