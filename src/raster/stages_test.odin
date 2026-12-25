package raster

import "core:slice"
import "core:testing"

// Fixed dims keep the run instant; the bench itself covers large viewports.
STAGE_TEST_WIDTH :: 64

STAGE_TEST_HEIGHT :: 48

@(test)
test_stage_triangle_setup :: proc(t: ^testing.T) {
	tri, ok := make_raster_stage_triangle(STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT)
	testing.expect(t, ok, "stage triangle must set up")
	testing.expect_value(t, tri.z_ndc, [3]f32{1, 1, 1})
}

@(test)
test_stage_counters_cover_and_repeat :: proc(t: ^testing.T) {
	tri, ok := make_raster_stage_triangle(STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT)
	testing.expect(t, ok, "stage triangle must set up")

	counters: Raster_Stage_Counters
	raster_stage_render(tri, STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT, nil, .Mask_Count, &counters)
	testing.expect(t, counters.mask_visits > 0, "mask stage must visit lanes")
	raster_stage_render(tri, STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT, nil, .Quad_Count, &counters)
	testing.expect(t, counters.quads > 0, "count stage must see quads")

	// Deterministic: a second identical run accumulates the same deltas.
	second: Raster_Stage_Counters
	raster_stage_render(tri, STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT, nil, .Mask_Count, &second)
	raster_stage_render(tri, STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT, nil, .Quad_Count, &second)
	testing.expect_value(t, second, counters)
}

@(test)
test_stage_reject_writes_nothing :: proc(t: ^testing.T) {
	tri, ok := make_raster_stage_triangle(STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT)
	testing.expect(t, ok, "stage triangle must set up")

	depth := make([]f32, STAGE_TEST_WIDTH * STAGE_TEST_HEIGHT, context.temp_allocator)
	slice.fill(depth, 1.0)
	counters: Raster_Stage_Counters
	raster_stage_render(tri, STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT, depth, .No_Op, &counters)
	for value in depth {
		testing.expect_value(t, value, f32(1.0))
	}

	slice.fill(depth, 0.0)
	raster_stage_render(tri, STAGE_TEST_WIDTH, STAGE_TEST_HEIGHT, depth, .No_Op, &counters)
	writes := 0
	for value in depth {
		if value > 0.0 {
			writes += 1
		}
	}
	testing.expect(t, writes > 0, "pass stage must write depth")
}
