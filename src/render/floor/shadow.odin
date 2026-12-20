package floor

import "core:slice"

// Fixed-size reverse-Z shadow map: one float per texel, cleared to far
// (0) each frame. Allocated once, never in the per-frame path.
SHADOW_MAP_SIZE :: 1024

Shadow_Map :: struct {
	depth: []f32,
}

shadow_map_init :: proc(allocator := context.allocator) -> Shadow_Map {
	return Shadow_Map{depth = make([]f32, SHADOW_MAP_SIZE * SHADOW_MAP_SIZE, allocator)}
}

shadow_map_destroy :: proc(shadow: ^Shadow_Map, allocator := context.allocator) {
	delete(shadow.depth, allocator)
	shadow.depth = nil
}

shadow_map_clear :: proc(shadow: ^Shadow_Map) {
	slice.fill(shadow.depth, 0)
}

SHADOW_EYE_DISTANCE :: 30
SHADOW_HALF_EXTENT :: 16
SHADOW_NEAR :: 15
SHADOW_FAR :: 45
SHADOW_BIAS :: 0.002
SHADOW_SLOPE :: 0.01
