package memory

import cm "core:math"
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
