package nav

// The free camera: flies anywhere, into and through the model, where the orbit
// camera circles it.

import "core:math"
import cameras "src:camera"
import "src:vmath"

@(private = "file")
LOOK_SPEED :: 0.0025 // radians per pixel of mouse motion

// Just short of straight up or down, where the heading would flip.
@(private = "file")
MAX_PITCH :: 1.5

// How fast a flight gets up to speed and comes to rest, per second.
@(private = "file")
EASE_RATE :: 10

// How much faster it is with Shift held.
FLY_BOOST :: 4

// What a step of the wheel changes the speed by.
@(private = "file")
SPEED_STEP :: 1.25

@(private = "file")
MOST_SPEED :: 16

// The free camera in flight.
Flight :: struct {
	camera:   cameras.Camera,
	velocity: vmath.Vec3,
	looked:   bool, // the mouse turned it since the last frame
}

Fly_Key :: enum {
	Forward,
	Back,
	Left,
	Right,
	Down,
	Up,
}

// Turns with the mouse: right looks right, forward looks up.
fly_look :: proc(camera: ^cameras.Camera, dx, dy: f32) {
	camera.yaw += dx * LOOK_SPEED
	camera.pitch = clamp(camera.pitch - dy * LOOK_SPEED, -MAX_PITCH, MAX_PITCH)
}

// `speed` after the wheel turned by `steps`.
fly_speed :: proc(speed, steps: f32) -> f32 {
	return clamp(speed * math.pow(SPEED_STEP, steps), 1.0 / MOST_SPEED, MOST_SPEED)
}

// Moves for `dt` seconds, level with the ground: looking down does not sink.
// `velocity` eases toward `speed` in the direction of the keys, the same however the
// time is cut into frames. False once at rest.
fly_move :: proc(
	camera: ^cameras.Camera,
	velocity: ^vmath.Vec3,
	keys: bit_set[Fly_Key],
	speed, dt: f32,
) -> bool {
	forward, right := cameras.heading(camera.yaw)
	goal: vmath.Vec3
	if .Forward in keys {
		goal += forward
	}
	if .Back in keys {
		goal -= forward
	}
	if .Right in keys {
		goal += right
	}
	if .Left in keys {
		goal -= right
	}
	if .Up in keys {
		goal.y += 1
	}
	if .Down in keys {
		goal.y -= 1
	}
	if goal != {} {
		goal = vmath.normalize(goal) * speed
	} else if vmath.length(velocity^) < speed * 2e-3 {
		velocity^ = {}
		return false
	}

	left := math.exp(-EASE_RATE * dt)
	lag := velocity^ - goal
	camera.position += goal * dt + lag * ((1 - left) / EASE_RATE)
	velocity^ = goal + lag * left
	return true
}

// Clip planes that hold the whole scene from where the camera is.
fly_planes :: proc(camera: ^cameras.Camera, center: vmath.Vec3, radius: f32) {
	distance := vmath.length(camera.position - center)
	camera.near_plane = max(distance - radius * 1.5, radius * 0.02)
	camera.far_plane = distance + radius * 12
}
