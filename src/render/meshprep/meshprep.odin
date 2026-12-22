package meshprep

import "src:assets"
import "src:raster"
import "src:render/floor"
import "src:vmath"

// A shader's vertex stage: maps one mesh vertex to clip space plus its
// interpolated attributes. `user` carries the shader's uniforms. This
// erased form remains ONLY as storage inside Tiled_Prepare_Ctx; the
// prepare chain below is generic over the concrete shader type.
Vertex_Fn :: proc(
	user: rawptr,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex

// Core prepare with an explicit counter record: no merge happens here.
// Callers merge `local` into their diagnostics exactly once.
prepare_mesh_range_tracked :: proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	user: ^Ctx,
	mesh: ^assets.Mesh,
	width, height: int,
	guard_band: f32,
	begin, end: int,
	prepared: ^[dynamic]floor.Prepared_Triangle,
	local: ^floor.Stats_Local,
	clear_first: bool = true,
	double_sided: bool = false,
) -> bool {
	if clear_first {
		clear(prepared)
	}
	for triangle_index in begin ..< min(end, len(mesh.indices) / 3) {
		fan: raster.Clip_Fan = ---
		ok := floor.clip_source_triangle(
			Ctx,
			vertex_fn,
			user,
			mesh,
			triangle_index,
			guard_band,
			&fan,
			local,
		)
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

			floor.fixup_backfacing(&vertices, &screen, &inverse_w, &reverse_z, double_sided)
			setup, setup_err := raster.make_screen_triangle(screen, inverse_w, reverse_z)
			if setup_err == .None {
				local.prepared_triangles += 1
				local.rasterized_triangle_submissions += 1
				append(prepared, floor.Prepared_Triangle{setup = setup, vertices = vertices})
			}
		}
	}
	return true
}

// Clips and sets up source triangles in [begin, end), merging per-triangle
// counters into `diagnostics`. Returns false on a clip error.
prepare_mesh_range :: proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	user: ^Ctx,
	mesh: ^assets.Mesh,
	width, height: int,
	guard_band: f32,
	begin, end: int,
	prepared: ^[dynamic]floor.Prepared_Triangle,
	diagnostics: ^floor.Stats = nil,
	double_sided: bool = false,
) -> bool {
	local: floor.Stats_Local
	ok := prepare_mesh_range_tracked(
		Ctx,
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
		double_sided,
	)

	floor.diagnostics_merge(&local, diagnostics)
	return ok
}

// Chunked prepare: per-chunk frustum test in the given MVP, then the
// surviving triangles in ascending global order. Appends into `prepared`.
prepare_mesh_chunked :: proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	user: ^Ctx,
	mesh: ^assets.Mesh,
	width, height: int,
	guard_band: f32,
	model_view_projection: vmath.Mat4,
	chunks: []assets.SceneChunk,
	lod: vmath.Vec3,
	prepared: ^[dynamic]floor.Prepared_Triangle,
	diagnostics: ^floor.Stats = nil,
	double_sided: bool = false,
) -> bool {
	clear(prepared)
	local: floor.Stats_Local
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
			Ctx,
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
			double_sided,
		) {
			floor.diagnostics_merge(&local, diagnostics)
			return false
		}
	}

	floor.diagnostics_merge(&local, diagnostics)
	return true
}

// Clips and sets up every source triangle. Returns false on a clip error.
prepare_mesh :: proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	user: ^Ctx,
	mesh: ^assets.Mesh,
	width, height: int,
	guard_band: f32,
	prepared: ^[dynamic]floor.Prepared_Triangle,
	diagnostics: ^floor.Stats = nil,
	double_sided: bool = false,
) -> bool {
	return prepare_mesh_range(
		Ctx,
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
		double_sided,
	)
}
