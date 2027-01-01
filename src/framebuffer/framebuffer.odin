package framebuffer

import "base:intrinsics"
import "core:compress/deflate"
import "core:image"
import "core:image/png"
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
	hdr:           [][3]f32, // linear R, G, B per pixel; nil = LDR mode
	allocator:     mem.Allocator,
}

// The three planes of `pixel_count` pixels, cache-line aligned and filled:
// opaque black, zero depth, and zero HDR when asked. On failure nothing stays
// allocated.
@(private = "file")
alloc_planes :: proc(
	pixel_count: int,
	use_hdr: bool,
	allocator: mem.Allocator,
) -> (
	color: []u32,
	depth: []f32,
	hdr: [][3]f32,
	ok: bool,
) {
	color_err: mem.Allocator_Error
	color, color_err = make_aligned([]u32, pixel_count, CACHE_LINE_SIZE, allocator)
	if color_err != nil {
		return nil, nil, nil, false
	}

	depth_err: mem.Allocator_Error
	depth, depth_err = make_aligned([]f32, pixel_count, CACHE_LINE_SIZE, allocator)
	if depth_err != nil {
		delete(color, allocator)
		return nil, nil, nil, false
	}
	if use_hdr {
		hdr_err: mem.Allocator_Error
		hdr, hdr_err = make_aligned([][3]f32, pixel_count, CACHE_LINE_SIZE, allocator)
		if hdr_err != nil {
			delete(color, allocator)
			delete(depth, allocator)
			return nil, nil, nil, false
		}
	}

	slice.fill(color, u32(0xFF000000))
	return color, depth, hdr, true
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
	color, depth, hdr, ok := alloc_planes(pixel_count, use_hdr, allocator)
	if !ok {
		logs.debug(.Render, "no memory for the planes of %dx%d", width, height)
		return {}, .Out_Of_Memory
	}
	logs.debug(
		.Render,
		"framebuffer %dx%d, hdr %v, %d MB",
		width,
		height,
		use_hdr,
		pixel_count * (20 if use_hdr else 8) >> 20,
	)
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
		delete(fb.color, fb.allocator)
		fb.color = nil
	}
	if fb.depth != nil {
		delete(fb.depth, fb.allocator)
		fb.depth = nil
	}
	if fb.hdr != nil {
		delete(fb.hdr, fb.allocator)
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
	color, depth, hdr, ok := alloc_planes(pixel_count, fb.hdr != nil, fb.allocator)
	if !ok {
		logs.debug(
			.Render,
			"no memory for the planes at %dx%d, the size stays %dx%d",
			new_width,
			new_height,
			fb.width,
			fb.height,
		)
		return .Out_Of_Memory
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
		view.hdr = fb.hdr[:pixel_count]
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

	rgb := colors.unpack_linear(clear_color)
	r, g, b := rgb[0], rgb[1], rgb[2]
	// Eight RGB triples are three vectors of eight floats.
	pattern := [3]simd.f32x8 {
		{r, g, b, r, g, b, r, g},
		{b, r, g, b, r, g, b, r},
		{g, b, r, g, b, r, g, b},
	}
	for y in start_y ..< start_y + TILE_SIZE {
		row := y * fb.width + start_x
		different: #simd[8]u32
		for first := row; first < row + TILE_SIZE; first += 8 {
			different |= intrinsics.unaligned_load((^#simd[8]u32)(&fb.depth[first]))
			flat := ([^]f32)(raw_data(fb.hdr[first:]))
			for k in 0 ..< 3 {
				lanes := intrinsics.unaligned_load((^#simd[8]u32)(&flat[k * 8]))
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
			rgb := colors.unpack_linear(clear_color)
			r, g, b := rgb[0], rgb[1], rgb[2]
			for x in start_x ..< end_x {
				fb.hdr[row + x] = {r, g, b}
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

	rgb := colors.unpack_linear(clear_color)
	r, g, b := rgb[0], rgb[1], rgb[2]
	for i in 0 ..< len(fb.color) {
		fb.hdr[i] = {r, g, b}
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

// A rolling hash of display pixels, for frame comparisons.
checksum :: proc(pixels: []u32) -> u64 {
	hash: u64
	for texel in pixels {
		hash = hash * 0x100000001B3 + u64(texel)
	}
	return hash
}

// Terminal frames are encoded every time they are sent, so this favours speed:
// one fixed row filter at a low level is several times faster than the adaptive
// default, for files of about the same size without the constant alpha.
@(private = "file")
PNG_LEVEL :: deflate.Deflate_Level(2)

// Resamples the framebuffer to px_w x px_h and encodes it as PNG bytes via
// the stdlib encoder into caller-owned buffers, which are reused between
// calls. Both buffers must be initialised dynamics; they keep their
// capacity and `out` holds the PNG afterwards.
encode_png_into :: proc(
	fb: ^Framebuffer,
	px_w, px_h: int,
	out: ^[dynamic]byte,
	pixels: ^[dynamic]byte,
) -> bool {
	if px_w < 1 || px_h < 1 || fb.width < 1 || fb.height < 1 {
		return false
	}

	resize(pixels, px_w * px_h * 3)
	resample_rgb(fb, px_w, px_h, 0, px_h, slice.reinterpret([][3]u8, pixels[:]))
	img := image.Image {
		width    = px_w,
		height   = px_h,
		channels = 3,
		depth    = 8,
		pixels   = pixels^,
	}

	clear(out)
	err := png.save_to_buffer(
		out,
		&img,
		level = PNG_LEVEL,
		filter = .Up,
		allocator = out.allocator,
	)
	return err == nil
}

// Resamples the framebuffer to px_w x px_h and encodes it as PNG bytes via
// the stdlib encoder. Caller owns (and must delete) the returned buffer.
encode_png :: proc(
	fb: ^Framebuffer,
	px_w, px_h: int,
	allocator := context.allocator,
) -> (
	png_bytes: [dynamic]byte,
	ok: bool,
) {
	pixels := make([dynamic]byte, 0, allocator)
	defer delete(pixels)
	png_bytes = make([dynamic]byte, 0, allocator)
	if !encode_png_into(fb, px_w, px_h, &png_bytes, &pixels) {
		delete(png_bytes)
		return {}, false
	}
	return png_bytes, true
}
