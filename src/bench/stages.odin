package main

import "src:raster"

Raster_Stage_Kind :: enum {
	No_Op,
	Mask_Count,
	Quad_Count,
}

Raster_Stage_Counters :: struct {
	mask_visits: u64,
	quads:       u64,
}

make_raster_stage_triangle :: proc(width, height: int) -> (tri: raster.Screen_Triangle, ok: bool) {
	setup, err := raster.make_screen_triangle_points(
		{{1, 1}, {1, f32(height - 1)}, {f32(width - 1), 1}},
		{1, 1, 1},
		{0.5, 0.5, 0.5},
	)
	if err != .None {
		return {}, false
	}

	setup.z_ndc = {1, 1, 1}
	return setup, true
}

// One stage pass over the triangle. Depth may be nil (stages without a
// depth buffer); counters accumulate across calls.
raster_stage_render :: proc(
	tri: raster.Screen_Triangle,
	width, height: int,
	depth: []f32,
	kind: Raster_Stage_Kind,
	counters: ^Raster_Stage_Counters,
) {
	region := raster.Raster_Region{0, 0, width, height}
	switch kind {
	case .No_Op:
		raster.rasterize_triangle_quads(
			Raster_Stage_Counters,
			tri,
			width,
			height,
			depth,
			nil,
			emit_stage_noop,
			region,
		)
	case .Mask_Count:
		raster.rasterize_triangle_quads(
			Raster_Stage_Counters,
			tri,
			width,
			height,
			depth,
			counters,
			emit_stage_mask,
			region,
		)
	case .Quad_Count:
		raster.rasterize_triangle_quads(
			Raster_Stage_Counters,
			tri,
			width,
			height,
			depth,
			counters,
			emit_stage_count,
			region,
		)
	}
}

@(private = "file")
emit_stage_noop :: proc(
	user: ^Raster_Stage_Counters,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {  }

@(private = "file")
emit_stage_mask :: proc(
	user: ^Raster_Stage_Counters,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {
	counters := user
	bits := quad.visible_mask
	for lane in 0 ..< 4 {
		if bits & (1 << uint(lane)) != 0 {
			counters.mask_visits += 1
		}
	}
}

@(private = "file")
emit_stage_count :: proc(
	user: ^Raster_Stage_Counters,
	quad_x, quad_y: int,
	quad: ^raster.Quad_Barycentrics,
) {
	counters := user
	counters.quads += 1
}
