package framebuffer

import cm "core:math"
import "core:math/rand"
import "core:slice"
import "core:testing"
import colors "src:color"

@(test)
test_init_clears_to_opaque_black_and_zero_depth :: proc(t: ^testing.T) {
	for use_hdr in ([2]bool{false, true}) {
		fb, err := init_ex(5, 3, use_hdr)
		testing.expect_value(t, err, Error.None)
		defer destroy(&fb)
		testing.expect_value(t, len(fb.color), 15)
		testing.expect_value(t, len(fb.depth), 15)
		testing.expect_value(t, len(fb.hdr), 15 if use_hdr else 0)
		for color, i in fb.color {
			testing.expect_value(t, color, u32(0xFF000000))
			testing.expect_value(t, fb.depth[i], f32(0))
		}
		for value in fb.hdr {
			testing.expect_value(t, value, f32(0))
		}
	}
}

@(test)
test_init_rejects_bad_dimensions :: proc(t: ^testing.T) {
	cases := []struct {
		width, height: int,
		use_hdr:       bool,
		want:          Error,
	} {
		{0, 8, false, .Invalid_Dimensions},
		{8, 0, false, .Invalid_Dimensions},
		{-1, 8, false, .Invalid_Dimensions},
		{8, -1, false, .Invalid_Dimensions},
		{max(int), 2, false, .Invalid_Dimensions},
		{max(int) / 2, 1, true, .Out_Of_Memory},
	}
	for c in cases {
		fb, err := init_ex(c.width, c.height, c.use_hdr)
		testing.expectf(t, err == c.want, "%dx%d: %v, want %v", c.width, c.height, err, c.want)
		destroy(&fb)
	}
}

// Storage stays cache-line aligned and cleared, keeps its HDR plane, and is
// left alone by a zero or overflowing size.
@(test)
test_set_size_reallocates_cleared_aligned_planes :: proc(t: ^testing.T) {
	for use_hdr in ([2]bool{false, true}) {
		fb, err := init_ex(3, 2, use_hdr)
		testing.expect_value(t, err, Error.None)
		defer destroy(&fb)
		fb.color[5] = 0xFF123456

		testing.expect_value(t, set_size(&fb, 13, 7), Error.None)
		testing.expect_value(t, set_size(&fb, 0, 9), Error.None)
		testing.expect_value(t, set_size(&fb, 9, 0), Error.None)
		testing.expect_value(t, set_size(&fb, max(int), 2), Error.Invalid_Dimensions)
		testing.expect_value(t, [2]int{fb.width, fb.height}, [2]int{13, 7})
		testing.expect_value(t, len(fb.color), 91)
		testing.expect_value(t, len(fb.depth), 91)
		testing.expect_value(t, len(fb.hdr), 91 if use_hdr else 0)
		testing.expect_value(t, fb.color[5], u32(0xFF000000))
		testing.expect(t, uintptr(raw_data(fb.color)) % CACHE_LINE_SIZE == 0, "color aligned")
		testing.expect(t, uintptr(raw_data(fb.depth)) % CACHE_LINE_SIZE == 0, "depth aligned")
		testing.expect(t, uintptr(raw_data(fb.hdr)) % CACHE_LINE_SIZE == 0, "hdr aligned")
	}
}

@(test)
test_framebuffer_view_writes_only_its_pixels :: proc(t: ^testing.T) {
	fb, err := init_ex(48, 40, true)
	testing.expect_value(t, err, Error.None)
	defer destroy(&fb)
	view := view(&fb, 40, 24)
	testing.expect_value(t, [2]int{view.width, view.height}, [2]int{40, 24})
	for tile_y in 0 ..< 2 {
		for tile_x in 0 ..< 3 {
			clear_tile(&view, tile_x, tile_y, 0xFFFFFFFF, 0.5)
		}
	}
	tonemap(&view)
	for i in 0 ..< len(fb.color) {
		inside := i < 40 * 24
		testing.expect_value(t, fb.depth[i], f32(0.5) if inside else 0)
		testing.expect_value(t, fb.hdr[i][2], f32(1) if inside else 0)
		testing.expect_value(t, fb.color[i] != 0xFF000000, inside)
	}
}

// A tile is clipped to the frame, and one outside it changes nothing. With an HDR
// plane the clear colour lands there, in linear light, and `color` is left alone.
@(test)
test_clear_tile_clears_only_its_tile :: proc(t: ^testing.T) {
	CLEAR :: u32(0xFFAABBCC)
	tiles := [][2]int{{0, 0}, {1, 1}, {1, 0}, {2, 0}, {0, 2}, {5, 5}}
	linear := [3]f32 {
		colors.byte_to_linear(0xAA),
		colors.byte_to_linear(0xBB),
		colors.byte_to_linear(0xCC),
	}
	for use_hdr in ([2]bool{false, true}) {
		for tile in tiles {
			fb, err := init_ex(18, 17, use_hdr)
			testing.expect_value(t, err, Error.None)
			defer destroy(&fb)
			clear_tile(&fb, tile.x, tile.y, CLEAR, 0.75)

			for depth, i in fb.depth {
				inside := i % 18 / TILE_SIZE == tile.x && i / 18 / TILE_SIZE == tile.y
				want_color := CLEAR if inside && !use_hdr else 0xFF000000
				ok := depth == (0.75 if inside else 0) && fb.color[i] == want_color
				if use_hdr {
					got := fb.hdr[i]
					ok &&= got == (linear if inside else [3]f32{})
				}
				testing.expectf(t, ok, "hdr %v tile %v pixel %d", use_hdr, tile, i)
			}
		}
	}
}

@(test)
test_tile_is_clear_detects_any_change :: proc(t: ^testing.T) {
	CLEAR :: 0xFF101018
	fb, err := init_ex(40, 16, true)
	testing.expect_value(t, err, Error.None)
	defer destroy(&fb)
	testing.expect(t, !tile_is_clear(&fb, 1, 0, CLEAR), "a fresh buffer holds zeros")
	clear_tile(&fb, 1, 0, CLEAR, 0)
	testing.expect(t, tile_is_clear(&fb, 1, 0, CLEAR), "cleared tile")
	clear_tile(&fb, 2, 0, CLEAR, 0)
	testing.expect(t, !tile_is_clear(&fb, 2, 0, CLEAR), "partial tiles are never skipped")

	// Last pixel of the tile: one depth, then one HDR channel.
	last := 15 * fb.width + 31
	fb.depth[last] = 0.5
	testing.expect(t, !tile_is_clear(&fb, 1, 0, CLEAR), "written depth")
	fb.depth[last] = 0
	fb.hdr[last][2] += 0.25
	testing.expect(t, !tile_is_clear(&fb, 1, 0, CLEAR), "written color")

	plain, plain_err := init(16, 16)
	testing.expect_value(t, plain_err, Error.None)
	defer destroy(&plain)
	clear_tile(&plain, 0, 0, CLEAR, 0)
	testing.expect(t, !tile_is_clear(&plain, 0, 0, CLEAR), "no HDR plane")
}

// Display bytes of the filmic curve: NaN, infinities and negatives are black,
// huge values white, and each channel keeps its place.
@(test)
test_tonemap_pinned_values :: proc(t: ^testing.T) {
	nan, inf := cm.nan_f32(), cm.inf_f32(1)
	cases := []struct {
		hdr:  [3]f32,
		want: u32,
	} {
		{{0, 0, 0}, 0xFF000000},
		{{1, 1, 1}, 0xFFE8E8E8},
		{{-1, 2, 100}, 0xFF00F5FF},
		{{nan, 0.5, 0.25}, 0xFF00CEA5},
		{{inf, -inf, 1e30}, 0xFF0000FF},
	}
	// Once through the scalar path, once through the eight-pixel one.
	for width in ([2]int{1, 8}) {
		fb, err := init_ex(width, 1, true)
		testing.expect_value(t, err, Error.None)
		defer destroy(&fb)
		for c in cases {
			value := c.hdr
			for i in 0 ..< width {
				fb.hdr[i] = value
			}
			tonemap(&fb)
			for color in fb.color {
				testing.expectf(t, color == c.want, "%v: %08x, want %08x", c.hdr, color, c.want)
			}
		}
	}
}

@(test)
test_tonemap_without_hdr_keeps_the_colour_plane :: proc(t: ^testing.T) {
	fb, err := init(9, 1)
	testing.expect_value(t, err, Error.None)
	defer destroy(&fb)
	fb.color[8] = 0xFF123456
	tonemap(&fb)
	testing.expect_value(t, fb.color[8], u32(0xFF123456))
}

// Blocks repeated from the previous one are copied; the result must still equal
// tonemapping every pixel on its own, which a 1x1 framebuffer does.
@(test)
test_present_tonemap_repeated_blocks_match_single_pixels :: proc(t: ^testing.T) {
	// 37x3 leaves a scalar tail after the last 8-pixel block.
	fb, err := init_ex(37, 3, true)
	single, single_err := init_ex(1, 1, true)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, single_err, Error.None)
	defer destroy(&fb)
	defer destroy(&single)
	flat := [3]f32{0.25, 0.5, 0.75}
	for i in 0 ..< len(fb.color) {
		fb.hdr[i] = flat
	}
	// One channel differs inside an otherwise repeated block, and non-finite
	// values sit in two identical neighbouring blocks.
	fb.hdr[19][2] = 0.1
	for i in ([]int{48, 56}) {
		fb.hdr[i][0] = cm.nan_f32()
		fb.hdr[i][1] = cm.inf_f32(1)
	}
	tonemap(&fb)

	differing := 0
	for color, i in fb.color {
		single.hdr[0] = fb.hdr[i]
		tonemap(&single)
		differing += 1 if color != single.color[0] else 0
	}
	testing.expect_value(t, differing, 0)
	testing.expect(t, fb.color[19] != fb.color[18], "the changed pixel is visible")
}

// Every pixel of an eight-pixel block keeps its own channels, whichever way the
// rows are split between workers.
@(test)
test_present_tonemap_blocks_match_single_pixels :: proc(t: ^testing.T) {
	state := rand.create(7)
	context.random_generator = rand.default_random_generator(&state)
	fb, err := init_ex(171, 3, true)
	single, single_err := init_ex(1, 1, true)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, single_err, Error.None)
	defer destroy(&fb)
	defer destroy(&single)
	for &value in fb.hdr {
		// Below zero through well into the highlights, dense in the dark.
		value = {
			rand.float32_range(-0.1, 1.5) * rand.float32() * 3,
			rand.float32_range(-0.1, 1.5) * rand.float32() * 3,
			rand.float32_range(-0.1, 1.5) * rand.float32() * 3,
		}
	}
	tonemap_rows(&fb, 1, 3)
	for color in fb.color[:171] {
		testing.expect_value(t, color, u32(0xFF000000))
	}
	tonemap_rows(&fb, 0, 1)

	differing := 0
	for color, i in fb.color {
		single.hdr[0] = fb.hdr[i]
		tonemap(&single)
		differing += 1 if color != single.color[0] else 0
	}
	testing.expect_value(t, differing, 0)
}

@(test)
test_fit_samples_doubles_and_tracks_the_size :: proc(t: ^testing.T) {
	samples: Framebuffer
	defer destroy(&samples)
	for size in ([][2]int{{5, 3}, {5, 3}, {7, 2}, {2, 7}}) {
		testing.expect_value(t, fit_samples(&samples, size.x, size.y), Error.None)
		testing.expect_value(t, [2]int{samples.width, samples.height}, size * 2)
		testing.expect_value(t, len(samples.hdr), size.x * size.y * 4)
	}
}

// Black and overexposed samples average to half the light, not half the code.
@(test)
test_present_supersampled_averages_light :: proc(t: ^testing.T) {
	samples: Framebuffer
	testing.expect_value(t, fit_samples(&samples, 5, 1), Error.None)
	defer destroy(&samples)
	for &value, i in samples.hdr {
		light: f32 = 0 if i % 2 == 0 else 1000
		value = {light, light, light}
	}
	out: [5]u32
	supersample_rows(&samples, out[:], 0, 1)
	half := colors.encode_byte(0.5)
	for color in out {
		testing.expect_value(t, color, 0xFF000000 | half << 16 | half << 8 | half)
	}
}

// Four pixels at a time or one, every pixel averages its own samples.
@(test)
test_present_supersampled_matches_single_pixels :: proc(t: ^testing.T) {
	state := rand.create(11)
	context.random_generator = rand.default_random_generator(&state)
	samples, single: Framebuffer
	testing.expect_value(t, fit_samples(&samples, 13, 3), Error.None)
	testing.expect_value(t, fit_samples(&single, 1, 1), Error.None)
	defer destroy(&samples)
	defer destroy(&single)
	for &value in samples.hdr {
		value = {
			rand.float32_range(-0.1, 1.5) * rand.float32() * 3,
			rand.float32_range(-0.1, 1.5) * rand.float32() * 3,
			rand.float32_range(-0.1, 1.5) * rand.float32() * 3,
		}
	}
	out: [13 * 3]u32
	supersample_rows(&samples, out[:], 1, 3)
	supersample_rows(&samples, out[:], 0, 1)

	differing := 0
	for color, i in out {
		x, y := i % 13, i / 13
		for row in 0 ..< 2 {
			copy(single.hdr[row * 2:][:2], samples.hdr[(2 * y + row) * 26 + 2 * x:][:2])
		}
		one: [1]u32
		supersample_rows(&single, one[:], 0, 1)
		differing += 1 if color != one[0] else 0
	}
	testing.expect_value(t, differing, 0)
}

@(test)
test_checksum_is_stable_and_ordered :: proc(t: ^testing.T) {
	testing.expect_value(t, checksum(nil), u64(0))
	testing.expect_value(t, checksum({1, 2}), u64(0x0000_0100_0000_01B5))
	testing.expect(t, checksum({1, 2}) != checksum({2, 1}), "order")
}

@(test)
test_encode_png_into_reuses_buffers :: proc(t: ^testing.T) {
	fb := Framebuffer {
		width  = 2,
		height = 2,
		color  = []u32{0xFF0000FF, 0x00FF00FF, 0x0000FFFF, 0xFFFFFFFF},
	}
	buf := make([dynamic]byte, 0)
	pixels := make([dynamic]byte, 0)
	defer {
		delete(buf)
		delete(pixels)
	}
	testing.expect(t, encode_png_into(&fb, 2, 2, &buf, &pixels))
	testing.expect(t, encode_png_into(&fb, 4, 4, &buf, &pixels))
	owned, ok := encode_png(&fb, 4, 4)
	defer delete(owned)
	testing.expect(t, ok)
	testing.expect(t, slice.equal(buf[:], owned[:]))
}
