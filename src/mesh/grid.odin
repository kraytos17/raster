package mesh

import "base:runtime"
import "src:vmath"

@(private = "file")
grid_vertices :: proc(
	mesh: ^Mesh,
	columns, rows: int,
	half_extent, near_z, far_z, uv_repeat: f32,
) {
	for row in 0 ..= rows {
		v := f32(row) / f32(rows)
		for column in 0 ..= columns {
			u := f32(column) / f32(columns)
			append(
				&mesh.positions,
				vmath.Vec3{(u * 2 - 1) * half_extent, 0, far_z + (near_z - far_z) * v},
			)
			append(&mesh.normals, vmath.Vec3{0, 1, 0})
			append(&mesh.uvs, vmath.Vec2{u * uv_repeat, v * uv_repeat})
			append(&mesh.tangents, vmath.Vec4{1, 0, 0, -1})
		}
	}
}

@(private = "file")
grid_cell :: proc(mesh: ^Mesh, stride, column, row: int) {
	top_left := u32(row * stride + column)
	top_right := top_left + 1
	bottom_left := u32((row + 1) * stride + column)
	bottom_right := bottom_left + 1
	append(&mesh.indices, bottom_left, bottom_right, top_right)
	append(&mesh.indices, bottom_left, top_right, top_left)
}

@(private = "file")
empty_grid :: proc(allocator: runtime.Allocator) -> Mesh {
	return Mesh {
		positions = make([dynamic]vmath.Vec3, 0, allocator),
		normals = make([dynamic]vmath.Vec3, 0, allocator),
		uvs = make([dynamic]vmath.Vec2, 0, allocator),
		tangents = make([dynamic]vmath.Vec4, 0, allocator),
		indices = make([dynamic]u32, 0, allocator),
	}
}

// Flat XZ grid seen in NDC, front-facing with a +Y geometric normal.
// Analytic frame: +u runs along +X, +v along +Z, normal is +Y, so
// cross(N, T) is -Z and the handedness is -1 to recover +Z.
make_grid :: proc(
	columns, rows: int,
	half_extent, near_z, far_z, uv_repeat: f32,
	allocator := context.allocator,
) -> Mesh {
	mesh := empty_grid(allocator)
	if columns == 0 || rows == 0 {
		return mesh
	}
	grid_vertices(&mesh, columns, rows, half_extent, near_z, far_z, uv_repeat)

	stride := columns + 1
	for row in 0 ..< rows {
		for column in 0 ..< columns {
			grid_cell(&mesh, stride, column, row)
		}
	}
	return mesh
}

// Tile-major variant of make_grid: identical vertices, but triangles
// are emitted tile by tile (tile_quads x tile_quads quads per tile) so
// consecutive index ranges are spatially compact. Chunk bounds built over
// these ranges stay tight, which are what makes whole chunks cheaply
// rejectable when they leave the frustum.
make_grid_tiled :: proc(
	columns, rows: int,
	half_extent, near_z, far_z, uv_repeat: f32,
	tile_quads: int,
	allocator := context.allocator,
) -> Mesh {
	mesh := empty_grid(allocator)
	if columns == 0 || rows == 0 || tile_quads == 0 {
		return mesh
	}
	grid_vertices(&mesh, columns, rows, half_extent, near_z, far_z, uv_repeat)

	stride := columns + 1
	tile_row := 0
	for tile_row < rows {
		tile_column := 0
		for tile_column < columns {
			row_end := min(tile_row + tile_quads, rows)
			column_end := min(tile_column + tile_quads, columns)
			for row in tile_row ..< row_end {
				for column in tile_column ..< column_end {
					grid_cell(&mesh, stride, column, row)
				}
			}
			tile_column += tile_quads
		}
		tile_row += tile_quads
	}
	return mesh
}

// The smallest box around a set of points.
Bounds :: struct {
	min, max: vmath.Vec3,
}

EMPTY_BOUNDS :: Bounds{{max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}}

grow :: proc(box: ^Bounds, positions: []vmath.Vec3) {
	for position in positions {
		for axis in 0 ..< 3 {
			box.min[axis] = min(box.min[axis], position[axis])
			box.max[axis] = max(box.max[axis], position[axis])
		}
	}
}
