package framebuffer

import "core:slice"
import "core:testing"

@(private = "file")
W :: 24

@(private = "file")
H :: 12

@(private = "file")
BLACK :: u32(0xFF000000)

@(private = "file")
WHITE :: u32(0xFFFFFFFF)

@(private = "file")
smooth :: proc(color, out: []u32, width, height: int) {
	fb := Framebuffer {
		width  = width,
		height = height,
		color  = color,
	}
	antialias_rows(&fb, out, 0, height)
}

@(test)
test_antialias_keeps_flat_and_straight_edges :: proc(t: ^testing.T) {
	color, out: [W * H]u32
	slice.fill(color[:], 0xFF336699)
	smooth(color[:], out[:], W, H)
	testing.expect(t, out == color, "flat image")

	for &pixel, i in color {
		pixel = WHITE if i / W >= 6 else BLACK
	}
	smooth(color[:], out[:], W, H)
	testing.expect(t, out == color, "horizontal edge")

	for &pixel, i in color {
		pixel = WHITE if i % W >= 6 else BLACK
	}
	smooth(color[:], out[:], W, H)
	testing.expect(t, out == color, "vertical edge")
}

@(test)
test_antialias_turns_a_stair_step_into_a_ramp :: proc(t: ^testing.T) {
	color, out: [W * H]u32
	turned, turned_out: [W * H]u32
	for y in 0 ..< H {
		for x in 0 ..< W {
			color[y * W + x] = WHITE if y >= (6 if x < 12 else 5) else BLACK
			turned[x * H + y] = color[y * W + x]
		}
	}
	smooth(color[:], out[:], W, H)
	smooth(turned[:], turned_out[:], H, W)

	ramp := [W]u32 {
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		85,
		118,
		143,
		162,
		180,
		195,
		209,
		222,
		233,
		245,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
	}
	for y in 0 ..< H {
		for x in 0 ..< W {
			i := y * W + x
			want := BLACK | ramp[x] * 0x010101 if y == 5 else color[i]
			testing.expectf(t, out[i] == want, "(%d, %d): %x, want %x", x, y, out[i], want)
			testing.expectf(t, turned_out[x * H + y] == want, "turned (%d, %d)", x, y)
		}
	}
}

// Detail below the contrast threshold is left alone; a lone bright pixel is not.
@(test)
test_antialias_ignores_faint_detail :: proc(t: ^testing.T) {
	color, out: [W * H]u32
	slice.fill(color[:], 0xFF404040)
	at := 5 * W + 11
	color[at] = 0xFF4F4F4F
	smooth(color[:], out[:], W, H)
	testing.expect(t, out == color, "15 levels of contrast")

	color[at] = WHITE
	smooth(color[:], out[:], W, H)
	testing.expect(t, out[at] != WHITE, "lone pixel is softened")
}

@(test)
test_antialias_matches_the_single_pixel_filter :: proc(t: ^testing.T) {
	for size in ([][2]int{{1, 1}, {2, 2}, {3, 3}, {9, 3}, {10, 4}, {33, 24}}) {
		width, height := size.x, size.y
		color := make([]u32, width * height)
		defer delete(color)
		out := make([]u32, width * height)
		defer delete(out)
		state: u32 = 7
		for &pixel in color {
			state = state * 1664525 + 1013904223
			pixel = state | 0xFF000000
		}
		// In two row ranges, as workers do.
		fb := Framebuffer {
			width  = width,
			height = height,
			color  = color,
		}
		antialias_rows(&fb, out, height / 2, height)
		antialias_rows(&fb, out, 0, height / 2)
		for y in 0 ..< height {
			for x in 0 ..< width {
				i := y * width + x
				border := x == 0 || y == 0 || x == width - 1 || y == height - 1
				want := color[i] if border else antialias_pixel(color, width, height, x, y)
				testing.expectf(t, out[i] == want, "%v (%d, %d)", size, x, y)
			}
		}
	}
}
