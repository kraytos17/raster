package framebuffer

import "base:intrinsics"
import "core:mem"
import "core:simd"
import "core:slice"
import colors "src:color"
import "src:logs"

CACHE_LINE_SIZE :: 64

TILE_SIZE :: 16

Error :: enum {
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

init :: proc(width, height: int, allocator := context.allocator) -> (fb: Framebuffer, err: Error) {
	return init_ex(width, height, false, allocator)
}

init_ex :: proc(
	width, height: int,
	use_hdr: bool,
	allocator := context.allocator,
) -> (
	fb: Framebuffer,
	err: Error,
) {
	if width <= 0 || height <= 0 {
		logs.debug(
			.Render,
			"framebuffer of %dx%d pixels, both sides must be above 0",
			width,
			height,
		)
		return {}, .Invalid_Dimensions
	}
	if height > max(int) / width {
		logs.debug(.Render, "framebuffer of %dx%d has too many pixels to count", width, height)
		return {}, .Invalid_Dimensions
	}

	pixel_count := width * height
	if use_hdr && pixel_count > max(int) / 3 {
		logs.debug(.Render, "framebuffer of %dx%d is too large for hdr", width, height)
		return {}, .Out_Of_Memory
	}

	color, depth, ok := alloc_filled_planes(pixel_count, allocator)
	if !ok {
		logs.debug(
			.Render,
			"no memory for color and depth of %dx%d, %d MB",
			width,
			height,
			pixel_count >> 17,
		)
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
			logs.debug(
				.Render,
				"no memory for the hdr plane of %dx%d, %d MB",
				width,
				height,
				pixel_count * 12 >> 20,
			)
			return {}, .Out_Of_Memory
		}
		slice.fill(hdr, f32(0))
	}

	logs.debug(
		.Render,
		"framebuffer %dx%d, hdr %v, %d MB",
		width,
		height,
		use_hdr,
		pixel_count * (20 if use_hdr else 8) >> 20,
	)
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

destroy :: proc(fb: ^Framebuffer) {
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

set_size :: proc(fb: ^Framebuffer, new_width, new_height: int) -> Error {
	if new_width <= 0 || new_height <= 0 {
		logs.debug(
			.Render,
			"resize to %dx%d ignored, the size stays %dx%d",
			new_width,
			new_height,
			fb.width,
			fb.height,
		)
		return .None
	}
	if new_height > max(int) / new_width {
		logs.debug(.Render, "resize to %dx%d has too many pixels to count", new_width, new_height)
		return .Invalid_Dimensions
	}

	pixel_count := new_width * new_height
	color, depth, ok := alloc_filled_planes(pixel_count, fb.allocator)
	if !ok {
		logs.debug(
			.Render,
			"no memory for color and depth at %dx%d, %d MB, the size stays %dx%d",
			new_width,
			new_height,
			pixel_count >> 17,
			fb.width,
			fb.height,
		)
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
			logs.debug(
				.Render,
				"%dx%d is too large for hdr, the size stays %dx%d",
				new_width,
				new_height,
				fb.width,
				fb.height,
			)
			return .Out_Of_Memory
		}

		hdr_ok: bool
		hdr, hdr_ok = alloc_aligned(f32, pixel_count * 3, fb.allocator)
		if !hdr_ok {
			logs.debug(
				.Render,
				"no memory for the hdr plane at %dx%d, %d MB, the size stays %dx%d",
				new_width,
				new_height,
				pixel_count * 12 >> 20,
				fb.width,
				fb.height,
			)
			return .Out_Of_Memory
		}
		slice.fill(hdr, f32(0))
	}

	logs.debug(
		.Render,
		"framebuffer resized from %dx%d to %dx%d",
		fb.width,
		fb.height,
		new_width,
		new_height,
	)
	destroy(fb)
	fb.width = new_width
	fb.height = new_height
	fb.color = color
	fb.depth = depth
	fb.hdr = hdr
	success = true
	return .None
}

// A smaller framebuffer over the first width * height pixels of `fb`'s planes,
// for rendering at reduced size without reallocating. The planes stay owned by
// `fb`: never destroy or resize a view, and drop it once `fb` is resized.
view :: proc(fb: ^Framebuffer, width, height: int) -> Framebuffer {
	pixel_count := width * height
	assert(width > 0 && height > 0 && pixel_count <= len(fb.color))
	view := fb^
	view.width, view.height = width, height
	view.color = fb.color[:pixel_count]
	view.depth = fb.depth[:pixel_count]
	if fb.hdr != nil {
		view.hdr = fb.hdr[:pixel_count * 3]
	}
	return view
}

// True when an HDR tile already holds what clear_tile would write at depth 0:
// every depth +0 and every HDR triple the linear clear colour, bit for bit.
// Reading is cheaper than rewriting. False without HDR and for partial tiles.
tile_is_clear :: proc(fb: ^Framebuffer, tile_x, tile_y: int, clear_color: u32) -> bool {
	start_x := tile_x * TILE_SIZE
	start_y := tile_y * TILE_SIZE
	if fb.hdr == nil || start_x + TILE_SIZE > fb.width || start_y + TILE_SIZE > fb.height {
		return false
	}

	r := colors.byte_to_linear((clear_color >> 16) & 0xFF)
	g := colors.byte_to_linear((clear_color >> 8) & 0xFF)
	b := colors.byte_to_linear(clear_color & 0xFF)
	// Eight RGB triples are three vectors of eight floats.
	pattern := [3]F32x8 {
		{r, g, b, r, g, b, r, g},
		{b, r, g, b, r, g, b, r},
		{g, b, r, g, b, r, g, b},
	}
	for y in start_y ..< start_y + TILE_SIZE {
		row := y * fb.width + start_x
		different: #simd[8]u32
		for first := row; first < row + TILE_SIZE; first += 8 {
			different |= intrinsics.unaligned_load((^#simd[8]u32)(&fb.depth[first]))
			for k in 0 ..< 3 {
				lanes := intrinsics.unaligned_load((^#simd[8]u32)(&fb.hdr[first * 3 + k * 8]))
				different |= lanes ~ transmute(#simd[8]u32)pattern[k]
			}
		}
		if simd.reduce_or(different) != 0 {
			return false
		}
	}
	return true
}

// Clears one 16x16 tile; out-of-extent tiles are ignored. With an HDR plane the
// colour plane is left alone: it is defined only after framebuffer.tonemap.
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
		slice.fill(fb.depth[row + start_x:row + end_x], clear_depth)
		if fb.hdr == nil {
			slice.fill(fb.color[row + start_x:row + end_x], clear_color)
		} else {
			r := colors.byte_to_linear((clear_color >> 16) & 0xFF)
			g := colors.byte_to_linear((clear_color >> 8) & 0xFF)
			b := colors.byte_to_linear(clear_color & 0xFF)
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
// LDR mode), matching what the u32 clear produces after framebuffer.tonemap's
// sRGB encode for dark values.
clear_hdr :: proc(fb: ^Framebuffer, clear_color: u32) {
	if fb.hdr == nil {
		return
	}

	r := colors.byte_to_linear((clear_color >> 16) & 0xFF)
	g := colors.byte_to_linear((clear_color >> 8) & 0xFF)
	b := colors.byte_to_linear(clear_color & 0xFF)
	for i in 0 ..< len(fb.color) {
		fb.hdr[i * 3] = r
		fb.hdr[i * 3 + 1] = g
		fb.hdr[i * 3 + 2] = b
	}
}

// Largest image drawn with four samples per pixel: the sample planes take
// sixteen times its own colour plane.
SUPERSAMPLE_MAX_PIXELS :: 3840 * 2160

// Makes `samples` an HDR framebuffer of twice `width` and `height`, keeping it
// if it already is one. Start from a zero Framebuffer.
fit_samples :: proc(
	samples: ^Framebuffer,
	width, height: int,
	allocator := context.allocator,
) -> Error {
	if samples.color == nil {
		created, err := init_ex(2 * width, 2 * height, true, allocator)
		if err == .None {
			samples^ = created
		}
		return err
	}
	if samples.width == 2 * width && samples.height == 2 * height {
		return .None
	}
	return set_size(samples, 2 * width, 2 * height)
}
