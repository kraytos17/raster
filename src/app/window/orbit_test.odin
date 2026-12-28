package window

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

// The near side of the model follows the pointer: right when it moves right,
// down when it moves down, also with the view tipped over.
@(test)
test_drag_moves_the_model_with_the_pointer :: proc(t: ^testing.T) {
	for pitch in ([]f32{0, -0.3, math.PI - 0.3}) {
		orbit := Orbit {
			pose = {pitch = pitch, distance = 3},
			goal = {pitch = pitch, distance = 3},
			radius = 1,
		}
		orbit_grab(&orbit)
		// The point of a unit ball that faces the camera.
		near := vmath.normalize(orbit_camera(orbit).position)
		on_screen :: proc(orbit: Orbit, point: vmath.Vec3) -> [2]f32 {
			forward, up := camera.direction(orbit_camera(orbit))
			return {vmath.dot(point, vmath.cross(forward, up)), vmath.dot(point, up)}
		}

		sideways := orbit
		orbit_drag(&sideways, 0.1, 0)
		sideways.pose = sideways.goal
		at := on_screen(sideways, near)
		testing.expectf(t, at.x > 0.05, "pitch %v: drag right moved it by %v", pitch, at)

		downward := orbit
		orbit_drag(&downward, 0, 0.1)
		downward.pose = downward.goal
		at = on_screen(downward, near)
		testing.expectf(t, at.y < -0.05, "pitch %v: drag down moved it by %v", pitch, at)
	}
}

// Within a building a drag leaves the camera where it is, and what is ahead follows the
// pointer. Zoomed out, the drag circles the building.
@(test)
test_a_drag_inside_looks_around :: proc(t: ^testing.T) {
	home := Orbit_Pose {
		yaw      = 0.7,
		pitch    = 0.1,
		distance = 8,
		target   = {1, 2, 3},
	}
	orbit := Orbit {
		pose   = home,
		goal   = home,
		home   = home,
		radius = 18,
		inside = true,
	}
	before := orbit_camera(orbit)
	forward, up := camera.direction(before)
	ahead := before.position + forward * 5
	for _ in 0 ..< 20 {
		orbit_drag(&orbit, 0.05, 0.02)
	}
	orbit.pose = orbit.goal
	after := orbit_camera(orbit)
	testing.expect(t, vmath.length(after.position - before.position) < 1e-3, "it stays")
	seen := ahead - after.position
	forward, up = camera.direction(after)
	testing.expect(t, vmath.dot(seen, vmath.cross(forward, up)) > 0.5, "what is ahead goes right")
	testing.expect(t, vmath.dot(seen, up) < -0.2, "and down")

	orbit.goal.distance = 20
	orbit.pose = orbit.goal
	before = orbit_camera(orbit)
	orbit_drag(&orbit, 0.5, 0)
	orbit.pose = orbit.goal
	testing.expect(t, vmath.length(orbit_camera(orbit).position - before.position) > 1, "circles")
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

// A window made narrow and wide again shows what one opened that way does, and a zoom
// by hand is kept.
@(test)
test_reframing_follows_the_shape_of_the_window :: proc(t: ^testing.T) {
	sub: gltf.Submesh
	defer delete(sub.mesh.positions)
	append(&sub.mesh.positions, vmath.Vec3{-2, 0, 0}, vmath.Vec3{2, 0, 0}, vmath.Vec3{0, 1, 0})
	wide := orbit_init({sub}, {}, 2, 1.6)
	narrow := orbit_init({sub}, {}, 2, 0.5)
	testing.expect(t, narrow.home.distance > 1.5 * wide.home.distance, "further away")

	orbit := wide
	orbit.goal.distance *= 0.5
	orbit_reframe(&orbit, {sub}, {}, 0.5)
	testing.expect_value(t, orbit.pose, wide.pose) // it eases there
	near :: proc(a, b: f32) -> bool {
		return abs(a / b - 1) < 1e-4
	}
	testing.expect(t, near(orbit.home.distance, narrow.home.distance), "home")
	testing.expect(t, near(orbit.goal.distance, narrow.home.distance * 0.5), "zoom kept")
	orbit_reframe(&orbit, {sub}, {}, 1.6)
	testing.expect(t, near(orbit.home.distance, wide.home.distance), "and back")

	inside := orbit_init({sub}, {}, 2, 1.6, {zoom = 1, distance = 0.4})
	before := inside.goal
	orbit_reframe(&inside, {sub}, {}, 0.5)
	testing.expect_value(t, inside.goal, before)
}

@(private = "file")
test_orbit :: proc() -> Orbit {
	home := Orbit_Pose {
		yaw      = -0.5,
		pitch    = -0.2,
		distance = 4,
	}
	return {pose = home, goal = home, home = home, radius = 1}
}

@(test)
test_zoom_stops_at_both_ends :: proc(t: ^testing.T) {
	orbit := test_orbit()
	orbit_zoom(&orbit, 1)
	testing.expect(t, orbit.goal.distance < orbit.home.distance, "forward comes closer")

	orbit_zoom(&orbit, 100)
	near := orbit.goal.distance
	testing.expectf(t, near > 0.2, "inside the model: %v", near)
	orbit_zoom(&orbit, 1)
	testing.expect_value(t, orbit.goal.distance, near)

	orbit_zoom(&orbit, -100)
	testing.expect_value(t, orbit.goal.distance, orbit.home.distance * 4)
}

// Reset does not unwind the turns made so far.
@(test)
test_reset_takes_the_shortest_way_home :: proc(t: ^testing.T) {
	orbit := test_orbit()
	orbit.pose.yaw += 3 * math.TAU + 1
	orbit.pose.pitch -= 2 * math.TAU - 0.5
	orbit.pose.distance = 9
	orbit.pose.target = {1, 2, 3}
	orbit_reset(&orbit)

	testing.expect(t, abs(orbit.goal.yaw - orbit.pose.yaw) <= math.PI, "yaw")
	testing.expect(t, abs(orbit.goal.pitch - orbit.pose.pitch) <= math.PI, "pitch")
	off := math.remainder(orbit.goal.yaw - orbit.home.yaw, f32(math.TAU))
	testing.expectf(t, abs(off) < 1e-3, "same view as home, off by %v", off)
	testing.expect_value(t, orbit.goal.distance, orbit.home.distance)
	testing.expect_value(t, orbit.goal.target, orbit.home.target)
}

@(test)
test_easing_arrives_at_the_goal_and_stops :: proc(t: ^testing.T) {
	orbit := test_orbit()
	testing.expect(t, !orbit_step(&orbit, 0.016), "at rest")
	orbit_rotate(&orbit, 1, 0.3)
	orbit_zoom(&orbit, -2)

	steps := 0
	for steps < 500 && orbit_step(&orbit, 0.016) {
		steps += 1
		testing.expect(t, orbit.pose.yaw <= orbit.goal.yaw, "no overshoot")
	}
	testing.expectf(t, steps > 1 && steps < 500, "%d steps", steps)
	testing.expect_value(t, orbit.pose, orbit.goal)
}

// A stalled frame moves no further than a slow one, and a drag keeps up.
@(test)
test_easing_step_is_bounded_and_faster_while_dragging :: proc(t: ^testing.T) {
	moved :: proc(dt: f32, dragging: bool) -> f32 {
		orbit := test_orbit()
		orbit_rotate(&orbit, 1, 0)
		orbit_step(&orbit, dt, dragging)
		return orbit.pose.yaw - orbit.home.yaw
	}
	testing.expect_value(t, moved(10, false), moved(1.0 / 30, false))
	testing.expect(t, moved(10, false) < 0.9, "not a jump to the goal")
	testing.expect(t, moved(0.016, true) > moved(0.016, false), "drag follows the pointer")
}

@(test)
test_pan_moves_the_target_in_the_view_plane :: proc(t: ^testing.T) {
	orbit := test_orbit()
	forward, up := camera.direction(orbit_camera(orbit))
	right := vmath.cross(forward, up)
	orbit_pan(&orbit, 0.1, 0)
	moved := orbit.goal.target
	testing.expect(t, vmath.dot(moved, right) < 0, "drag right, look left")
	testing.expect(t, abs(vmath.dot(moved, up)) < 1e-5, "no vertical move")
	testing.expect(t, abs(vmath.dot(moved, forward)) < 1e-5, "no depth move")

	orbit = test_orbit()
	orbit_pan(&orbit, 0, 0.1)
	testing.expect(t, vmath.dot(orbit.goal.target, up) > 0, "drag down, look up")
}
