package raster

import "core:testing"

// Front-facing is counter-clockwise as seen in NDC (y-up), which is negative
// shoelace area in y-down pixels.
@(test)
test_setup_culls_back_facing_and_degenerate_triangles :: proc(t: ^testing.T) {
	cases := []struct {
		a, b, c: Screen_Point,
		err:     Setup_Error,
	} {
		{{0, 0}, {0, 4}, {4, 0}, .None},
		{{10, 30}, {70, 30}, {40, 5}, .None},
		{{0, 0}, {4, 0}, {0, 4}, .Backfacing},
		{{10, 30}, {40, 5}, {70, 30}, .Backfacing},
		{{0, 0}, {2, 0}, {4, 0}, .Degenerate},
		{{3, 3}, {3, 3}, {3, 3}, .Degenerate},
		// Closer together than the 28.4 subpixel grid.
		{{1, 1}, {1.01, 1}, {1, 1.01}, .Degenerate},
	}
	for c in cases {
		_, err := make_screen_triangle(c.a, c.b, c.c)
		testing.expectf(t, err == c.err, "%v %v %v: got %v want %v", c.a, c.b, c.c, err, c.err)
	}
}

@(test)
test_viewport_maps_ndc_to_top_down_pixels :: proc(t: ^testing.T) {
	cases := [][2]Screen_Point {
		{{-1, 1}, {0, 0}},
		{{1, -1}, {640, 480}},
		{{0, 0}, {320, 240}},
		{{-0.5, -0.5}, {160, 360}},
	}
	for c in cases {
		testing.expect_value(t, viewport_to_screen(c[0].x, c[0].y, 640, 480), c[1])
	}
}
