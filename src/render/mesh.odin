package render

import "src:assets"
import "src:raster"
import "src:vmath"

// A shader's vertex stage: maps one mesh vertex to clip space plus its
// interpolated attributes. `user` carries the shader's uniforms.
Vertex_Fn :: proc(
	user: rawptr,
	position: vmath.Vec3f,
	uv: vmath.Vec2f,
	normal: vmath.Vec3f,
	tangent: vmath.Vec4f,
) -> raster.Clip_Vertex

Prepared_Triangle :: struct {
	setup:    raster.Screen_Triangle,
	vertices: [3]raster.Clip_Vertex,
}

// Per-vertex tangent, or (1,0,0,1) when the mesh has no frames.
tangent_or_default :: proc(mesh: ^assets.Mesh, vertex: int) -> vmath.Vec4f {
	if len(mesh.tangents) == len(mesh.positions) {
		return mesh.tangents[vertex]
	}
	return {1, 0, 0, 1}
}

// Vertex fetch, finite check, and clip for one source triangle. Returns the
// clipped fan; ok is false only on a clipper error (matching the C++ bool).
clip_source_triangle :: proc(
	vertex_fn: Vertex_Fn,
	user: rawptr,
	mesh: ^assets.Mesh,
	triangle_index: int,
	guard_band: f32,
	stats: ^SceneRenderDiagnostics_Local = nil,
) -> (
	fan: raster.Clip_Fan,
	ok: bool,
) {
	base := triangle_index * 3
	ia := int(mesh.indices[base])
	ib := int(mesh.indices[base + 1])
	ic := int(mesh.indices[base + 2])
	a := vertex_fn(
		user,
		mesh.positions[ia],
		mesh.uvs[ia],
		mesh.normals[ia],
		tangent_or_default(mesh, ia),
	)
	b := vertex_fn(
		user,
		mesh.positions[ib],
		mesh.uvs[ib],
		mesh.normals[ib],
		tangent_or_default(mesh, ib),
	)
	c := vertex_fn(
		user,
		mesh.positions[ic],
		mesh.uvs[ic],
		mesh.normals[ic],
		tangent_or_default(mesh, ic),
	)
	if stats != nil {
		stats.source_triangles += 1
	}

	clipped, err := raster.clip_triangle(a, b, c, guard_band)
	if err != .None {
		return {}, false
	}
	if stats != nil {
		if clipped.count == 0 && raster.clip_shared_outcode_reject(a, b, c, guard_band) {
			stats.frustum_rejected_triangles += 1
		} else {
			stats.clipped_triangles += 1
		}
	}
	return clipped, true
}

// Core prepare with an explicit counter record: no merge happens here.
// Callers merge `local` into their diagnostics exactly once.
prepare_mesh_range_tracked :: proc(
	vertex_fn: Vertex_Fn,
	user: rawptr,
	mesh: ^assets.Mesh,
	width, height: int,
	guard_band: f32,
	begin, end: int,
	prepared: ^[dynamic]Prepared_Triangle,
	local: ^SceneRenderDiagnostics_Local,
	clear_first: bool = true,
) -> bool {
	if clear_first {
		clear(prepared)
	}
	for triangle_index in begin ..< min(end, len(mesh.indices) / 3) {
		fan, ok := clip_source_triangle(vertex_fn, user, mesh, triangle_index, guard_band, local)
		if !ok {
			return false
		}
		for clipped_index in 0 ..< fan.count {
			vertices := fan.triangles[clipped_index]
			inverse_w: [3]f32
			reverse_z: [3]f32
			screen: [3]raster.Screen_Point
			for corner in 0 ..< 3 {
				clip := vertices[corner].pos
				inverse_w[corner] = 1 / clip.w
				reverse_z[corner] = clip.z * inverse_w[corner]
				screen[corner] = raster.viewport_to_screen(
					clip.x * inverse_w[corner],
					clip.y * inverse_w[corner],
					width,
					height,
				)
			}

			setup, setup_err := raster.make_screen_triangle(screen, inverse_w, reverse_z)
			if setup_err == .None {
				local.prepared_triangles += 1
				local.rasterized_triangle_submissions += 1
				append(prepared, Prepared_Triangle{setup = setup, vertices = vertices})
			}
		}
	}
	return true
}

// Clips and sets up source triangles in [begin, end), merging per-triangle
// counters into `diagnostics`. Returns false on a clip error.
prepare_mesh_range :: proc(
	vertex_fn: Vertex_Fn,
	user: rawptr,
	mesh: ^assets.Mesh,
	width, height: int,
	guard_band: f32,
	begin, end: int,
	prepared: ^[dynamic]Prepared_Triangle,
	diagnostics: ^SceneRenderDiagnostics = nil,
) -> bool {
	local: SceneRenderDiagnostics_Local
	ok := prepare_mesh_range_tracked(
		vertex_fn,
		user,
		mesh,
		width,
		height,
		guard_band,
		begin,
		end,
		prepared,
		&local,
		true,
	)

	diagnostics_merge(&local, diagnostics)
	return ok
}

// Chunked prepare: per-chunk frustum test in the given MVP, then the
// surviving triangles in ascending global order. Appends into `prepared`.
prepare_mesh_chunked :: proc(
	vertex_fn: Vertex_Fn,
	user: rawptr,
	mesh: ^assets.Mesh,
	width, height: int,
	guard_band: f32,
	model_view_projection: vmath.Mat4f,
	chunks: []assets.SceneChunk,
	lod: vmath.Vec3f,
	prepared: ^[dynamic]Prepared_Triangle,
	diagnostics: ^SceneRenderDiagnostics = nil,
) -> bool {
	clear(prepared)
	local: SceneRenderDiagnostics_Local
	triangle_count := len(mesh.indices) / 3
	for chunk in chunks {
		local.source_chunks += 1
		if assets.chunk_outside_clip_frustum(model_view_projection, chunk, guard_band) {
			local.frustum_rejected_chunks += 1
			continue
		}

		_ = assets.chunk_distance_to(chunk, lod)
		end := min(chunk.first_triangle + chunk.triangle_count, triangle_count)
		if !prepare_mesh_range_tracked(
			vertex_fn,
			user,
			mesh,
			width,
			height,
			guard_band,
			chunk.first_triangle,
			end,
			prepared,
			&local,
			false,
		) {
			diagnostics_merge(&local, diagnostics)
			return false
		}
	}

	diagnostics_merge(&local, diagnostics)
	return true
}

// Clips and sets up every source triangle. Returns false on a clip error.
prepare_mesh :: proc(
	vertex_fn: Vertex_Fn,
	user: rawptr,
	mesh: ^assets.Mesh,
	width, height: int,
	guard_band: f32,
	prepared: ^[dynamic]Prepared_Triangle,
	diagnostics: ^SceneRenderDiagnostics = nil,
) -> bool {
	return prepare_mesh_range(
		vertex_fn,
		user,
		mesh,
		width,
		height,
		guard_band,
		0,
		len(mesh.indices) / 3,
		prepared,
		diagnostics,
	)
}
