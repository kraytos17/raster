package camera

import "core:math"
import "src:vmath"

Camera :: struct {
	position:   vmath.Vec3,
	yaw, pitch: f32,
	focus:      Maybe(vmath.Vec3),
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
	if focus, ok := camera.focus.?; ok {
		return vmath.length(camera.position - focus) * 0.8
	}
	return clamp(vmath.length(camera.position) * 0.8, 2.5, 20)
}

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

// Head-on camera that fits the bounds, with margin, at the given aspect.
framed :: proc(mins, maxs: vmath.Vec3, aspect: f32) -> Camera {
	center := (mins + maxs) * 0.5
	tan_half_y := f32(math.tan(DEFAULT_FOV_Y / 2))
	tan_half_x := tan_half_y * aspect
	xs := [2]f32{mins.x, maxs.x}
	ys := [2]f32{mins.y, maxs.y}
	zs := [2]f32{mins.z, maxs.z}
	dist: f32 = 0.01
	for corner_x in xs {
		for corner_y in ys {
			for corner_z in zs {
				dx := abs(corner_x - center.x)
				dy := abs(corner_y - center.y)
				dz := corner_z - center.z
				need := max(dz + dx / (0.85 * tan_half_x), dz + dy / (0.85 * tan_half_y))
				dist = max(dist, need)
			}
		}
	}
	return {position = {center.x, center.y, center.z + dist}, focus = center}
}
