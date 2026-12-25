package shadow

import "core:slice"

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
