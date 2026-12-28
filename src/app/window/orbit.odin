package window

// The window's camera orbits a target; input moves goals and the camera eases
// toward them.

import "core:math"
import "src:camera"
import "src:catalogue"
import "src:gltf"
import "src:vmath"

// Vertical field of view, narrower than the renderer's default so models are
// not distorted up close.
@(private)
FOV :: 0.70

@(private = "file")
EASE_RATE :: 12

// Easing rate while a drag holds the view, so that it stays under the pointer.
@(private = "file")
DRAG_EASE_RATE :: 30

// The longest step the easing takes, so that a slow frame cannot turn a small
// movement into a jump.
@(private = "file")
MAX_EASE_DT :: 1.0 / 30

// How much of the view's height or width the model spans when it is framed.
@(private)
FILL :: 0.80

// Azimuths the framing is fitted to, so that the turntable never clips.
@(private)
AZIMUTHS :: 16

// How much slower looking around turns than circling.
@(private = "file")
LOOK_SHARE :: 0.3

// Just short of straight up or down, where the heading would flip.
@(private = "file")
MAX_LOOK_PITCH :: 1.5

@(private)
Orbit_Pose :: struct {
	yaw, pitch, distance: f32,
	target:               vmath.Vec3,
}

@(private)
Orbit :: struct {
	pose, goal: Orbit_Pose,
	home:       Orbit_Pose, // what reset returns to
	radius:     f32, // of the scene, sets the zoom limits and clip planes
	aspect:     f32, // of the window it is framed for
	focused:    bool, // on a point chosen by hand, which it may get close to
	inverted:   bool, // the view was upside down when the drag began
	inside:     bool, // it starts within the model, where a turntable hits walls
}

// How far from `center` a camera looking down at `pitch` has to be for every
// vertex to stay within FILL of the view from all sides.
@(private)
fit_distance :: proc(
	submeshes: []gltf.Submesh,
	center: vmath.Vec3,
	pitch, aspect: f32,
) -> (
	distance: f32,
) {
	tan_y := math.tan(f32(FOV) / 2)
	limit := [2]f32{tan_y * aspect, tan_y} * FILL
	for k in 0 ..< AZIMUTHS {
		forward, up := orbit_basis({yaw = f32(k) * math.TAU / AZIMUTHS, pitch = pitch})
		right := vmath.cross(forward, up)
		for sub in submeshes {
			for position in sub.mesh.positions {
				offset := position - center
				x, y := vmath.dot(offset, right), vmath.dot(offset, up)
				depth := vmath.dot(offset, forward)
				distance = max(distance, abs(x) / limit.x - depth, abs(y) / limit.y - depth)
			}
		}
	}
	return distance
}

// Frames the model, centred on `center` within `radius`, as `view` has it.
@(private)
orbit_init :: proc(
	submeshes: []gltf.Submesh,
	center: vmath.Vec3,
	radius, aspect: f32,
	view := catalogue.DEFAULT_VIEW,
) -> Orbit {
	home := Orbit_Pose {
		yaw    = view.yaw,
		pitch  = view.pitch,
		target = center + vmath.Vec3{view.at.x, view.at.y, view.at.z} * radius,
	}

	inside := view.distance > 0
	if inside {
		home.distance = view.distance * radius
	} else {
		fitted := max(fit_distance(submeshes, center, view.pitch, aspect), radius * 0.45)
		home.distance = fitted / view.zoom
	}
	return {
		pose = home,
		goal = home,
		home = home,
		radius = radius,
		aspect = aspect,
		inside = inside,
	}
}

// Eases closer or further away, to show as much of the model in a window of another
// shape. Goes over every vertex twice.
@(private)
orbit_reframe :: proc(orbit: ^Orbit, submeshes: []gltf.Submesh, center: vmath.Vec3, aspect: f32) {
	former := orbit.aspect
	orbit.aspect = aspect
	if orbit.inside || former <= 0 {
		return
	}

	// Of the model as it is now, posed by its animation: only the ratio counts.
	least := orbit.radius * 0.45
	before := max(fit_distance(submeshes, center, orbit.home.pitch, former), least)
	after := max(fit_distance(submeshes, center, orbit.home.pitch, aspect), least)
	orbit.home.distance *= after / before
	orbit.goal.distance *= after / before
}

@(private)
orbit_rotate :: proc(orbit: ^Orbit, yaw, pitch: f32) {
	orbit.goal.yaw += yaw
	orbit.goal.pitch += pitch
}

// Call when a drag begins. It fixes which way round a sideways drag turns until
// the next one, even if this drag takes the view upside down.
@(private)
orbit_grab :: proc(orbit: ^Orbit) {
	orbit.inverted = math.cos(orbit.goal.pitch) < 0
}

// Within a model a drag looks around from where the camera is: circling a point would
// swing it through the walls. Zoomed out, or around a point chosen by hand, it circles.
@(private = "file")
looks_around :: proc(orbit: ^Orbit) -> bool {
	return orbit.inside && !orbit.focused && orbit.goal.distance <= orbit.home.distance
}

// Turns the model with the pointer, which moved `right` and `down`, in radians:
// what is under it follows it.
@(private)
orbit_drag :: proc(orbit: ^Orbit, right, down: f32) {
	if looks_around(orbit) {
		goal := &orbit.goal
		forward, _ := orbit_basis(goal^)
		eye := goal.target - forward * goal.distance
		goal.yaw -= right * LOOK_SHARE
		goal.pitch = clamp(goal.pitch + down * LOOK_SHARE, -MAX_LOOK_PITCH, MAX_LOOK_PITCH)
		forward, _ = orbit_basis(goal^)
		goal.target = eye + forward * goal.distance
		return
	}
	orbit_rotate(orbit, -right if orbit.inverted else right, -down)
}

@(private = "file")
closest :: proc(orbit: ^Orbit) -> f32 {
	if orbit.focused {
		return orbit.radius * 0.05
	}
	return min(orbit.radius * 0.45, orbit.home.distance * 0.5)
}

// Turns around `point` from now on, which is `depth` ahead of the camera: it moves to the
// middle of the view and stays as large.
@(private)
orbit_focus :: proc(orbit: ^Orbit, point: vmath.Vec3, depth: f32) {
	orbit.focused = true
	orbit.goal.target = point
	orbit.goal.distance = max(depth, closest(orbit))
}

// Turns around the whole model again, seen from the same side.
@(private)
orbit_unfocus :: proc(orbit: ^Orbit) {
	orbit.focused = false
	orbit.goal.target = orbit.home.target
	orbit.goal.distance = orbit.home.distance
}

@(private)
orbit_zoom :: proc(orbit: ^Orbit, steps: f32) {
	orbit.goal.distance = clamp(
		orbit.goal.distance * math.pow(0.88, steps),
		closest(orbit),
		max(orbit.radius * 4, orbit.home.distance * 4),
	)
}

// Slides the target with the view; `dx` and `dy` are fractions of its height.
@(private)
orbit_pan :: proc(orbit: ^Orbit, dx, dy: f32) {
	forward, up := orbit_basis(orbit.goal)
	right := vmath.cross(forward, up)
	extent := orbit.goal.distance * 2 * math.tan(f32(FOV) / 2)
	orbit.goal.target += (up * dy - right * dx) * extent
}

@(private)
orbit_reset :: proc(orbit: ^Orbit) {
	// The shortest way round.
	yaw_turns := math.round((orbit.pose.yaw - orbit.home.yaw) / math.TAU)
	pitch_turns := math.round((orbit.pose.pitch - orbit.home.pitch) / math.TAU)
	orbit.goal, orbit.focused = orbit.home, false
	orbit.goal.yaw += yaw_turns * math.TAU
	orbit.goal.pitch += pitch_turns * math.TAU
}

// Eases toward the goal; false once there.
@(private)
orbit_step :: proc(orbit: ^Orbit, dt: f32, dragging := false) -> bool {
	pose, goal := &orbit.pose, orbit.goal
	offset := goal.target - pose.target
	if abs(goal.yaw - pose.yaw) < 5e-4 &&
	   abs(goal.pitch - pose.pitch) < 5e-4 &&
	   abs(goal.distance - pose.distance) < orbit.radius * 1e-3 &&
	   vmath.length(offset) < orbit.radius * 1e-3 {
		moved := pose^ != goal
		pose^ = goal
		return moved
	}

	rate := f32(DRAG_EASE_RATE if dragging else EASE_RATE)
	k := 1 - math.exp(-rate * min(dt, MAX_EASE_DT))
	pose.yaw += (goal.yaw - pose.yaw) * k
	pose.pitch += (goal.pitch - pose.pitch) * k
	pose.distance += (goal.distance - pose.distance) * k
	pose.target += offset * k
	return true
}

@(private = "file")
orbit_basis :: proc(pose: Orbit_Pose) -> (forward, up: vmath.Vec3) {
	return camera.direction({yaw = pose.yaw, pitch = pose.pitch})
}

@(private)
orbit_camera :: proc(orbit: Orbit) -> camera.Camera {
	forward, _ := orbit_basis(orbit.pose)
	return {
		position = orbit.pose.target - forward * orbit.pose.distance,
		yaw = orbit.pose.yaw,
		pitch = orbit.pose.pitch,
		focus = orbit.pose.target,
		has_focus = true,
		fov_y = FOV,
		near_plane = max(orbit.pose.distance - orbit.radius * 1.5, orbit.radius * 0.02),
		far_plane = orbit.pose.distance + orbit.radius * 12,
	}
}
