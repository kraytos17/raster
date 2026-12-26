package vmath

import "core:testing"

@(test)
test_fixed_point_conversion_and_pixel_centers :: proc(t: ^testing.T) {
	testing.expect_value(t, to_fixed(0.0), i32(0))
	testing.expect_value(t, to_fixed(0.5), i32(8))
	testing.expect_value(t, to_fixed(-0.5), i32(-8))
	testing.expect_value(t, to_fixed(1.5), i32(24))
	testing.expect_value(t, pixel_center(0), i32(8))
	testing.expect_value(t, pixel_center(-1), i32(-8))
	testing.expect_value(t, pixel_center(7), i32(120))
}

@(test)
test_fixed_point_rounding_ties_to_even_and_saturates :: proc(t: ^testing.T) {
	// Sixteenths of these values: exact halves round to even.
	cases := [?][2]f32 {
		{0.5, 0},
		{1.5, 2},
		{2.5, 2},
		{3.5, 4},
		{-0.5, 0},
		{-2.5, -2},
		{-3.5, -4},
		{2.3, 2},
		{2.7, 3},
		{-2.7, -3},
	}
	for c in cases {
		testing.expect_value(t, to_fixed(c.x / 16), i32(c.y))
	}
	testing.expect_value(t, to_fixed(8388608.0), i32(134217728))
	// Out-of-range and NaN inputs convert to INT32_MIN like cvttps.
	testing.expect_value(t, to_fixed(1e30), min(i32))
	testing.expect_value(t, to_fixed(-1e30), min(i32))
	zero := 0.0 // runtime NaN: constant 0.0/0.0 would not compile
	testing.expect_value(t, to_fixed(f32(zero / zero)), min(i32))
	// Boundary neighbors: largest exactly-representable products below 2^31
	// convert; anything rounding to 2^31 hits the out-of-range path.
	// (Note 134217727.0f is not exactly representable — it rounds to 2^27.)
	testing.expect_value(t, to_fixed(134217720.0), i32(2147483520))
	testing.expect_value(t, to_fixed(134217728.0), min(i32))
}

// Floor, not truncation: negative coordinates round down too.
@(test)
test_pixel_floor_rounds_down :: proc(t: ^testing.T) {
	divisions := [][3]i32{{7, 2, 3}, {-7, 2, -4}, {7, -2, -4}, {-7, -2, 3}, {-8, 2, -4}, {0, 5, 0}}
	for c in divisions {
		got := floor_div(c[0], c[1])
		testing.expectf(t, got == c[2], "floor_div(%d, %d) = %d", c[0], c[1], got)
	}
	for pixel in i32(-3) ..= 3 {
		center := pixel_center(pixel)
		testing.expect_value(t, pixel_floor(center), pixel)
		testing.expect_value(t, pixel_floor(center + 15), pixel)
		testing.expect_value(t, pixel_floor(center - 1), pixel - 1)
	}
}

@(test)
test_edge_function_deltas_are_exact :: proc(t: ^testing.T) {
	// Triangle A(1,1) B(9,1) C(1,5) in pixels; all values hand-derived.
	ax, ay := i32(16), i32(16)
	bx, by := i32(144), i32(16)
	cx, cy := i32(16), i32(80)

	area := edge_function(ax, ay, bx, by, i64(cx), i64(cy))
	testing.expect_value(t, area, i64(8192))

	// Center of pixel (2, 2).
	px, py := i64(40), i64(40)
	e01 := edge_function(ax, ay, bx, by, px, py)
	e12 := edge_function(bx, by, cx, cy, px, py)
	e20 := edge_function(cx, cy, ax, ay, px, py)
	testing.expect_value(t, e01, i64(3072))
	testing.expect_value(t, e12, i64(3584))
	testing.expect_value(t, e20, i64(1536))
	testing.expect_value(t, e01 + e12 + e20, area)

	// One-pixel steps change each edge by exactly the analytic deltas.
	step_x_01 := edge_step_x(ay, by)
	step_y_01 := edge_step_y(ax, bx)
	testing.expect_value(t, step_x_01, i64(0))
	testing.expect_value(t, step_y_01, i64(2048))
	testing.expect_value(t, edge_function(ax, ay, bx, by, px + 16, py), e01 + step_x_01)
	testing.expect_value(t, edge_function(ax, ay, bx, by, px, py + 16), e01 + step_y_01)

	testing.expect_value(t, edge_step_y(bx, cx), i64(-2048))
	step_x_12 := edge_step_x(by, cy)
	testing.expect_value(t, step_x_12, i64(-1024))
	testing.expect_value(t, edge_function(bx, by, cx, cy, px + 16, py), e12 + step_x_12)

	// Barycentric weights reproduce the sample position (2.5, 2.5).
	inv_area := 1.0 / f32(area)
	l0 := f32(e12) * inv_area
	l1 := f32(e20) * inv_area
	l2 := 1.0 - l0 - l1
	testing.expect_value(t, l0, f32(0.4375))
	testing.expect_value(t, l1, f32(0.1875))
	testing.expect_value(t, l2, f32(0.375))
}

@(test)
test_top_left_rule_classifies_edges :: proc(t: ^testing.T) {
	// Edge-direction classification is winding-independent.
	testing.expect(t, is_top_or_left_edge(0, 0, 16, 0), "horizontal, interior below")
	testing.expect(t, !is_top_or_left_edge(16, 0, 0, 0), "horizontal, interior above")
	testing.expect(t, !is_top_or_left_edge(0, 0, 16, 16), "down-right diagonal")
	testing.expect(t, is_top_or_left_edge(16, 16, 0, 0), "up-left diagonal")
	testing.expect(t, !is_top_or_left_edge(0, 0, 0, 16), "down vertical")
	testing.expect(t, is_top_or_left_edge(0, 16, 0, 0), "up vertical")
	testing.expect_value(t, edge_bias(0, 0, 16, 0), i64(0))
	testing.expect_value(t, edge_bias(0, 0, 16, 16), i64(1))
}
