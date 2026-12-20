package camera

import "core:math"
import "src:vmath"

FREE_LOOK_CAMERA :: struct {
	position:   vmath.Vec3,
	yaw, pitch: f32,
	focus:      vmath.Vec3,
	has_focus:  bool,
	fov_y:      f32,
	near_plane: f32,
	far_plane:  f32,
}

free_look_camera_from_forward :: proc(
	position, forward: vmath.Vec3,
	fov_y, near_plane, far_plane: f32,
) -> FREE_LOOK_CAMERA {
	return {
		position = position,
		yaw = math.atan2(forward.x, -forward.z),
		pitch = math.asin(clamp(forward.y, -1, 1)),
		focus = position + forward,
		has_focus = true,
		fov_y = fov_y,
		near_plane = near_plane,
		far_plane = far_plane,
	}
}

// Movement speed. With a focus point (framed cameras), speed is proportional
// to the distance to the subject, so a frame's step is always a small
// fraction of the remaining distance at any model scale (sub-unit models
// cannot be tunneled through in a few frames). Without a focus, the legacy
// origin-based clamp applies (curated default pose, test cameras).
free_look_movement_speed :: proc(camera: FREE_LOOK_CAMERA) -> f32 {
	if camera.has_focus {
		return vmath.length(camera.position - camera.focus) * 0.8
	}
	return clamp(vmath.length(camera.position) * 0.8, 2.5, 20)
}
