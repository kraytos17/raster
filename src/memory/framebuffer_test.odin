package memory

import cm "core:math"
import "core:math/rand"
import "core:testing"
import "src:memory/texture"

@(test)
test_storage_is_cache_line_aligned :: proc(t: ^testing.T) {
	fb, err := framebuffer_init(16, 8)
	testing.expect_value(t, err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	testing.expect(t, uintptr(raw_data(fb.color)) % CACHE_LINE_SIZE == 0, "color aligned")
	testing.expect(t, uintptr(raw_data(fb.depth)) % CACHE_LINE_SIZE == 0, "depth aligned")
}

@(test)
test_framebuffer_view_writes_only_its_pixels :: proc(t: ^testing.T) {
	fb, err := framebuffer_init_ex(48, 40, true)
	testing.expect_value(t, err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	view := framebuffer_view(&fb, 40, 24)
	testing.expect_value(t, [2]int{view.width, view.height}, [2]int{40, 24})
	for tile_y in 0 ..< 2 {
		for tile_x in 0 ..< 3 {
			clear_tile(&view, tile_x, tile_y, 0xFFFFFFFF, 0.5)
		}
	}
	present_tonemap(&view)
	for i in 0 ..< len(fb.color) {
		inside := i < 40 * 24
		testing.expect_value(t, fb.depth[i], f32(0.5) if inside else 0)
		testing.expect_value(t, fb.hdr[i * 3 + 2], f32(1) if inside else 0)
		testing.expect_value(t, fb.color[i] != 0xFF000000, inside)
	}
}

@(test)
test_views_are_row_major :: proc(t: ^testing.T) {
	fb, err := framebuffer_init(3, 2)
	testing.expect_value(t, err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	testing.expect_value(t, len(fb.color), 6)
	testing.expect_value(t, len(fb.depth), 6)

	fb.color[1 * 3 + 2] = 0xFF123456
	fb.depth[1 * 3 + 2] = 0.25
	testing.expect_value(t, fb.color[1 * 3 + 2], u32(0xFF123456))
	testing.expect_value(t, fb.depth[1 * 3 + 2], f32(0.25))
	// Untouched texels keep clear values.
	testing.expect_value(t, fb.color[0], u32(0xFF000000))
	testing.expect_value(t, fb.depth[0], f32(0))
}

@(test)
test_resize_is_safe_and_realigns :: proc(t: ^testing.T) {
	fb, err := framebuffer_init(3, 2)
	testing.expect_value(t, err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	fb.color[1 * 3 + 2] = 0xFF123456

	testing.expect_value(t, framebuffer_resize(&fb, 13, 7), Framebuffer_Error.None)
	testing.expect_value(t, fb.width, 13)
	testing.expect_value(t, fb.height, 7)
	testing.expect_value(t, len(fb.color), 91)
	testing.expect_value(t, len(fb.depth), 91)
	testing.expect(t, uintptr(raw_data(fb.color)) % CACHE_LINE_SIZE == 0, "color realigned")
	testing.expect(t, uintptr(raw_data(fb.depth)) % CACHE_LINE_SIZE == 0, "depth realigned")
	testing.expect_value(t, fb.color[6 * 13 + 12], u32(0xFF000000))
	testing.expect_value(t, fb.depth[6 * 13 + 12], f32(0))

	// Zero extents keep the existing storage.
	testing.expect_value(t, framebuffer_resize(&fb, 0, 0), Framebuffer_Error.None)
	testing.expect_value(t, fb.width, 13)
	testing.expect_value(t, fb.height, 7)
}

@(test)
test_rejects_zero_dimensions :: proc(t: ^testing.T) {
	_, err := framebuffer_init(0, 8)
	testing.expect_value(t, err, Framebuffer_Error.Invalid_Dimensions)
	_, err = framebuffer_init(8, 0)
	testing.expect_value(t, err, Framebuffer_Error.Invalid_Dimensions)
}

@(test)
test_clear_tile_clears_only_its_tile :: proc(t: ^testing.T) {
	fb, err := framebuffer_init(18, 17)
	testing.expect_value(t, err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	clear_tile(&fb, 1, 1, 0xFFAABBCC, 0.75)

	testing.expect_value(t, fb.color[16 * 18 + 16], u32(0xFFAABBCC))
	testing.expect_value(t, fb.depth[16 * 18 + 16], f32(0.75))
	testing.expect_value(t, fb.color[15 * 18 + 15], u32(0xFF000000))
	testing.expect_value(t, fb.depth[15 * 18 + 15], f32(0))
	testing.expect_value(t, fb.color[0], u32(0xFF000000))
}

@(test)
test_tile_is_clear_detects_any_change :: proc(t: ^testing.T) {
	CLEAR :: 0xFF101018
	fb, err := framebuffer_init_ex(40, 16, true)
	testing.expect_value(t, err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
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
	fb.hdr[last * 3 + 2] += 0.25
	testing.expect(t, !tile_is_clear(&fb, 1, 0, CLEAR), "written color")

	plain, plain_err := framebuffer_init(16, 16)
	testing.expect_value(t, plain_err, Framebuffer_Error.None)
	defer framebuffer_destroy(&plain)
	clear_tile(&plain, 0, 0, CLEAR, 0)
	testing.expect(t, !tile_is_clear(&plain, 0, 0, CLEAR), "no HDR plane")
}

@(test)
test_clear_tile_ignores_outside_extent :: proc(t: ^testing.T) {
	fb, err := framebuffer_init(18, 17)
	testing.expect_value(t, err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	fb.color[16 * 18 + 16] = 0xFFAABBCC
	fb.depth[16 * 18 + 16] = 0.5

	clear_tile(&fb, 2, 1, 0xFF010203, 0.25)
	testing.expect_value(t, fb.color[16 * 18 + 16], u32(0xFFAABBCC))
	testing.expect_value(t, fb.depth[16 * 18 + 16], f32(0.5))
}

@(test)
test_framebuffer_hdr_plane_lifecycle :: proc(t: ^testing.T) {
	hdr_fb, hdr_err := framebuffer_init_ex(4, 1, true)
	testing.expect_value(t, hdr_err, Framebuffer_Error.None)
	defer framebuffer_destroy(&hdr_fb)
	testing.expect(t, hdr_fb.hdr != nil, "hdr plane allocated")
	testing.expect_value(t, len(hdr_fb.hdr), 12)
	for value in hdr_fb.hdr {
		testing.expect_value(t, value, f32(0))
	}

	testing.expect_value(t, framebuffer_resize(&hdr_fb, 2, 2), Framebuffer_Error.None)
	testing.expect(t, hdr_fb.hdr != nil, "hdr plane survives resize")
	testing.expect_value(t, len(hdr_fb.hdr), 12)

	plain_fb, plain_err := framebuffer_init(4, 1)
	testing.expect_value(t, plain_err, Framebuffer_Error.None)
	defer framebuffer_destroy(&plain_fb)
	testing.expect(t, plain_fb.hdr == nil, "plain framebuffer has no hdr plane")
}

@(test)
test_present_tonemap_aces_values :: proc(t: ^testing.T) {
	fb, err := framebuffer_init_ex(4, 1, true)
	testing.expect_value(t, err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	copy(fb.hdr, []f32{0, 0, 0, 1, 1, 1, -1, 2, 100, cm.sqrt(f32(-1)), 0.5, 0.25})
	present_tonemap(&fb)

	testing.expect_value(t, fb.color[0], u32(0xFF000000))

	aces :: proc(x: f32) -> f32 {
		return clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0, 1)
	}
	expected_one := texture.pack_channels(
		{
			texture.linear_to_srgb(aces(1)) * 255,
			texture.linear_to_srgb(aces(1)) * 255,
			texture.linear_to_srgb(aces(1)) * 255,
			255,
		},
	)
	testing.expect_value(t, fb.color[1], expected_one)
	testing.expect_value(t, (fb.color[2] >> 16) & 0xFF, u32(0))
	testing.expect_value(t, fb.color[2] & 0xFF, u32(255))
	testing.expect_value(t, (fb.color[3] >> 16) & 0xFF, u32(0))
	testing.expect(t, fb.color[1] != fb.color[2], "tonemap distinguishes values")
}

// Blocks repeated from the previous one are copied; the result must still equal
// tonemapping every pixel on its own, which a 1x1 framebuffer does.
@(test)
test_present_tonemap_repeated_blocks_match_single_pixels :: proc(t: ^testing.T) {
	// 37x3 leaves a scalar tail after the last 8-pixel block.
	fb, err := framebuffer_init_ex(37, 3, true)
	single, single_err := framebuffer_init_ex(1, 1, true)
	testing.expect_value(t, err, Framebuffer_Error.None)
	testing.expect_value(t, single_err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	defer framebuffer_destroy(&single)
	flat := [3]f32{0.25, 0.5, 0.75}
	for i in 0 ..< len(fb.color) {
		copy(fb.hdr[i * 3:][:3], flat[:])
	}
	// One channel differs inside an otherwise repeated block, and non-finite
	// values sit in two identical neighbouring blocks.
	fb.hdr[19 * 3 + 2] = 0.1
	for i in ([]int{48, 56}) {
		fb.hdr[i * 3] = cm.sqrt(f32(-1))
		fb.hdr[i * 3 + 1] = cm.inf_f32(1)
	}
	present_tonemap(&fb)

	differing := 0
	for color, i in fb.color {
		copy(single.hdr, fb.hdr[i * 3:][:3])
		present_tonemap(&single)
		if color != single.color[0] {
			differing += 1
		}
	}
	testing.expect_value(t, differing, 0)
	testing.expect(t, fb.color[19] != fb.color[18], "the changed pixel is visible")
}

// Every pixel of an eight-pixel block keeps its own channels.
@(test)
test_present_tonemap_blocks_match_single_pixels :: proc(t: ^testing.T) {
	state := rand.create(7)
	context.random_generator = rand.default_random_generator(&state)
	fb, err := framebuffer_init_ex(512, 1, true)
	single, single_err := framebuffer_init_ex(1, 1, true)
	testing.expect_value(t, err, Framebuffer_Error.None)
	testing.expect_value(t, single_err, Framebuffer_Error.None)
	defer framebuffer_destroy(&fb)
	defer framebuffer_destroy(&single)
	for &value in fb.hdr {
		// Below zero through well into the highlights, dense in the dark.
		value = rand.float32_range(-0.1, 1.5) * rand.float32() * 3
	}
	present_tonemap(&fb)

	differing := 0
	for color, i in fb.color {
		copy(single.hdr, fb.hdr[i * 3:][:3])
		present_tonemap(&single)
		differing += 1 if color != single.color[0] else 0
	}
	testing.expect_value(t, differing, 0)
}

// Black and overexposed samples average to half the light, not half the code.
@(test)
test_present_supersampled_averages_light :: proc(t: ^testing.T) {
	samples: Framebuffer
	testing.expect_value(t, framebuffer_fit_samples(&samples, 5, 1), Framebuffer_Error.None)
	defer framebuffer_destroy(&samples)
	for &value, i in samples.hdr {
		value = 0 if i / 3 % 2 == 0 else 1000
	}
	out: [5]u32
	present_supersampled_rows(&samples, out[:], 0, 1)
	half := texture.encode_srgb_byte(0.5)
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
	testing.expect_value(t, framebuffer_fit_samples(&samples, 13, 3), Framebuffer_Error.None)
	testing.expect_value(t, framebuffer_fit_samples(&single, 1, 1), Framebuffer_Error.None)
	defer framebuffer_destroy(&samples)
	defer framebuffer_destroy(&single)
	for &value in samples.hdr {
		value = rand.float32_range(-0.1, 1.5) * rand.float32() * 3
	}
	out: [13 * 3]u32
	present_supersampled_rows(&samples, out[:], 0, 3)

	differing := 0
	for color, i in out {
		x, y := i % 13, i / 13
		for row in 0 ..< 2 {
			copy(single.hdr[row * 6:][:6], samples.hdr[((2 * y + row) * 26 + 2 * x) * 3:][:6])
		}
		one: [1]u32
		present_supersampled_rows(&single, one[:], 0, 1)
		differing += 1 if color != one[0] else 0
	}
	testing.expect_value(t, differing, 0)
}
