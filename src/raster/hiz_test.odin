package raster

import cm "core:math"
import "core:testing"

@(test)
test_depth_hierarchy_ranges_match_brute_force_on_partial_tile :: proc(t: ^testing.T) {
	WIDTH :: 33
	HEIGHT :: 19
	depth := make([]f32, WIDTH * HEIGHT)
	defer delete(depth)
	for y in 0 ..< HEIGHT {
		for x in 0 ..< WIDTH {
			depth[y * WIDTH + x] = f32((x * 13 + y * 7) % 97 + 1) / 100
		}
	}

	region := Raster_Region{16, 16, 32, 19}
	hiz: HiZ_Pyramid
	depth_hierarchy_build(&hiz, depth, WIDTH, region)
	queries := [4]Raster_Region {
		{16, 16, 32, 19},
		{16, 16, 20, 19},
		{20, 17, 31, 18},
		{0, 0, WIDTH, HEIGHT}, // clamps to the valid tile region
	}
	for query in queries {
		actual, valid := depth_hierarchy_min_rect(&hiz, query)
		testing.expect(t, valid, "intersecting range is valid")
		minimum := f32(1e30)
		for y in max(query.min_y, region.min_y) ..< min(query.max_y, region.max_y) {
			for x in max(query.min_x, region.min_x) ..< min(query.max_x, region.max_x) {
				minimum = min(minimum, depth[y * WIDTH + x])
			}
		}
		testing.expect_value(t, actual, minimum)
	}
	depth[16 * WIDTH + 20] = cm.sqrt(f32(-1))
	depth_hierarchy_build(&hiz, depth, WIDTH, region)
	minimum, valid := depth_hierarchy_min_rect(&hiz, Raster_Region{16, 16, 24, 17})
	testing.expect(t, valid, "NaN query is valid")
	testing.expect_value(t, minimum, f32(0))
	_, empty_valid := depth_hierarchy_min_rect(&hiz, Raster_Region{18, 17, 18, 19})
	testing.expect(t, !empty_valid, "empty query has no minimum")
}

@(test)
test_depth_hierarchy_updates_minimum_after_last_low_leaf :: proc(t: ^testing.T) {
	depth := make([]f32, 16 * 16)
	defer delete(depth)
	for &value in depth {
		value = 0.4
	}
	region := Raster_Region{0, 0, 16, 16}
	hiz: HiZ_Pyramid
	depth_hierarchy_build(&hiz, depth, 16, region)

	for y in 0 ..< 16 {
		for x in 0 ..< 16 {
			if x == 9 && y == 6 {
				continue
			}
			depth_hierarchy_update_pixel(&hiz, x, y, 0.9)
		}
	}
	minimum, valid := depth_hierarchy_min_rect(&hiz, region)
	testing.expect(t, valid, "whole tile query is valid")
	testing.expect_value(t, minimum, f32(0.4))

	depth_hierarchy_update_pixel(&hiz, 9, 6, 0.9)
	minimum, valid = depth_hierarchy_min_rect(&hiz, region)
	testing.expect(t, valid, "whole tile query remains valid")
	testing.expect_value(t, minimum, f32(0.9))
}

@(private = "file")
Hiz_Emit_Count :: struct {
	calls: int,
}

@(private = "file")
hiz_count_emit :: proc(user: ^Hiz_Emit_Count, quad_x, quad_y: int, quad: ^Quad_Barycentrics) {
	count := user
	if quad.visible_mask != 0 {
		count.calls += 1
	}
}

@(test)
test_depth_hierarchy_culling_is_conservative :: proc(t: ^testing.T) {
	region := Raster_Region{0, 0, 16, 16}
	depth := make([]f32, 16 * 16)
	defer delete(depth)
	for &value in depth {
		value = 0.8
	}
	hiz: HiZ_Pyramid
	depth_hierarchy_build(&hiz, depth, 16, region)

	far, far_err := make_screen_triangle(
		Screen_Point{2, 2},
		Screen_Point{2, 14},
		Screen_Point{14, 2},
		{1, 1, 1},
		{0.4, 0.4, 0.4},
	)
	testing.expect_value(t, far_err, Setup_Error.None)
	testing.expect(t, depth_hierarchy_culls_triangle(&hiz, far), "far triangle is fully occluded")

	depth_copy := make([]f32, len(depth))
	defer delete(depth_copy)
	copy(depth_copy, depth)
	count: Hiz_Emit_Count
	rasterize_triangle_quads(Hiz_Emit_Count, far, 16, 16, depth_copy, &count, hiz_count_emit)
	testing.expect_value(t, count.calls, 0)

	near := far
	near.z_ndc = {0.9, 0.9, 0.9}
	testing.expect(t, !depth_hierarchy_culls_triangle(&hiz, near), "near triangle may pass")

	// A hole in the queried rectangle forces a conservative false negative.
	depth[5 * 16 + 5] = 0
	depth_hierarchy_build(&hiz, depth, 16, region)
	testing.expect(t, !depth_hierarchy_culls_triangle(&hiz, far), "depth hole prevents culling")
	count = {}
	copy(depth_copy, depth)
	rasterize_triangle_quads(Hiz_Emit_Count, far, 16, 16, depth_copy, &count, hiz_count_emit)
	testing.expect(t, count.calls > 0, "hole admits a visible sample")

	uncertain := far
	uncertain.z_ndc[0] = cm.sqrt(f32(-1))
	testing.expect(
		t,
		!depth_hierarchy_culls_triangle(&hiz, uncertain),
		"non-finite depth never culls",
	)
}

@(test)
test_depth_hierarchy_min_rect_sees_rows_under_narrower_nodes :: proc(t: ^testing.T) {
	depth: [16 * 16]f32
	for &value in depth {
		value = 1
	}
	// Right of the 4x4 node, below the first 2x2 node of the query's top row.
	depth[2 * 16 + 4] = 0.25

	hiz: HiZ_Pyramid
	depth_hierarchy_build(&hiz, depth[:], 16, Raster_Region{0, 0, 16, 16})
	minimum, valid := depth_hierarchy_min_rect(&hiz, Raster_Region{0, 0, 6, 4})
	testing.expect(t, valid)
	testing.expect_value(t, minimum, f32(0.25))
}

@(test)
test_depth_hierarchy_min_rect_matches_brute_force_exhaustively :: proc(t: ^testing.T) {
	WIDTH :: 33
	HEIGHT :: 19
	depth := make([]f32, WIDTH * HEIGHT)
	defer delete(depth)
	for y in 0 ..< HEIGHT {
		for x in 0 ..< WIDTH {
			depth[y * WIDTH + x] = f32((x * 13 + y * 7) % 97 + 1) / 100
		}
	}

	region := Raster_Region{16, 16, 32, 19}
	hiz: HiZ_Pyramid
	depth_hierarchy_build(&hiz, depth, WIDTH, region)
	for y0 in 14 ..< 20 {
		for y1 in y0 ..< 21 {
			for x0 in 14 ..< 33 {
				for x1 in x0 ..< 35 {
					query := Raster_Region{x0, y0, x1, y1}
					actual, valid := depth_hierarchy_min_rect(&hiz, query)
					cx0 := max(x0, region.min_x)
					cy0 := max(y0, region.min_y)
					cx1 := min(x1, region.max_x)
					cy1 := min(y1, region.max_y)
					expected_valid := cx0 < cx1 && cy0 < cy1
					testing.expect_value(t, valid, expected_valid)
					if expected_valid {
						minimum: f32 = 1e30
						for y in cy0 ..< cy1 {
							for x in cx0 ..< cx1 {
								minimum = min(minimum, depth[y * WIDTH + x])
							}
						}
						testing.expect_value(t, actual, minimum)
					}
				}
			}
		}
	}

	// Full-tile constant depth: covers maximal aligned cells.
	full_depth := make([]f32, 16 * 16)
	defer delete(full_depth)
	for index in 0 ..< len(full_depth) {
		full_depth[index] = 0.5
	}
	full_region := Raster_Region{0, 0, 16, 16}
	depth_hierarchy_build(&hiz, full_depth, 16, full_region)
	for y0 in -1 ..< 17 {
		for y1 in y0 ..< 18 {
			for x0 in -1 ..< 17 {
				for x1 in x0 ..< 18 {
					query := Raster_Region{x0, y0, x1, y1}
					actual, valid := depth_hierarchy_min_rect(&hiz, query)
					cx0 := max(x0, 0)
					cy0 := max(y0, 0)
					cx1 := min(x1, 16)
					cy1 := min(y1, 16)
					expected_valid := cx0 < cx1 && cy0 < cy1
					testing.expect_value(t, valid, expected_valid)
					if expected_valid {
						testing.expect_value(t, actual, f32(0.5))
					}
				}
			}
		}
	}
}
