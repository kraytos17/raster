package tiled

import "core:sync"
import "src:executor"
import "src:mesh"
import "src:meshprep"
import "src:raster"
import "src:shade"
import "src:vmath"

// Sizes per-worker scratch for a triangle total. Reserve keeps capacity, so
// repeat frames with the same sizes allocate nothing.
@(private)
reserve_prepared :: proc(prepared: ^[dynamic][dynamic]$T, worker_count, triangle_count: int) {
	resize(prepared, worker_count)
	for &chunk in prepared {
		clear(&chunk)
		reserve(&chunk, triangle_count / worker_count + 64)
	}
}

// Appends the draw's visible triangle runs and returns their triangle total.
@(private)
append_work_ranges :: proc(
	ranges: ^[dynamic]Work_Range,
	range: Work_Range,
	chunks: []mesh.Chunk,
	mvp: vmath.Mat4,
	stats: ^shade.Stats_Local,
) -> (
	total: int,
) {
	triangle_count := len(range.mesh.indices) / 3
	range := range
	if len(chunks) == 0 {
		range.count = triangle_count
		append(ranges, range)
		return triangle_count
	}
	for chunk in chunks {
		stats.source_chunks += 1
		if mesh.chunk_outside_clip_frustum(mvp, chunk, 1) {
			stats.frustum_rejected_chunks += 1
			continue
		}

		range.first_triangle = chunk.first_triangle
		range.count =
			min(chunk.first_triangle + chunk.triangle_count, triangle_count) - chunk.first_triangle
		append(ranges, range)
		total += range.count
	}
	return total
}

Tiled_Prepare_Ctx :: struct {
	vertex_fn:    meshprep.Vertex_Fn,
	ranges:       []Work_Range,
	total:        int, // triangles across all ranges
	width:        int,
	height:       int,
	worker_count: int,
	out:          ^[dynamic][dynamic]shade.Prepared_Triangle,
	failed:       ^int, // atomic flag
	diagnostics:  ^[dynamic]shade.Stats_Local,
}

// Erased-storage boundary (like Tile_Fn): ctx storage is rebuilt per
// render call, so the cast below is the only type erasure left on this path.
tiled_prepare_worker :: proc(ctx: ^Tiled_Prepare_Ctx, worker: int) {
	floor_fn := cast(proc(
		user: ^shade.Shader,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex)ctx.vertex_fn
	tiled_prepare_worker_impl(shade.Shader, floor_fn, ctx, worker)
}

Tiled_Depth_Prepare_Ctx :: struct {
	ranges:       []Work_Range,
	total:        int, // triangles across all ranges
	mvp:          vmath.Mat4,
	size:         int, // of the square map
	worker_count: int,
	out:          ^[dynamic][dynamic]shade.Shadow_Triangle,
	failed:       ^int, // atomic flag
}

@(private)
tiled_depth_prepare_worker :: proc(c: ^Tiled_Depth_Prepare_Ctx, worker: int) {
	begin, end := executor.partition_range(c.total, c.worker_count, worker)
	offset := 0
	for range in c.ranges {
		if offset >= end {
			return
		}

		low, high := max(begin, offset), min(end, offset + range.count)
		if low < high {
			first := range.first_triangle + low - offset
			if !meshprep.prepare_depth_range(
				c.mvp,
				range.mesh,
				c.size,
				c.size,
				first,
				first + high - low,
				&c.out[worker],
				range.double_sided,
			) {
				sync.atomic_store(c.failed, 1)
				return
			}
		}
		offset += range.count
	}
}

// Prepares this worker's share of the range list, in list order, so the
// concatenated worker output stays in (draw, triangle) order.
@(private = "file")
tiled_prepare_worker_impl :: proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	c: ^Tiled_Prepare_Ctx,
	worker: int,
) {
	begin, end := executor.partition_range(c.total, c.worker_count, worker)
	prepared := &c.out[worker]
	scratch: shade.Stats_Local
	local := &scratch
	if c.diagnostics != nil {
		local = &c.diagnostics[worker]
	}

	offset := 0
	for range in c.ranges {
		if offset >= end {
			return
		}

		low, high := max(begin, offset), min(end, offset + range.count)
		if low < high {
			first := range.first_triangle + low - offset
			appended := len(prepared)
			if !meshprep.prepare_mesh_range_tracked(
				Ctx,
				vertex_fn,
				(^Ctx)(range.user),
				range.mesh,
				c.width,
				c.height,
				1,
				first,
				first + high - low,
				prepared,
				local,
				false,
				range.double_sided,
			) {
				sync.atomic_store(c.failed, 1)
				return
			}
			for &triangle in prepared[appended:] {
				triangle.draw = range.draw
			}
		}
		offset += range.count
	}
}
