package shadow

import "core:slice"
import "src:vmath"

// The sun when a scene names none, not normalized: callers normalize it where
// they always have.
DEFAULT_SUN_TOWARD :: vmath.Vec3{0, 3, 4}

// Fixed sun light rig (camera-independent): light view-projection matrix
// shared by serial and tiled shadow rendering.
light_view_projection :: proc(sun_toward: vmath.Vec3 = {}) -> vmath.Mat4 {
	sun :=
		vmath.length_squared(sun_toward) > 0 ? vmath.normalize(sun_toward) : vmath.normalize(DEFAULT_SUN_TOWARD)

	light_eye := vmath.Vec3{sun.x * EYE_DISTANCE, sun.y * EYE_DISTANCE, sun.z * EYE_DISTANCE}
	light_view := vmath.look_at(light_eye, {0, 0, 0}, {0, 1, 0})
	light_projection := vmath.ortho_reverse_z(
		-HALF_EXTENT,
		HALF_EXTENT,
		-HALF_EXTENT,
		HALF_EXTENT,
		NEAR,
		FAR,
	)
	return vmath.mul(light_projection, light_view)
}

// Fixed-size reverse-Z shadow map: one float per texel, cleared to far
// (0) each frame. Allocated once, never in the per-frame path.
MAP_SIZE :: 1024

Map :: struct {
	depth: []f32,
}

init :: proc(allocator := context.allocator) -> Map {
	return Map{depth = make([]f32, MAP_SIZE * MAP_SIZE, allocator)}
}

destroy :: proc(shadow: ^Map, allocator := context.allocator) {
	delete(shadow.depth, allocator)
	shadow.depth = nil
}

clear_map :: proc(shadow: ^Map) {
	slice.fill(shadow.depth, 0)
}

EYE_DISTANCE :: 30

HALF_EXTENT :: 16

NEAR :: 15

FAR :: 45

BIAS :: 0.002

SLOPE :: 0.01
