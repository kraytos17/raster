package raster

import "core:testing"

@(test)
test_ndc_counter_clockwise_winding_is_front_facing :: proc(t: ^testing.T) {
	// In y-down pixels this triangle has negative shoelace area, which is
	// counter-clockwise as seen in NDC (y-up): the front-facing order.
	_, front_err := make_screen_triangle({10, 30}, {70, 30}, {40, 5})
	testing.expect_value(t, front_err, Setup_Error.None)
	_, back_err := make_screen_triangle({10, 30}, {40, 5}, {70, 30})
	testing.expect_value(t, back_err, Setup_Error.Backfacing)
}

@(test)
test_backfacing_and_degenerate_culled :: proc(t: ^testing.T) {
	// Negative shoelace in y-down pixels is counter-clockwise as seen in
	// NDC: the front-facing order. Positive shoelace is culled.
	front, front_err := make_screen_triangle({0, 0}, {0, 4}, {4, 0})
	testing.expect_value(t, front_err, Setup_Error.None)
	testing.expect(t, front.inv_area < 0, "negative twice-signed area")

	_, back_err := make_screen_triangle({0, 0}, {4, 0}, {0, 4})
	testing.expect_value(t, back_err, Setup_Error.Backfacing)

	_, degen_err := make_screen_triangle({0, 0}, {2, 0}, {4, 0})
	testing.expect_value(t, degen_err, Setup_Error.Degenerate)
}

@(test)
test_trivially_covered_region_is_conservative :: proc(t: ^testing.T) {
	big, big_err := make_screen_triangle({-10, -10}, {-10, 80}, {80, -10})
	testing.expect_value(t, big_err, Setup_Error.None)
	testing.expect(t, region_is_trivially_covered(big, 0, 0, 16, 16), "inside")
	testing.expect(t, region_is_trivially_covered(big, 16, 16, 32, 32), "inside")
	testing.expect(t, !region_is_trivially_covered(big, 0, 0, 64, 128), "straddles")

	small, small_err := make_screen_triangle({0, 0}, {0, 4}, {4, 0})
	testing.expect_value(t, small_err, Setup_Error.None)
	testing.expect(t, !region_is_trivially_covered(small, 0, 0, 16, 16), "not covered")
	testing.expect(t, !region_is_trivially_covered(small, 8, 8, 0, 0), "empty region")
}
