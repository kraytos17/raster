package camera

import "core:math"
import "src:vmath"

Camera :: struct {
	position:   vmath.Vec3,
	yaw, pitch: f32,
	focus:      vmath.Vec3,
	has_focus:  bool,
	fov_y:      f32,
	near_plane: f32,
	far_plane:  f32,
	jitter:     [2]f32, // offset of the image right and down, in pixels
}

// The lens of a camera, with the defaults where it sets none.
lens :: proc(cam: Camera) -> (fov_y, near_plane, far_plane: f32) {
	return cam.fov_y if cam.fov_y > 0 else DEFAULT_FOV_Y,
		cam.near_plane if cam.near_plane > 0 else DEFAULT_NEAR,
		cam.far_plane if cam.far_plane > 0 else DEFAULT_FAR
}

// The forward and right directions of a yaw, level with the ground.
heading :: proc(yaw: f32) -> (forward, right: vmath.Vec3) {
	s, c := math.sincos(yaw)
	return {s, 0, -c}, {c, 0, s}
}

from_forward :: proc(position, forward: vmath.Vec3, fov_y, near_plane, far_plane: f32) -> Camera {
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
// cannot be tunneled through in a few frames). Without a focus, the speed
// comes from the distance to the origin (default pose, test cameras).
movement_speed :: proc(camera: Camera) -> f32 {
	if camera.has_focus {
		return vmath.length(camera.position - camera.focus) * 0.8
	}
	return clamp(vmath.length(camera.position) * 0.8, 2.5, 20)
}
