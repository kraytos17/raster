package post

// What happens to a frame after the surfaces are drawn: ambient occlusion, bloom,
// tone mapping, anti-aliasing, accumulation and the capture that transmission reads.

import "base:runtime"
import "src:texture"

// Planes the passes keep from one frame to the next.
Buffers :: struct {
	antialiased: [dynamic]u32, // antialias output
	lumas:       [dynamic]u8, // brightness of its input
	occlusion:   Occlusion_Buffers,
	bloom:       Bloom_Buffers,
	captured:    texture.Texture, // capture_frame's copy
	allocator:   runtime.Allocator, // of the capture
}

init :: proc(buffers: ^Buffers, allocator := context.allocator) {
	buffers^ = {
		antialiased = make([dynamic]u32, allocator),
		lumas       = make([dynamic]u8, allocator),
		allocator   = allocator,
	}
}

destroy :: proc(buffers: ^Buffers) {
	delete(buffers.antialiased)
	delete(buffers.lumas)
	texture.destroy(&buffers.captured)
	occlusion_destroy(&buffers.occlusion)
	bloom_destroy(&buffers.bloom)
	buffers^ = {}
}
