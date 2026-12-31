package mesh

import cm "core:math"
import "src:vmath"

// A contiguous triangle range with a conservative object-space sphere. The
// sphere is built from every referenced vertex: safe for coarse rejection,
// not a tight meshlet bound.
Chunk :: struct {
	first_triangle: int,
	triangle_count: int,
	bounds_center:  vmath.Vec3,
	bounds_radius:  f32,
}

// Conservative AABB-centered sphere over one contiguous triangle range. An
// empty or out-of-range request yields a zero-triangle chunk, which
// valid_scene_chunks rejects. Call during scene setup, not per frame.
make_bounds :: proc(mesh: ^Mesh, first_triangle, triangle_count: int) -> Chunk {
	triangle_total := len(mesh.indices) / 3
	if triangle_count == 0 ||
	   first_triangle >= triangle_total ||
	   triangle_count > triangle_total - first_triangle {
		return Chunk{first_triangle = first_triangle}
	}

	minimum := vmath.Vec3{cm.inf_f32(1), cm.inf_f32(1), cm.inf_f32(1)}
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

	radius := cm.sqrt(radius_squared)
	// Huge coordinates overflow the sphere; one without bounds is never culled.
	if !is_finite_f32(radius) ||
	   !is_finite_f32(center.x) ||
	   !is_finite_f32(center.y) ||
	   !is_finite_f32(center.z) {
		center, radius = {}, max(f32)
	}
	return Chunk {
		first_triangle = first_triangle,
		triangle_count = triangle_count,
		bounds_center = center,
		bounds_radius = radius,
	}
}

// Partition a mesh into stable consecutive triangle ranges and precompute
// an AABB-centered sphere for each range. No chunks for an empty mesh or a
// zero requested chunk size. Call during scene setup, not per frame.
make_chunks :: proc(
	mesh: ^Mesh,
	triangles_per_chunk: int,
	allocator := context.allocator,
) -> [dynamic]Chunk {
	chunks := make([dynamic]Chunk, 0, allocator)
	triangle_total := len(mesh.indices) / 3
	if triangles_per_chunk == 0 || triangle_total == 0 {
		return chunks
	}

	first := 0
	for first < triangle_total {
		count := min(triangles_per_chunk, triangle_total - first)
		append(&chunks, make_bounds(mesh, first, count))
		first += count
	}
	return chunks
}

valid_chunks :: proc(chunks: []Chunk, triangle_count: int) -> bool {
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
	model_view_projection: vmath.Mat4,
	chunk: Chunk,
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
		vmath.Vec4{chunk.bounds_center.x, chunk.bounds_center.y, chunk.bounds_center.z, 1},
	)
	if !is_finite_f32(center_clip.x) ||
	   !is_finite_f32(center_clip.y) ||
	   !is_finite_f32(center_clip.z) ||
	   !is_finite_f32(center_clip.w) {
		return false
	}

	// Plane rows: left, right, bottom, top, near, far. Near/far are not
	// guard-scaled.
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
