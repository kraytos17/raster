package render

import "core:testing"
import "src:render/floor"

@(test)
test_shadow_map_allocates_and_clears :: proc(t: ^testing.T) {
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	testing.expect_value(t, len(shadow.depth), floor.SHADOW_MAP_SIZE * floor.SHADOW_MAP_SIZE)
	shadow.depth[5] = 0.75
	floor.shadow_map_clear(&shadow)
	testing.expect_value(t, shadow.depth[5], f32(0))
}
