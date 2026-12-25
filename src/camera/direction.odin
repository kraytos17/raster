package camera

import "core:math"
import "src:vmath"

DEFAULT_FOV_Y :: 1.2566371

DEFAULT_NEAR :: 0.005

DEFAULT_FAR :: 100

// Free-look view: forward from yaw/pitch, camera up flips near vertical.
direction :: proc(cam: Camera) -> (direction, up: vmath.Vec3) {
	cosine_pitch := math.cos(cam.pitch)
	direction = {
		math.sin(cam.yaw) * cosine_pitch,
		math.sin(cam.pitch),
		-math.cos(cam.yaw) * cosine_pitch,
	}

	up = abs(direction.y) > 0.99 ? {0, 0, 1} : {0, 1, 0}
	return direction, up
}
