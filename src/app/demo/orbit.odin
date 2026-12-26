package demo

// The demo's camera orbits a target; input moves goals and the camera eases
// toward them.

import "core:math"
import "src:camera"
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
	inverted:   bool, // the view was upside down when the drag began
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

// Frames the model, centred on `center` within `radius`, from slightly above
// and aside.
@(private)
orbit_init :: proc(submeshes: []gltf.Submesh, center: vmath.Vec3, radius, aspect: f32) -> Orbit {
	PITCH :: -0.22
	home := Orbit_Pose {
		yaw      = -0.55,
		pitch    = PITCH,
		distance = max(fit_distance(submeshes, center, PITCH, aspect), radius * 0.45),
		target   = center,
	}

	start := home
	// Swing in from a little further round and out.
	start.yaw -= 0.6
	start.distance *= 1.35
	return {pose = start, goal = home, home = home, radius = radius}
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

// Turns the model with the pointer: `yaw` and `pitch` are what an upright view
// would turn by.
@(private)
orbit_drag :: proc(orbit: ^Orbit, yaw, pitch: f32) {
	orbit_rotate(orbit, -yaw if orbit.inverted else yaw, pitch)
}

@(private)
orbit_zoom :: proc(orbit: ^Orbit, steps: f32) {
	orbit.goal.distance = clamp(
		orbit.goal.distance * math.pow(0.88, steps),
		orbit.radius * 0.45,
		orbit.home.distance * 4,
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
	orbit.goal = orbit.home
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
