package render

import "core:testing"
import shadows "src:shadow"

@(test)
test_shadow_map_allocates_and_clears :: proc(t: ^testing.T) {
	shadow := shadows.init()
	defer shadows.destroy(&shadow)
	testing.expect_value(t, len(shadow.depth), shadows.MAP_SIZE * shadows.MAP_SIZE)
	shadow.depth[5] = 0.75
	shadows.clear_map(&shadow)
	testing.expect_value(t, shadow.depth[5], f32(0))
}
