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
