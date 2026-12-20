package render

import "core:testing"
import "src:render/floor"

@(test)
test_to_argb_clamps_and_rounds_half_up :: proc(t: ^testing.T) {
	testing.expect_value(t, to_argb({0, 0, 0}), u32(0xFF000000))
	testing.expect_value(t, to_argb({1, 1, 1}), u32(0xFFFFFFFF))
	// Out-of-range channels clamp.
	testing.expect_value(t, to_argb({-0.5, 2, 0.5}), u32(0xFF00FF80))
	// 0.5 * 255 = 127.5 rounds to 128.
	testing.expect_value(t, to_argb({0.5, 0.5, 0.5}), u32(0xFF808080))
}

@(test)
test_shadow_map_allocates_and_clears :: proc(t: ^testing.T) {
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	testing.expect_value(t, len(shadow.depth), floor.SHADOW_MAP_SIZE * floor.SHADOW_MAP_SIZE)
	shadow.depth[5] = 0.75
	floor.shadow_map_clear(&shadow)
	testing.expect_value(t, shadow.depth[5], f32(0))
}
