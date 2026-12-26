package main

import "core:slice"
import "core:testing"

// Small dims keep the run instant; the bench itself covers large viewports.
@(private = "file")
WIDTH :: 64

@(private = "file")
HEIGHT :: 48

// The stages are only comparable if they all visit the same pixels.
@(test)
test_stages_agree_on_coverage :: proc(t: ^testing.T) {
	tri, ok := make_raster_stage_triangle(WIDTH, HEIGHT)
	testing.expect(t, ok, "stage triangle must set up")

	// Reversed Z: a cleared buffer passes and the depth written marks coverage.
	depth := make([]f32, WIDTH * HEIGHT, context.temp_allocator)
	counters: Raster_Stage_Counters
	raster_stage_render(tri, WIDTH, HEIGHT, depth, .No_Op, &counters)
	testing.expect_value(t, counters, Raster_Stage_Counters{})
	written := u64(slice.count(depth, 1))

	raster_stage_render(tri, WIDTH, HEIGHT, nil, .Mask_Count, &counters)
	raster_stage_render(tri, WIDTH, HEIGHT, nil, .Quad_Count, &counters)
	// Half of the 62x46 box the right triangle spans, give or take its edges.
	testing.expectf(t, written > 1350 && written < 1500, "%d pixels", written)
	testing.expect_value(t, counters.mask_visits, written)
	testing.expectf(
		t,
		counters.quads * 4 >= written && counters.quads * 2 < written,
		"%d quads",
		counters.quads,
	)

	// Counters accumulate across calls.
	once := counters
	raster_stage_render(tri, WIDTH, HEIGHT, nil, .Mask_Count, &counters)
	raster_stage_render(tri, WIDTH, HEIGHT, nil, .Quad_Count, &counters)
	testing.expect_value(t, counters.mask_visits, 2 * once.mask_visits)
	testing.expect_value(t, counters.quads, 2 * once.quads)
}

@(test)
test_stage_occluded_triangle_is_rejected :: proc(t: ^testing.T) {
	tri, ok := make_raster_stage_triangle(WIDTH, HEIGHT)
	testing.expect(t, ok, "stage triangle must set up")

	depth := make([]f32, WIDTH * HEIGHT, context.temp_allocator)
	slice.fill(depth, 2)
	counters: Raster_Stage_Counters
	raster_stage_render(tri, WIDTH, HEIGHT, depth, .Mask_Count, &counters)
	testing.expect_value(t, counters.mask_visits, u64(0))
	testing.expect_value(t, slice.count(depth, 2), len(depth))
}
