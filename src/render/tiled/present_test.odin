package tiled

import "core:slice"
import "core:testing"
import "src:memory"

@(test)
test_antialias_tiled_matches_one_pass :: proc(t: ^testing.T) {
	renderer: Tile_Renderer
	testing.expect(t, tile_renderer_init(&renderer, 4), "renderer init")
	defer tile_renderer_destroy(&renderer)

	// The second, smaller image reuses the renderer's buffer.
	for size in ([][2]int{{40, 40}, {32, 24}}) {
		color := make([]u32, size.x * size.y)
		defer delete(color)
		state: u32 = 7
		for &pixel in color {
			state = state * 1664525 + 1013904223
			pixel = state | 0xFF000000
		}
		original := slice.clone(color)
		defer delete(original)
		want := make([]u32, len(color))
		defer delete(want)
		fb := memory.Framebuffer {
			width  = size.x,
			height = size.y,
			color  = color,
		}
		memory.antialias_rows(&fb, want, 0, fb.height)

		pixels, ok := antialias_tiled(&fb, &renderer)
		testing.expect(t, ok, "filter runs")
		testing.expect_value(t, len(pixels), size.x * size.y)
		testing.expectf(t, slice.equal(pixels, want), "%v matches one pass", size)
		testing.expectf(t, slice.equal(color, original), "%v source unchanged", size)
	}
}
