package memory

import "core:testing"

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
