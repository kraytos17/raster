package window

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

@(private)
Fly_Key :: enum {
	Forward,
	Back,
	Left,
	Right,
	Down,
	Up,
}

// Turns with the mouse: right looks right, forward looks up.
@(private)
fly_look :: proc(camera: ^cameras.Camera, dx, dy: f32) {
	camera.yaw += dx * LOOK_SPEED
	camera.pitch = clamp(camera.pitch - dy * LOOK_SPEED, -MAX_PITCH, MAX_PITCH)
}

// Moves for `dt` seconds, level with the ground: looking down does not sink.
// The speed follows the size of the scene, so that it is the same everywhere
// in it.
@(private)
fly_move :: proc(camera: ^cameras.Camera, keys: bit_set[Fly_Key], radius, dt: f32) {
	s, c := math.sincos(camera.yaw)
	forward := vmath.Vec3{s, 0, -c}
	right := vmath.Vec3{c, 0, s}
	step := radius * dt
	if .Forward in keys {
		camera.position += forward * step
	}
	if .Back in keys {
		camera.position -= forward * step
	}
	if .Right in keys {
		camera.position += right * step
	}
	if .Left in keys {
		camera.position -= right * step
	}
	if .Up in keys {
		camera.position.y += step
	}
	if .Down in keys {
		camera.position.y -= step
	}
}

// Clip planes that hold the whole scene from where the camera is.
@(private)
fly_planes :: proc(camera: ^cameras.Camera, center: vmath.Vec3, radius: f32) {
	distance := vmath.length(camera.position - center)
	camera.near_plane = max(distance - radius * 1.5, radius * 0.02)
	camera.far_plane = distance + radius * 12
}
