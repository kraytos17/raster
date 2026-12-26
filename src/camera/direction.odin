package camera

import "core:math"
import "src:vmath"

DEFAULT_FOV_Y :: 1.2566371

DEFAULT_NEAR :: 0.005

DEFAULT_FAR :: 100

// Forward and up of a view turned by yaw, then tipped by pitch. Both turn
// smoothly through every angle: past straight up or down the view is upside
// down, with no jump on the way.
direction :: proc(cam: Camera) -> (direction, up: vmath.Vec3) {
	sine_yaw, cosine_yaw := math.sincos(cam.yaw)
	sine_pitch, cosine_pitch := math.sincos(cam.pitch)
	direction = {sine_yaw * cosine_pitch, sine_pitch, -cosine_yaw * cosine_pitch}
	up = {-sine_yaw * sine_pitch, cosine_pitch, cosine_yaw * sine_pitch}
	return direction, up
}
