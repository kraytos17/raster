package framebuffer

import "core:slice"
import "core:testing"
import color_space "src:color"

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
	lumas := make([]u8, luma_strip_length(width, height))
	defer delete(lumas)
	antialias_rows(&fb, lumas, out, 0, height)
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
	for size in ([][2]int{{1, 1}, {2, 2}, {3, 3}, {9, 3}, {10, 4}, {33, 24}, {34, 40}, {70, 50}}) {
		width, height := size.x, size.y
		color := make([]u32, width * height)
		defer delete(color)
		out := make([]u32, width * height)
		defer delete(out)
		state: u32 = 7
		for &pixel, i in color {
			state = state * 1664525 + 1013904223
			pixel = state | 0xFF000000
			// Slanted stripes below, whose edges run for several pixels.
			if i / width >= height / 2 {
				shade := u32(i % width / 9 + i / width / 7) % 3 * 100
				pixel = 0xFF000000 | shade * 0x010101 + state >> 30
			}
		}
		// In two row ranges, as workers do.
		fb := Framebuffer {
			width  = width,
			height = height,
			color  = color,
		}
		lumas := make([]u8, luma_strip_length(width, height))
		defer delete(lumas)
		antialias_rows(&fb, lumas, out, height / 2, height)
		antialias_rows(&fb, lumas, out, 0, height / 2)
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

@(private = "file")
luma :: #force_inline proc "contextless" (pixel: u32) -> int {
	return int(
		(((pixel >> 16) & 0xFF) * 77 + ((pixel >> 8) & 0xFF) * 150 + (pixel & 0xFF) * 29) >> 8,
	)
}

// The filter as defined for one interior pixel, from the colours alone: what
// antialias_rows must give.
@(private = "file")
antialias_pixel :: proc(color: []u32, width, height, x, y: int) -> u32 {
	i := y * width + x
	center := luma(color[i])
	north, south := luma(color[i - width]), luma(color[i + width])
	west, east := luma(color[i - 1]), luma(color[i + 1])
	highest := max(center, north, south, west, east)
	contrast := highest - min(center, north, south, west, east)
	if contrast * 8 < max(ANTIALIAS_MIN_CONTRAST * 8, highest) {
		return color[i]
	}

	north_west, north_east := luma(color[i - width - 1]), luma(color[i - width + 1])
	south_west, south_east := luma(color[i + width - 1]), luma(color[i + width + 1])
	horizontal :=
		abs(north_west + south_west - 2 * west) +
			2 * abs(north + south - 2 * center) +
			abs(north_east + south_east - 2 * east) >=
		abs(north_west + north_east - 2 * north) +
			2 * abs(west + east - 2 * center) +
			abs(south_west + south_east - 2 * south)

	// `along` steps down the edge, `across` to the pixel on its far side.
	along, across := 1, width
	before, after := north, south
	behind, ahead := x, width - 1 - x
	if !horizontal {
		along, across = width, 1
		before, after = west, east
		behind, ahead = y, height - 1 - y
	}

	gradient := abs(after - center)
	other := after
	if abs(before - center) >= gradient {
		gradient, other, across = abs(before - center), before, -across
	}

	// Lumas are summed over the pixel pair either side of the edge, so all
	// comparisons are doubled. The edge ends where the pair leaves the mean.
	pair := center + other
	follow :: #force_inline proc(
		color: []u32,
		start, step, across, limit, pair, gradient: int,
	) -> (
		distance, change: int,
	) {
		distance = min(limit, ANTIALIAS_SEARCH)
		for k in 1 ..= distance {
			at := start + k * step
			change = luma(color[at]) + luma(color[at + across]) - pair
			if abs(change) * 2 >= gradient {
				return k, change
			}
		}
		return distance, 0
	}

	back, back_change := follow(color, i, -along, across, behind, pair, gradient)
	forth, forth_change := follow(color, i, along, across, ahead, pair, gradient)
	near, change := back, back_change
	if forth < back {
		near, change = forth, forth_change
	}

	blend: f32
	// Blend only on the side of the edge that the nearer end cuts into.
	if change != 0 && (change < 0) != (center < other) {
		blend = 0.5 - (f32(near) - 0.5) / f32(back + forth - 1)
	}

	around := 2 * (north + south + west + east) + north_west + north_east + south_west + south_east
	// How far the pixel stands out from all its neighbours, 0 on a straight edge.
	thin := f32(abs(around - 12 * center) - 4 * contrast) / f32(8 * contrast)
	blend = max(blend, min(thin, 1) * ANTIALIAS_THIN_BLEND)
	near_side, far_side := color[i], color[i + across]
	result: u32 = 0xFF000000
	for shift := u32(0); shift < 24; shift += 8 {
		from := color_space.byte_to_linear((near_side >> shift) & 0xFF)
		to := color_space.byte_to_linear((far_side >> shift) & 0xFF)
		result |= color_space.encode_byte(from + (to - from) * blend) << shift
	}
	return result
}
