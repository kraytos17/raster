package assets

import "src:vmath"

// Flat XZ grid seen in NDC, front-facing with a +Y geometric normal.
// Analytic frame: +u runs along +X, +v along +Z, normal is +Y, so
// cross(N, T) is -Z and the handedness is -1 to recover +Z. Port of the
// C++ make_grid_mesh oracle, used by the shade-only bench mode.
make_grid_mesh :: proc(
	columns, rows: int,
	half_extent, near_z, far_z, uv_repeat: f32,
	allocator := context.allocator,
) -> Mesh {
	mesh := Mesh {
		positions = make([dynamic]vmath.Vec3f, 0, allocator),
		normals   = make([dynamic]vmath.Vec3f, 0, allocator),
		uvs       = make([dynamic]vmath.Vec2f, 0, allocator),
		tangents  = make([dynamic]vmath.Vec4f, 0, allocator),
		indices   = make([dynamic]u32, 0, allocator),
	}
	if columns == 0 || rows == 0 {
		return mesh
	}
	for row in 0 ..= rows {
		v := f32(row) / f32(rows)
		for column in 0 ..= columns {
			u := f32(column) / f32(columns)
			append(
				&mesh.positions,
				vmath.Vec3f{(u * 2 - 1) * half_extent, 0, far_z + (near_z - far_z) * v},
			)
			append(&mesh.normals, vmath.Vec3f{0, 1, 0})
			append(&mesh.uvs, vmath.Vec2f{u * uv_repeat, v * uv_repeat})
			append(&mesh.tangents, vmath.Vec4f{1, 0, 0, -1})
		}
	}

	stride := columns + 1
	for row in 0 ..< rows {
		for column in 0 ..< columns {
			top_left := u32(row * stride + column)
			top_right := top_left + 1
			bottom_left := u32((row + 1) * stride + column)
			bottom_right := bottom_left + 1
			append(&mesh.indices, bottom_left, bottom_right, top_right)
			append(&mesh.indices, bottom_left, top_right, top_left)
		}
	}
	return mesh
}
