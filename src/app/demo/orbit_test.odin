package demo

import "core:math"
import "core:testing"
import "src:camera"
import "src:gltf"
import "src:vmath"

// Every vertex stays within FILL of the view from all sides, and the fit is
// tight: from some side a vertex reaches it.
@(test)
test_fit_distance_fills_the_view_without_clipping :: proc(t: ^testing.T) {
	half := vmath.Vec3{1, 0.5, 2}
	center := vmath.Vec3{3, -1, 0.5}
	sub: gltf.Submesh
	defer delete(sub.mesh.positions)
	for i in 0 ..< 8 {
		sign := vmath.Vec3{f32(i & 1), f32(i >> 1 & 1), f32(i >> 2 & 1)} * 2 - 1
		append(&sub.mesh.positions, center + sign * half)
	}

	PITCH :: -0.22
	for aspect in ([]f32{16.0 / 9, 3.0 / 4}) {
		distance := fit_distance({sub}, center, PITCH, aspect)
		widest: f32
		for k in 0 ..< AZIMUTHS {
			orbit := Orbit {
				pose = {
					yaw = f32(k) * math.TAU / AZIMUTHS,
					pitch = PITCH,
					distance = distance,
					target = center,
				},
				radius = vmath.length(half),
			}
			view := orbit_camera(orbit)
			direction, up := camera.direction(view)
			to_clip := vmath.mul(
				vmath.perspective_reverse_z(view.fov_y, aspect, view.near_plane, view.far_plane),
				vmath.look_at(view.position, view.position + direction, up),
			)
			for position in sub.mesh.positions {
				clip := vmath.mul(to_clip, vmath.Vec4{position.x, position.y, position.z, 1})
				testing.expect(t, clip.w > 0, "in front of the camera")
				widest = max(widest, abs(clip.x / clip.w), abs(clip.y / clip.w))
			}
		}

		testing.expectf(t, widest <= FILL + 1e-3, "aspect %v: clips at %v", aspect, widest)
		testing.expectf(t, widest >= FILL - 0.01, "aspect %v: only fills %v", aspect, widest)
	}
}

// A sideways drag moves the model the same way on screen whether the view is
// upright or has been tipped over.
@(test)
test_drag_keeps_its_direction_upside_down :: proc(t: ^testing.T) {
	sideways :: proc(pitch: f32) -> f32 {
		orbit := Orbit {
			pose = {pitch = pitch, distance = 3},
			goal = {pitch = pitch, distance = 3},
			radius = 1,
		}
		orbit_grab(&orbit)
		before := orbit_camera(orbit)
		forward, up := camera.direction(before)
		orbit_drag(&orbit, 0.1, 0)
		orbit.pose = orbit.goal
		return vmath.dot(orbit_camera(orbit).position - before.position, vmath.cross(forward, up))
	}

	upright := sideways(0.3)
	inverted := sideways(math.PI - 0.3)
	testing.expectf(t, upright * inverted > 0, "upright %v, inverted %v", upright, inverted)
}
