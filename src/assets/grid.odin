package assets

import cm "core:math"
import "src:vmath"

// A contiguous triangle range with a conservative object-space sphere. The
// sphere is built from every referenced vertex: safe for coarse rejection,
// not a tight meshlet bound.
SceneChunk :: struct {
	first_triangle: int,
	triangle_count: int,
	bounds_center:  vmath.Vec3f,
	bounds_radius:  f32,
}

chunk_distance_to :: proc(chunk: SceneChunk, point: vmath.Vec3f) -> f32 {
	return max(vmath.length(point - chunk.bounds_center) - chunk.bounds_radius, 0)
}

// Conservative AABB-centered sphere over one contiguous triangle range. An
// empty or out-of-range request yields a zero-triangle chunk, which
// valid_scene_chunks rejects. Call during scene setup, not per frame.
make_chunk_bounds :: proc(mesh: ^Mesh, first_triangle, triangle_count: int) -> SceneChunk {
	triangle_total := len(mesh.indices) / 3
	if triangle_count == 0 ||
	   first_triangle >= triangle_total ||
	   triangle_count > triangle_total - first_triangle {
		return SceneChunk{first_triangle = first_triangle}
	}

	minimum := vmath.Vec3f{cm.inf_f32(1), cm.inf_f32(1), cm.inf_f32(1)}
	maximum := -minimum
	for triangle in first_triangle ..< first_triangle + triangle_count {
		for corner in 0 ..< 3 {
			point := mesh.positions[mesh.indices[triangle * 3 + corner]]
			minimum.x = min(minimum.x, point.x)
			minimum.y = min(minimum.y, point.y)
			minimum.z = min(minimum.z, point.z)
			maximum.x = max(maximum.x, point.x)
			maximum.y = max(maximum.y, point.y)
			maximum.z = max(maximum.z, point.z)
		}
	}

	center := (minimum + maximum) * 0.5
	radius_squared: f32
	for triangle in first_triangle ..< first_triangle + triangle_count {
		for corner in 0 ..< 3 {
			point := mesh.positions[mesh.indices[triangle * 3 + corner]]
			radius_squared = max(radius_squared, vmath.length_squared(point - center))
		}
	}
	return SceneChunk {
		first_triangle = first_triangle,
		triangle_count = triangle_count,
		bounds_center = center,
		bounds_radius = cm.sqrt(radius_squared),
	}
}

// Partition a mesh into stable consecutive triangle ranges and precompute
// an AABB-centered sphere for each range. No chunks for an empty mesh or a
// zero requested chunk size. Call during scene setup, not per frame.
make_scene_chunks :: proc(
	mesh: ^Mesh,
	triangles_per_chunk: int,
	allocator := context.allocator,
) -> [dynamic]SceneChunk {
	chunks := make([dynamic]SceneChunk, 0, allocator)
	triangle_total := len(mesh.indices) / 3
	if triangles_per_chunk == 0 || triangle_total == 0 {
		return chunks
	}

	first := 0
	for first < triangle_total {
		count := min(triangles_per_chunk, triangle_total - first)
		append(&chunks, make_chunk_bounds(mesh, first, count))
		first += count
	}
	return chunks
}

valid_scene_chunks :: proc(chunks: []SceneChunk, triangle_count: int) -> bool {
	if len(chunks) == 0 {
		return true
	}

	expected_first := 0
	for chunk in chunks {
		if chunk.first_triangle != expected_first ||
		   chunk.triangle_count == 0 ||
		   chunk.first_triangle > triangle_count ||
		   chunk.triangle_count > triangle_count - chunk.first_triangle ||
		   !is_finite_f32(chunk.bounds_center.x) ||
		   !is_finite_f32(chunk.bounds_center.y) ||
		   !is_finite_f32(chunk.bounds_center.z) ||
		   !is_finite_f32(chunk.bounds_radius) ||
		   chunk.bounds_radius < 0 {
			return false
		}
		expected_first += chunk.triangle_count
	}
	return expected_first == triangle_count
}

// Conservative sphere-vs-canonical-clip-plane test. Each clip inequality is
// linear in object coordinates, so the transformed sphere's maximum plane
// distance is center_distance + radius * |plane.xyz|. Non-finite inputs and
// invalid bounds conservatively keep the chunk.
chunk_outside_clip_frustum :: proc(
	model_view_projection: vmath.Mat4f,
	chunk: SceneChunk,
	guard_band: f32 = 1.0,
) -> bool {
	if !is_finite_f32(guard_band) ||
	   guard_band < 1 ||
	   !is_finite_f32(chunk.bounds_radius) ||
	   chunk.bounds_radius < 0 {
		return false
	}

	center_clip := vmath.mul(
		model_view_projection,
		vmath.Vec4f{chunk.bounds_center.x, chunk.bounds_center.y, chunk.bounds_center.z, 1},
	)
	if !is_finite_f32(center_clip.x) ||
	   !is_finite_f32(center_clip.y) ||
	   !is_finite_f32(center_clip.z) ||
	   !is_finite_f32(center_clip.w) {
		return false
	}

	// Plane rows: left, right, bottom, top, near, far. Near/far are not
	// guard-scaled, matching the oracle.
	planes: [6][4]f32 = {
		{
			guard_band * center_clip.w + center_clip.x,
			guard_band * vmath.at(model_view_projection, 3, 0) +
			vmath.at(model_view_projection, 0, 0),
			guard_band * vmath.at(model_view_projection, 3, 1) +
			vmath.at(model_view_projection, 0, 1),
			guard_band * vmath.at(model_view_projection, 3, 2) +
			vmath.at(model_view_projection, 0, 2),
		},
		{
			guard_band * center_clip.w - center_clip.x,
			guard_band * vmath.at(model_view_projection, 3, 0) -
			vmath.at(model_view_projection, 0, 0),
			guard_band * vmath.at(model_view_projection, 3, 1) -
			vmath.at(model_view_projection, 0, 1),
			guard_band * vmath.at(model_view_projection, 3, 2) -
			vmath.at(model_view_projection, 0, 2),
		},
		{
			guard_band * center_clip.w + center_clip.y,
			guard_band * vmath.at(model_view_projection, 3, 0) +
			vmath.at(model_view_projection, 1, 0),
			guard_band * vmath.at(model_view_projection, 3, 1) +
			vmath.at(model_view_projection, 1, 1),
			guard_band * vmath.at(model_view_projection, 3, 2) +
			vmath.at(model_view_projection, 1, 2),
		},
		{
			guard_band * center_clip.w - center_clip.y,
			guard_band * vmath.at(model_view_projection, 3, 0) -
			vmath.at(model_view_projection, 1, 0),
			guard_band * vmath.at(model_view_projection, 3, 1) -
			vmath.at(model_view_projection, 1, 1),
			guard_band * vmath.at(model_view_projection, 3, 2) -
			vmath.at(model_view_projection, 1, 2),
		},
		{
			center_clip.z,
			vmath.at(model_view_projection, 2, 0),
			vmath.at(model_view_projection, 2, 1),
			vmath.at(model_view_projection, 2, 2),
		},
		{
			center_clip.w - center_clip.z,
			vmath.at(model_view_projection, 3, 0) - vmath.at(model_view_projection, 2, 0),
			vmath.at(model_view_projection, 3, 1) - vmath.at(model_view_projection, 2, 1),
			vmath.at(model_view_projection, 3, 2) - vmath.at(model_view_projection, 2, 2),
		},
	}
	for plane in planes {
		variation :=
			chunk.bounds_radius *
			cm.sqrt(plane[1] * plane[1] + plane[2] * plane[2] + plane[3] * plane[3])
		if !is_finite_f32(variation) || !is_finite_f32(plane[0]) {
			return false
		}
		if plane[0] + variation < 0 {
			return true
		}
	}
	return false
}

@(private = "file")
is_finite_f32 :: proc(value: f32) -> bool {
	return !cm.is_nan(value) && !cm.is_inf(value)
}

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

// Tile-major variant of make_grid_mesh: identical vertices, but triangles
// are emitted tile by tile (tile_quads x tile_quads quads per tile) so
// consecutive index ranges are spatially compact. Chunk bounds built over
// these ranges stay tight, which is what makes whole chunks cheaply
// rejectable when they leave the frustum.
make_grid_mesh_tiled :: proc(
	columns, rows: int,
	half_extent, near_z, far_z, uv_repeat: f32,
	tile_quads: int,
	allocator := context.allocator,
) -> Mesh {
	mesh := Mesh {
		positions = make([dynamic]vmath.Vec3f, 0, allocator),
		normals   = make([dynamic]vmath.Vec3f, 0, allocator),
		uvs       = make([dynamic]vmath.Vec2f, 0, allocator),
		tangents  = make([dynamic]vmath.Vec4f, 0, allocator),
		indices   = make([dynamic]u32, 0, allocator),
	}
	if columns == 0 || rows == 0 || tile_quads == 0 {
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
	emit_cell :: proc(mesh: ^Mesh, stride, column, row: int) {
		top_left := u32(row * stride + column)
		top_right := top_left + 1
		bottom_left := u32((row + 1) * stride + column)
		bottom_right := bottom_left + 1
		append(&mesh.indices, bottom_left, bottom_right, top_right)
		append(&mesh.indices, bottom_left, top_right, top_left)
	}

	tile_row := 0
	for tile_row < rows {
		tile_column := 0
		for tile_column < columns {
			row_end := min(tile_row + tile_quads, rows)
			column_end := min(tile_column + tile_quads, columns)
			for row in tile_row ..< row_end {
				for column in tile_column ..< column_end {
					emit_cell(&mesh, stride, column, row)
				}
			}
			tile_column += tile_quads
		}
		tile_row += tile_quads
	}
	return mesh
}
