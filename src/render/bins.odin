package render

import "core:slice"
import "src:render/floor"

RASTER_TILE_SIZE :: 16

// Compact CSR-style triangle lists, one stable input-order list per tile.
// Built once per frame and consumed by the tile rasterizer.
Tile_Bins :: struct {
	columns:          int,
	rows:             int,
	offsets:          [dynamic]int,
	triangle_indices: [dynamic]u64, // (worker << 32) | local
	worker_cursors:   [dynamic]int, // worker w owns [w*stride, (w+1)*stride)
}

tile_bins_destroy :: proc(bins: ^Tile_Bins) {
	delete(bins.offsets)
	delete(bins.triangle_indices)
	delete(bins.worker_cursors)
	bins^ = {}
}

tile_bin_count :: proc(bins: ^Tile_Bins) -> int {
	return bins.columns * bins.rows
}

// This tile's packed triangle indices in global input order.
tile_bin_indices :: proc(bins: ^Tile_Bins, tile: int) -> []u64 {
	if tile < 0 || tile >= tile_bin_count(bins) {
		return nil
	}
	return bins.triangle_indices[bins.offsets[tile]:bins.offsets[tile + 1]]
}

// Conservative half-open tile span for one axis: empty/offscreen boxes
// collapse to {0, 0}.
clamped_tile_range :: proc(minimum, maximum: i32, extent: int) -> (first, end: int) {
	lower := max(int(minimum), 0)
	upper := min(int(maximum), extent)
	if lower >= upper {
		return 0, 0
	}
	return lower / RASTER_TILE_SIZE, (upper - 1) / RASTER_TILE_SIZE + 1
}

@(private = "file")
pack_triangle_index :: proc(worker, local: int) -> u64 {
	return (u64(worker) << 32) | u64(local)
}

unpack_triangle_worker :: proc(packed: u64) -> int {
	return int(packed >> 32)
}

unpack_triangle_local :: proc(packed: u64) -> int {
	return int(packed & 0xFFFFFFFF)
}

// Reserves CSR storage for a viewport grid; per-frame tile content is
// rebuilt by bin_triangles below.
tile_bins_reserve :: proc(bins: ^Tile_Bins, width, height: int, triangle_reference_count: int) {
	columns := width / RASTER_TILE_SIZE + (1 if width % RASTER_TILE_SIZE != 0 else 0)
	rows := height / RASTER_TILE_SIZE + (1 if height % RASTER_TILE_SIZE != 0 else 0)
	bins.columns = columns
	bins.rows = rows
	tile_count := columns * rows
	if cap(bins.offsets) < tile_count + 1 {
		reserve(&bins.offsets, tile_count + 1)
	}
	if cap(bins.triangle_indices) < triangle_reference_count {
		reserve(&bins.triangle_indices, triangle_reference_count)
	}
}

Bin_Work_Ctx :: struct {
	bins:             ^Tile_Bins,
	worker_triangles: ^[dynamic][dynamic]floor.Prepared_Triangle,
	width, height:    int,
}

// Parallel counting-sort binning over per-worker triangle vectors. Worker w
// holds a contiguous slice of global input order, so concatenating the
// per-tile slices reproduces it exactly; packed indices reference the worker
// vectors directly, avoiding a merged copy.
bin_triangles :: proc(
	bins: ^Tile_Bins,
	worker_triangles: ^[dynamic][dynamic]floor.Prepared_Triangle,
	width, height: int,
	executor: ^Tile_Executor,
) {
	columns := width / RASTER_TILE_SIZE + (1 if width % RASTER_TILE_SIZE != 0 else 0)
	rows := height / RASTER_TILE_SIZE + (1 if height % RASTER_TILE_SIZE != 0 else 0)
	bins.columns = columns
	bins.rows = rows
	tile_count := columns * rows
	if columns == 0 || rows == 0 {
		clear(&bins.offsets)
		clear(&bins.triangle_indices)
		clear(&bins.worker_cursors)
		return
	}

	worker_count := len(worker_triangles)
	resize(&bins.offsets, tile_count + 1)
	slice.fill(bins.offsets[:], 0)
	stride := tile_count + 1
	resize(&bins.worker_cursors, worker_count * stride)
	ctx := Bin_Work_Ctx {
		bins             = bins,
		worker_triangles = worker_triangles,
		width            = width,
		height           = height,
	}

	executor_execute(Bin_Work_Ctx, executor, worker_count, &ctx, bin_count_worker)
	for tile in 0 ..< tile_count {
		running := bins.offsets[tile]
		for worker in 0 ..< worker_count {
			local := bins.worker_cursors[worker * stride:]
			count := local[tile + 1]
			local[tile] = running
			running += count
		}
		bins.offsets[tile + 1] = running
	}

	resize(&bins.triangle_indices, bins.offsets[tile_count])
	executor_execute(Bin_Work_Ctx, executor, worker_count, &ctx, bin_fill_worker)
}

@(private = "file")
bin_count_worker :: proc(ctx: ^Bin_Work_Ctx, worker: int) {
	c := ctx
	bins := c.bins
	stride := tile_bin_count(bins) + 1
	local := bins.worker_cursors[worker * stride:][:stride]
	slice.fill(local, 0)
	for triangle in c.worker_triangles[worker] {
		first_column, column_end := clamped_tile_range(
			triangle.setup.min_x,
			triangle.setup.max_x,
			c.width,
		)
		first_row, row_end := clamped_tile_range(
			triangle.setup.min_y,
			triangle.setup.max_y,
			c.height,
		)
		for row in first_row ..< row_end {
			for column in first_column ..< column_end {
				local[row * bins.columns + column + 1] += 1
			}
		}
	}
}

@(private = "file")
bin_fill_worker :: proc(ctx: ^Bin_Work_Ctx, worker: int) {
	c := ctx
	bins := c.bins
	stride := tile_bin_count(bins) + 1
	cursors := bins.worker_cursors[worker * stride:][:stride]
	chunk := c.worker_triangles[worker]
	for index in 0 ..< len(chunk) {
		first_column, column_end := clamped_tile_range(
			chunk[index].setup.min_x,
			chunk[index].setup.max_x,
			c.width,
		)
		first_row, row_end := clamped_tile_range(
			chunk[index].setup.min_y,
			chunk[index].setup.max_y,
			c.height,
		)
		for row in first_row ..< row_end {
			for column in first_column ..< column_end {
				tile := row * bins.columns + column
				bins.triangle_indices[cursors[tile]] = pack_triangle_index(worker, index)
				cursors[tile] += 1
			}
		}
	}
}
