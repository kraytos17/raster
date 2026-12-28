package tiled

import "core:sync"
import "src:executor"
import "src:logs"
import "src:mesh"
import "src:meshprep"
import "src:raster"
import "src:shade"
import "src:vmath"

// Sizes the scratch of `share_count` shares for a triangle total. Neither the
// lists nor their capacity ever shrink, so repeat frames allocate nothing.
@(private)
reserve_prepared :: proc(prepared: ^[dynamic][dynamic]$T, share_count, triangle_count: int) {
	if len(prepared) < share_count {
		resize(prepared, share_count)
	}
	for &chunk in prepared[:share_count] {
		clear(&chunk)
		reserve(&chunk, min(triangle_count / share_count + 64, RESERVED_TRIANGLES))
	}
}

// Most of a dense model is dropped early: longer lists grow when needed.
@(private = "file")
RESERVED_TRIANGLES :: 16384

// How many shares to prepare a triangle total in. Triangles in view are unevenly
// spread over a dense scene, so it is cut finer than one share per worker; each
// share costs a pass over the tiles, which few triangles would not repay.
@(private)
prepare_shares :: proc(worker_count, triangle_count, tile_count: int) -> int {
	if worker_count > 1 && triangle_count > 16 * tile_count {
		return 4 * worker_count
	}
	return worker_count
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

// Where a triangle was that could not be prepared: its number alone does not say in
// which draw.
@(private = "file")
log_failed_range :: proc(area: logs.Area, draw: u32, first, count: int) {
	logs.error(area, "in draw %d, triangles %d to %d", draw, first, first + count)
}

@(private)
Pending_Prepare_Ctx :: struct {
	state:         ^State, // its ranges, and lists for each share
	total:         int, // triangles across all ranges
	width, height: int,
	share_count:   int,
	failed:        ^int, // atomic flag
}

// Prepares one share of the camera pass, in list order, so the concatenated lists
// stay in (draw, triangle) order.
@(private)
pending_prepare_worker :: proc(c: ^Pending_Prepare_Ctx, share: int) {
	state := c.state
	begin, end := executor.partition_range(c.total, c.share_count, share)
	clear(&state.thread_clipped[share])
	offset := 0
	for range in state.work_ranges {
		if offset >= end {
			return
		}

		low, high := max(begin, offset), min(end, offset + range.count)
		if low < high {
			first := range.first_triangle + low - offset
			if !meshprep.prepare_pending_range(
				(^shade.Shader)(range.user),
				range.mesh,
				range.draw,
				c.width,
				c.height,
				first,
				first + high - low,
				share,
				&state.thread_pending[share],
				&state.thread_clipped[share],
				&state.thread_prepared[share],
				&state.thread_diagnostics[share],
				range.double_sided,
			) {
				log_failed_range(.Render, range.draw, first, high - low)
				sync.atomic_store(c.failed, 1)
				return
			}
		}
		offset += range.count
	}
}

Tiled_Prepare_Ctx :: struct {
	vertex_fn:   meshprep.Vertex_Fn,
	ranges:      []Work_Range,
	total:       int, // triangles across all ranges
	width:       int,
	height:      int,
	share_count: int,
	out:         ^[dynamic][dynamic]shade.Prepared_Triangle,
	failed:      ^int, // atomic flag
}

// Erased-storage boundary (like Tile_Fn): ctx storage is rebuilt per
// render call, so the cast below is the only type erasure left on this path.
tiled_prepare_worker :: proc(ctx: ^Tiled_Prepare_Ctx, share: int) {
	floor_fn := cast(proc(
		user: ^shade.Shader,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex)ctx.vertex_fn
	tiled_prepare_worker_impl(shade.Shader, floor_fn, ctx, share)
}

Tiled_Depth_Prepare_Ctx :: struct {
	ranges:      []Work_Range,
	total:       int, // triangles across all ranges
	mvp:         vmath.Mat4,
	size:        int, // of the square map
	share_count: int,
	out:         ^[dynamic][dynamic]shade.Shadow_Triangle,
	failed:      ^int, // atomic flag
}

@(private)
tiled_depth_prepare_worker :: proc(c: ^Tiled_Depth_Prepare_Ctx, share: int) {
	begin, end := executor.partition_range(c.total, c.share_count, share)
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
				&c.out[share],
				range.double_sided,
			) {
				log_failed_range(.Shadow, range.draw, first, high - low)
				sync.atomic_store(c.failed, 1)
				return
			}
		}
		offset += range.count
	}
}

// Prepares one share of the range list, in list order, so the
// concatenated output stays in (draw, triangle) order.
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
	share: int,
) {
	begin, end := executor.partition_range(c.total, c.share_count, share)
	prepared := &c.out[share]
	local: shade.Stats_Local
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
				&local,
				false,
				range.double_sided,
			) {
				log_failed_range(.Render, range.draw, first, high - low)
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
