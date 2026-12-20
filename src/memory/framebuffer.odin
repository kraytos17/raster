package memory

import "base:intrinsics"
import cm "core:math"
import "core:mem"
import "core:slice"
import "src:memory/texture"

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
	hdr:           []f32, // interleaved linear RGB triples; nil = LDR mode
	allocator:     mem.Allocator,
}

@(private = "file")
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

@(private = "file")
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
	return framebuffer_init_ex(width, height, false, allocator)
}

framebuffer_init_ex :: proc(
	width, height: int,
	use_hdr: bool,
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

	pixel_count := width * height
	if use_hdr && pixel_count > max(int) / 3 {
		return {}, .Out_Of_Memory
	}

	color, depth, ok := alloc_filled_planes(pixel_count, allocator)
	if !ok {
		return {}, .Out_Of_Memory
	}

	hdr: []f32
	success := false
	defer if !success {
		mem.free(raw_data(color), allocator)
		mem.free(raw_data(depth), allocator)
		if hdr != nil {
			mem.free(raw_data(hdr), allocator)
		}
	}
	if use_hdr {
		hdr_ok: bool
		hdr, hdr_ok = alloc_aligned(f32, pixel_count * 3, allocator)
		if !hdr_ok {
			return {}, .Out_Of_Memory
		}
		slice.fill(hdr, f32(0))
	}

	success = true
	return Framebuffer {
			width = width,
			height = height,
			color = color,
			depth = depth,
			hdr = hdr,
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
	if fb.hdr != nil {
		mem.free(raw_data(fb.hdr), fb.allocator)
		fb.hdr = nil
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

	pixel_count := new_width * new_height
	color, depth, ok := alloc_filled_planes(pixel_count, fb.allocator)
	if !ok {
		return .Out_Of_Memory
	}

	hdr: []f32
	success := false
	defer if !success {
		mem.free(raw_data(color), fb.allocator)
		mem.free(raw_data(depth), fb.allocator)
		if hdr != nil {
			mem.free(raw_data(hdr), fb.allocator)
		}
	}
	if fb.hdr != nil {
		if pixel_count > max(int) / 3 {
			return .Out_Of_Memory
		}

		hdr_ok: bool
		hdr, hdr_ok = alloc_aligned(f32, pixel_count * 3, fb.allocator)
		if !hdr_ok {
			return .Out_Of_Memory
		}
		slice.fill(hdr, f32(0))
	}

	framebuffer_destroy(fb)
	fb.width = new_width
	fb.height = new_height
	fb.color = color
	fb.depth = depth
	fb.hdr = hdr
	success = true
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
		if fb.hdr != nil {
			r := texture.srgb_byte_to_linear((clear_color >> 16) & 0xFF)
			g := texture.srgb_byte_to_linear((clear_color >> 8) & 0xFF)
			b := texture.srgb_byte_to_linear(clear_color & 0xFF)
			for x in start_x ..< end_x {
				i := (row + x) * 3
				fb.hdr[i] = r
				fb.hdr[i + 1] = g
				fb.hdr[i + 2] = b
			}
		}
	}
}

// Fills the HDR plane with the linear decode of `clear_color` (no-op in
// LDR mode), matching what the u32 clear produces after present_tonemap's
// sRGB encode for dark values.
framebuffer_clear_hdr :: proc(fb: ^Framebuffer, clear_color: u32) {
	if fb.hdr == nil {
		return
	}

	r := texture.srgb_byte_to_linear((clear_color >> 16) & 0xFF)
	g := texture.srgb_byte_to_linear((clear_color >> 8) & 0xFF)
	b := texture.srgb_byte_to_linear(clear_color & 0xFF)
	for i in 0 ..< len(fb.color) {
		fb.hdr[i * 3] = r
		fb.hdr[i * 3 + 1] = g
		fb.hdr[i * 3 + 2] = b
	}
}

@(private = "file")
aces_tonemap :: proc(x: f32) -> f32 {
	return clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0, 1)
}

// Converts the linear HDR plane into the u32 display buffer (ACES fitted
// tonemap, exposure 1.0, then sRGB encode + quantize). No-op in LDR mode.
// Non-finite channels become 0; inputs are clamped to [0, 65504] before
// the curve so huge finite values cannot overflow into NaN.
present_tonemap :: proc(fb: ^Framebuffer) {
	if fb.hdr == nil {
		return
	}
	for i in 0 ..< len(fb.color) {
		r := fb.hdr[i * 3]
		g := fb.hdr[i * 3 + 1]
		b := fb.hdr[i * 3 + 2]
		if cm.is_nan(r) || cm.is_inf(r) {
			r = 0
		}
		if cm.is_nan(g) || cm.is_inf(g) {
			g = 0
		}
		if cm.is_nan(b) || cm.is_inf(b) {
			b = 0
		}

		r = clamp(r, 0, 65504)
		g = clamp(g, 0, 65504)
		b = clamp(b, 0, 65504)
		fb.color[i] = texture.pack_channels(
			{
				texture.linear_to_srgb(aces_tonemap(b)) * 255,
				texture.linear_to_srgb(aces_tonemap(g)) * 255,
				texture.linear_to_srgb(aces_tonemap(r)) * 255,
				255,
			},
		)
	}
}
