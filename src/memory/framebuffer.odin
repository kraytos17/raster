package memory

import "base:intrinsics"
import "core:mem"
import "core:slice"

CACHE_LINE_SIZE :: 64
TILE_SIZE :: 16

Framebuffer_Error :: enum {
	None,
	Invalid_Dimensions,
	Out_Of_Memory,
}

Framebuffer :: struct {
	width, height: int,
	color:         []u32, // row-major 0xAARRGGBB, 64-byte aligned
	depth:         []f32, // row-major, 64-byte aligned
	allocator:     mem.Allocator,
}

@(private)
alloc_aligned :: proc($T: typeid, count: int, allocator: mem.Allocator) -> ([]T, bool) {
	size, overflowed := intrinsics.overflow_mul(count, size_of(T))
	if overflowed {
		return nil, false
	}

	bytes, err := mem.alloc_bytes(size, CACHE_LINE_SIZE, allocator)
	if err != nil {
		return nil, false
	}
	return ([^]T)(raw_data(bytes))[:count], true
}

@(private)
alloc_filled_planes :: proc(pixel_count: int, allocator: mem.Allocator) -> ([]u32, []f32, bool) {
	color, color_ok := alloc_aligned(u32, pixel_count, allocator)
	if !color_ok {
		return nil, nil, false
	}

	depth, depth_ok := alloc_aligned(f32, pixel_count, allocator)
	if !depth_ok {
		mem.free(raw_data(color), allocator)
		return nil, nil, false
	}

	slice.fill(color, u32(0xFF000000))
	slice.fill(depth, f32(0))
	return color, depth, true
}

framebuffer_init :: proc(
	width, height: int,
	allocator := context.allocator,
) -> (
	fb: Framebuffer,
	err: Framebuffer_Error,
) {
	if width <= 0 || height <= 0 {
		return {}, .Invalid_Dimensions
	}
	if height > max(int) / width {
		return {}, .Invalid_Dimensions
	}

	color, depth, ok := alloc_filled_planes(width * height, allocator)
	if !ok {
		return {}, .Out_Of_Memory
	}
	return Framebuffer {
			width = width,
			height = height,
			color = color,
			depth = depth,
			allocator = allocator,
		},
		.None
}

framebuffer_destroy :: proc(fb: ^Framebuffer) {
	if fb.color != nil {
		mem.free(raw_data(fb.color), fb.allocator)
		fb.color = nil
	}
	if fb.depth != nil {
		mem.free(raw_data(fb.depth), fb.allocator)
		fb.depth = nil
	}

	fb.width = 0
	fb.height = 0
}

framebuffer_resize :: proc(fb: ^Framebuffer, new_width, new_height: int) -> Framebuffer_Error {
	if new_width <= 0 || new_height <= 0 {
		return .None
	}
	if new_height > max(int) / new_width {
		return .Invalid_Dimensions
	}

	color, depth, ok := alloc_filled_planes(new_width * new_height, fb.allocator)
	if !ok {
		return .Out_Of_Memory
	}

	framebuffer_destroy(fb)
	fb.width = new_width
	fb.height = new_height
	fb.color = color
	fb.depth = depth
	return .None
}

// Clears one 16x16 tile; out-of-extent tiles are ignored.
clear_tile :: proc(
	fb: ^Framebuffer,
	tile_x, tile_y: int,
	clear_color: u32 = 0xFF181820,
	clear_depth: f32 = 0,
) {
	if tile_x > fb.width / TILE_SIZE || tile_y > fb.height / TILE_SIZE {
		return
	}

	start_x := tile_x * TILE_SIZE
	start_y := tile_y * TILE_SIZE
	if start_x >= fb.width || start_y >= fb.height {
		return
	}

	end_x := min(start_x + TILE_SIZE, fb.width)
	end_y := min(start_y + TILE_SIZE, fb.height)
	for y in start_y ..< end_y {
		row := y * fb.width
		slice.fill(fb.color[row + start_x:row + end_x], clear_color)
		slice.fill(fb.depth[row + start_x:row + end_x], clear_depth)
	}
}
