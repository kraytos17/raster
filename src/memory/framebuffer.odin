package memory

import "base:intrinsics"
import "core:mem"
import "core:simd"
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

// A smaller framebuffer over the first width * height pixels of `fb`'s planes,
// for rendering at reduced size without reallocating. The planes stay owned by
// `fb`: never destroy or resize a view, and drop it once `fb` is resized.
framebuffer_view :: proc(fb: ^Framebuffer, width, height: int) -> Framebuffer {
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

	r := texture.srgb_byte_to_linear((clear_color >> 16) & 0xFF)
	g := texture.srgb_byte_to_linear((clear_color >> 8) & 0xFF)
	b := texture.srgb_byte_to_linear(clear_color & 0xFF)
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
// colour plane is left alone: it is defined only after present_tonemap.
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
F32x8 :: #simd[8]f32

@(private = "file")
U32x8 :: #simd[8]u32

@(private = "file")
U32x4 :: #simd[4]u32

// ACES fitted curve. Non-finite channels become 0 and inputs are clamped to
// [0, 65504] first, so huge finite values cannot overflow into NaN.
@(private = "file")
tonemap_lanes :: #force_inline proc "contextless" (v: F32x8) -> F32x8 {
	finite := simd.lanes_le(simd.abs(v), F32x8(max(f32)))
	x := simd.clamp(simd.select(finite, v, F32x8(0)), F32x8(0), F32x8(65504))
	numerator := x * (F32x8(2.51) * x + F32x8(0.03))
	denominator := x * (F32x8(2.43) * x + F32x8(0.59)) + F32x8(0.14)
	return simd.clamp(numerator / denominator, F32x8(0), F32x8(1))
}

// The three channels of eight interleaved pixels.
@(private = "file")
gather_channels :: #force_inline proc "contextless" (a, b, c: F32x8) -> (red, green, blue: F32x8) {
	low := simd.shuffle(a, b, 0, 3, 6, 9, 12, 15, 0, 0)
	red = simd.shuffle(low, c, 0, 1, 2, 3, 4, 5, 10, 13)
	low = simd.shuffle(a, b, 1, 4, 7, 10, 13, 0, 0, 0)
	green = simd.shuffle(low, c, 0, 1, 2, 3, 4, 8, 11, 14)
	low = simd.shuffle(a, b, 2, 5, 8, 11, 14, 0, 0, 0)
	blue = simd.shuffle(low, c, 0, 1, 2, 3, 4, 9, 12, 15)
	return
}

// pack_display of eight interleaved pixels.
@(private = "file")
pack_display_lanes :: #force_inline proc(a, b, c: F32x8) -> U32x8 {
	// Gather each channel, then tonemap and encode it in its lanes.
	red, green, blue := gather_channels(a, b, c)
	encode :: #force_inline proc(v: F32x8) -> U32x8 {
		return U32x8((#simd[8]i32)(texture.encode_srgb_lanes(tonemap_lanes(v))))
	}

	return(
		U32x8(0xFF000000) |
		simd.shl(encode(red), U32x8(16)) |
		simd.shl(encode(green), U32x8(8)) |
		encode(blue) \
	)
}

@(private = "file")
pack_display :: #force_inline proc(r, g, b: f32) -> u32 {
	return(
		0xFF000000 |
		texture.encode_srgb_byte(r) << 16 |
		texture.encode_srgb_byte(g) << 8 |
		texture.encode_srgb_byte(b) \
	)
}

// Tonemaps rows [y_begin, y_end) of the linear HDR plane into the u32 display
// buffer (exposure 1.0, sRGB encode + quantize). No-op in LDR mode. Disjoint
// row ranges may run concurrently.
present_tonemap_rows :: proc(fb: ^Framebuffer, y_begin, y_end: int) {
	if fb.hdr == nil {
		return
	}

	i := y_begin * fb.width
	end := y_end * fb.width
	// Flat areas, the background above all, repeat the same 8 pixels: a block
	// whose input bits equal the previous one's reuses its output. Comparing
	// bits keeps NaN and signed zero from matching anything else.
	previous: [3]#simd[8]u32
	repeatable := false
	for ; i + 8 <= end; i += 8 {
		source := raw_data(fb.hdr[i * 3:][:24])
		input: [3]#simd[8]u32
		for k in 0 ..< 3 {
			input[k] = intrinsics.unaligned_load((^#simd[8]u32)(&source[k * 8]))
		}

		changed := (input[0] ~ previous[0]) | (input[1] ~ previous[1]) | (input[2] ~ previous[2])
		if repeatable && simd.reduce_or(changed) == 0 {
			copy(fb.color[i:i + 8], fb.color[i - 8:i])
			continue
		}

		previous, repeatable = input, true
		lanes: [3]F32x8
		for k in 0 ..< 3 {
			lanes[k] = transmute(F32x8)input[k]
		}

		pixels := pack_display_lanes(lanes[0], lanes[1], lanes[2])
		intrinsics.unaligned_store((^U32x8)(raw_data(fb.color[i:][:8])), pixels)
	}
	for ; i < end; i += 1 {
		mapped := simd.to_array(
			tonemap_lanes(
				F32x8{fb.hdr[i * 3], fb.hdr[i * 3 + 1], fb.hdr[i * 3 + 2], 0, 0, 0, 0, 0},
			),
		)
		fb.color[i] = pack_display(mapped[0], mapped[1], mapped[2])
	}
}

present_tonemap :: proc(fb: ^Framebuffer) {
	present_tonemap_rows(fb, 0, fb.height)
}

// Largest image drawn with four samples per pixel: the sample planes take
// sixteen times its own colour plane.
SUPERSAMPLE_MAX_PIXELS :: 3840 * 2160

// Makes `samples` an HDR framebuffer of twice `width` and `height`, keeping it
// if it already is one. Start from a zero Framebuffer.
framebuffer_fit_samples :: proc(
	samples: ^Framebuffer,
	width, height: int,
	allocator := context.allocator,
) -> Framebuffer_Error {
	if samples.color == nil {
		created, err := framebuffer_init_ex(2 * width, 2 * height, true, allocator)
		if err == .None {
			samples^ = created
		}
		return err
	}
	if samples.width == 2 * width && samples.height == 2 * height {
		return .None
	}
	return framebuffer_resize(samples, 2 * width, 2 * height)
}

// Tonemaps rows [y_begin, y_end) of `out`, an image half the width and height
// of `fb`, from the HDR plane of `fb`. Each pixel is the mean of its four
// samples after the curve, so in the light the display emits. Disjoint row
// ranges may run concurrently.
present_supersampled_rows :: proc(fb: ^Framebuffer, out: []u32, y_begin, y_end: int) {
	// The means of the four samples of four pixels, from their eight column
	// sums, encoded.
	encode :: #force_inline proc(sums: F32x8) -> U32x4 {
		pairs := simd.shuffle(sums, sums, 0, 2, 4, 6) + simd.shuffle(sums, sums, 1, 3, 5, 7)
		return U32x4((#simd[4]i32)(texture.encode_srgb_lanes(pairs * simd.f32x4(0.25))))
	}

	width := fb.width / 2
	for y in y_begin ..< y_end {
		top := fb.hdr[2 * y * fb.width * 3:][:fb.width * 3]
		bottom := fb.hdr[(2 * y + 1) * fb.width * 3:][:fb.width * 3]
		row := out[y * width:][:width]
		x := 0
		for ; x + 4 <= width; x += 4 {
			upper := raw_data(top[x * 6:][:24])
			lower := raw_data(bottom[x * 6:][:24])
			sums: [3]F32x8
			for k in 0 ..< 3 {
				sums[k] =
					tonemap_lanes(intrinsics.unaligned_load((^F32x8)(&upper[k * 8]))) +
					tonemap_lanes(intrinsics.unaligned_load((^F32x8)(&lower[k * 8])))
			}

			red, green, blue := gather_channels(sums[0], sums[1], sums[2])
			pixels :=
				U32x4(0xFF000000) |
				simd.shl(encode(red), U32x4(16)) |
				simd.shl(encode(green), U32x4(8)) |
				encode(blue)
			intrinsics.unaligned_store((^U32x4)(raw_data(row[x:][:4])), pixels)
		}
		for ; x < width; x += 1 {
			upper, lower := top[x * 6:][:6], bottom[x * 6:][:6]
			a := simd.to_array(
				tonemap_lanes(
					F32x8{upper[0], upper[1], upper[2], upper[3], upper[4], upper[5], 0, 0},
				),
			)
			b := simd.to_array(
				tonemap_lanes(
					F32x8{lower[0], lower[1], lower[2], lower[3], lower[4], lower[5], 0, 0},
				),
			)

			mean: [3]f32
			for c in 0 ..< 3 {
				mean[c] = ((a[c] + b[c]) + (a[c + 3] + b[c + 3])) * 0.25
			}
			row[x] = pack_display(mean[0], mean[1], mean[2])
		}
	}
}
