package raster

import cm "core:math"
import "src:memory"

HIZ_LEVEL_COUNT :: 5
HIZ_NODE_COUNT :: 341
HIZ_LEVEL_OFFSETS :: [HIZ_LEVEL_COUNT]int{0, 256, 320, 336, 340}
HIZ_DEPTH_EPSILON :: f32(1.1920928955078125e-7)
HIZ_EMPTY_MIN :: f32(1e30)

// A fixed 16x16 reverse-Z minimum-depth pyramid. Level 0 contains leaves;
// each subsequent level reduces four children with min. `region` records the
// valid framebuffer portion of the tile; leaves outside it stay at far depth.
HiZ_Pyramid :: struct {
	min_depth: [HIZ_NODE_COUNT]f32,
	region:    Raster_Region,
}

// Builds a pyramid from the current depth plane. Non-finite or out-of-viewport
// samples are treated as zero, so they can never falsely prove occlusion.
depth_hierarchy_build :: proc(
	hiz: ^HiZ_Pyramid,
	depth: []f32,
	viewport_width: int,
	region: Raster_Region,
) {
	hiz^ = {}
	hiz.region = region
	for local_y in 0 ..< memory.TILE_SIZE {
		for local_x in 0 ..< memory.TILE_SIZE {
			x := region.min_x + local_x
			y := region.min_y + local_y
			value: f32
			if x < region.max_x && y < region.max_y && x >= 0 && y >= 0 && viewport_width > 0 {
				index := y * viewport_width + x
				if index >= 0 && index < len(depth) {
					candidate := depth[index]
					if depth_hierarchy_finite(candidate) {
						value = candidate
					}
				}
			}
			hiz.min_depth[local_y * memory.TILE_SIZE + local_x] = value
		}
	}

	level_offsets := HIZ_LEVEL_OFFSETS
	for level in 1 ..< HIZ_LEVEL_COUNT {
		parent_width := memory.TILE_SIZE >> uint(level)
		child_width := parent_width * 2
		child_offset := level_offsets[level - 1]
		parent_offset := level_offsets[level]
		for y in 0 ..< parent_width {
			for x in 0 ..< parent_width {
				child_x := x * 2
				child_y := y * 2
				minimum := min(
					hiz.min_depth[child_offset + child_y * child_width + child_x],
					hiz.min_depth[child_offset + child_y * child_width + child_x + 1],
					hiz.min_depth[child_offset + (child_y + 1) * child_width + child_x],
					hiz.min_depth[child_offset + (child_y + 1) * child_width + child_x + 1],
				)
				hiz.min_depth[parent_offset + y * parent_width + x] = minimum
			}
		}
	}
}

// Called only after a successful reverse-Z store (new depth > old depth).
// Since depth values only increase within a frame, a parent whose minimum is
// unchanged proves every higher ancestor remains unchanged too.
depth_hierarchy_update_pixel :: proc(hiz: ^HiZ_Pyramid, x, y: int, z: f32) {
	if x < hiz.region.min_x ||
	   x >= hiz.region.max_x ||
	   y < hiz.region.min_y ||
	   y >= hiz.region.max_y {
		return
	}
	if !depth_hierarchy_finite(z) {
		return
	}

	local_x := x - hiz.region.min_x
	local_y := y - hiz.region.min_y
	leaf_index := local_y * memory.TILE_SIZE + local_x
	if z <= hiz.min_depth[leaf_index] {
		return
	}

	hiz.min_depth[leaf_index] = z
	level_offsets := HIZ_LEVEL_OFFSETS
	for level in 1 ..< HIZ_LEVEL_COUNT {
		parent_width := memory.TILE_SIZE >> uint(level)
		child_width := parent_width * 2
		child_offset := level_offsets[level - 1]
		parent_offset := level_offsets[level]
		parent_x := local_x >> uint(level)
		parent_y := local_y >> uint(level)
		child_x := parent_x * 2
		child_y := parent_y * 2
		parent_index := parent_offset + parent_y * parent_width + parent_x
		minimum := min(
			hiz.min_depth[child_offset + child_y * child_width + child_x],
			hiz.min_depth[child_offset + child_y * child_width + child_x + 1],
			hiz.min_depth[child_offset + (child_y + 1) * child_width + child_x],
			hiz.min_depth[child_offset + (child_y + 1) * child_width + child_x + 1],
		)
		if minimum == hiz.min_depth[parent_index] {
			break
		}
		hiz.min_depth[parent_index] = minimum
	}
}

// Returns the exact minimum over a framebuffer-space half-open rectangle.
// This helper is exposed for deterministic pyramid-query tests.
depth_hierarchy_min_rect :: proc(
	hiz: ^HiZ_Pyramid,
	region: Raster_Region,
) -> (
	minimum: f32,
	valid: bool,
) {
	x0 := max(region.min_x, hiz.region.min_x)
	y0 := max(region.min_y, hiz.region.min_y)
	x1 := min(region.max_x, hiz.region.max_x)
	y1 := min(region.max_y, hiz.region.max_y)
	if x0 >= x1 || y0 >= y1 {
		return 0, false
	}

	minimum = hiz_min_node(
		hiz,
		HIZ_LEVEL_COUNT - 1,
		0,
		0,
		x0 - hiz.region.min_x,
		y0 - hiz.region.min_y,
		x1 - hiz.region.min_x,
		y1 - hiz.region.min_y,
	)
	return minimum, true
}

// Rejects only if every pixel in the clipped screen-space bounding rectangle
// is at least as near as the conservative upper bound for every triangle
// depth sample. The rectangle may include uncovered pixels; that only makes
// the test more conservative.
depth_hierarchy_culls_triangle :: proc(hiz: ^HiZ_Pyramid, tri: Screen_Triangle) -> bool {
	z0, z1, z2 := tri.z_ndc[0], tri.z_ndc[1], tri.z_ndc[2]
	if !depth_hierarchy_finite(z0) || !depth_hierarchy_finite(z1) || !depth_hierarchy_finite(z2) {
		return false
	}

	depth_scale := max(1, abs(z0) + abs(z1) + abs(z2))
	depth_upper_bound := max(z0, z1, z2) + 32 * HIZ_DEPTH_EPSILON * depth_scale
	if !depth_hierarchy_finite(depth_upper_bound) {
		return false
	}

	triangle_region := Raster_Region {
		min_x = int(tri.min_x),
		min_y = int(tri.min_y),
		max_x = int(tri.max_x),
		max_y = int(tri.max_y),
	}

	minimum, valid := depth_hierarchy_min_rect(hiz, triangle_region)
	return valid && depth_hierarchy_finite(minimum) && minimum >= depth_upper_bound
}

@(private = "file")
depth_hierarchy_finite :: proc(value: f32) -> bool {
	return !cm.is_nan(value) && !cm.is_inf(value)
}

@(private = "file")
hiz_min_node :: proc(
	hiz: ^HiZ_Pyramid,
	level: int,
	node_x, node_y: int,
	query_x0, query_y0, query_x1, query_y1: int,
) -> f32 {
	node_size := 1 << uint(level)
	node_x0 := node_x * node_size
	node_y0 := node_y * node_size
	node_x1 := node_x0 + node_size
	node_y1 := node_y0 + node_size
	if node_x0 >= query_x1 || node_y0 >= query_y1 || node_x1 <= query_x0 || node_y1 <= query_y0 {
		return HIZ_EMPTY_MIN
	}

	level_width := memory.TILE_SIZE >> uint(level)
	level_offsets := HIZ_LEVEL_OFFSETS
	node_index := level_offsets[level] + node_y * level_width + node_x
	if query_x0 <= node_x0 && node_x1 <= query_x1 && query_y0 <= node_y0 && node_y1 <= query_y1 {
		return hiz.min_depth[node_index]
	}
	if level == 0 {
		return hiz.min_depth[node_index]
	}

	minimum := HIZ_EMPTY_MIN
	for dy in 0 ..< 2 {
		for dx in 0 ..< 2 {
			minimum = min(
				minimum,
				hiz_min_node(
					hiz,
					level - 1,
					node_x * 2 + dx,
					node_y * 2 + dy,
					query_x0,
					query_y0,
					query_x1,
					query_y1,
				),
			)
		}
	}
	return minimum
}
