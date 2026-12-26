package tiled

import "core:testing"

@(test)
test_tile_range_covers_exactly_the_touched_tiles :: proc(t: ^testing.T) {
	// Boxes are half open pixel spans on a 40 pixel axis: tiles 0, 1 and a
	// partial 2.
	cases := [?]struct {
		low, high:  i32,
		first, end: int,
	} {
		{0, 1, 0, 1},
		{0, 16, 0, 1},
		{15, 17, 0, 2},
		{16, 32, 1, 2},
		{39, 40, 2, 3},
		{-100, 100, 0, 3},
		{-5, 0, 0, 0},
		{40, 50, 0, 0},
		{8, 8, 0, 0},
		{20, 10, 0, 0},
	}
	for c in cases {
		first, end := clamped_tile_range(c.low, c.high, 40)
		testing.expectf(t, first == c.first && end == c.end, "%v: got %d..%d", c, first, end)
	}
}
