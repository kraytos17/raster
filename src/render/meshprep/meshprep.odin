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

// Position-only counterpart of prepare_mesh_range_tracked for depth passes:
// same clipping (guard band 1), winding fix and setup, so the depth written is
// identical. Appends to `out`; returns false on a clip error.
prepare_depth_range :: proc(
	mvp: vmath.Mat4,
	mesh: ^assets.Mesh,
	width, height: int,
	begin, end: int,
	out: ^[dynamic]floor.Shadow_Triangle,
	double_sided: bool,
) -> bool {
	for triangle_index in begin ..< min(end, len(mesh.indices) / 3) {
		p: [3]vmath.Vec4
		for corner in 0 ..< 3 {
			position := mesh.positions[mesh.indices[triangle_index * 3 + corner]]
			p[corner] = vmath.mul(mvp, vmath.Vec4{position.x, position.y, position.z, 1})
		}

		if raster.is_finite_vec4(p[0]) &&
		   raster.is_finite_vec4(p[1]) &&
		   raster.is_finite_vec4(p[2]) {
			code_a := raster.clip_outcode(p[0], 1)
			code_b := raster.clip_outcode(p[1], 1)
			code_c := raster.clip_outcode(p[2], 1)
			if code_a & code_b & code_c != 0 {
				continue
			}
			if code_a | code_b | code_c == 0 {
				if p[0].w <= 0 || p[1].w <= 0 || p[2].w <= 0 {
					return false
				}
				append_depth_triangle(p, width, height, out, double_sided)
				continue
			}
		}

		// Partially clipped or non-finite: the clipper decides.
		fan: raster.Clip_Fan = ---
		if raster.clip_triangle_into({pos = p[0]}, {pos = p[1]}, {pos = p[2]}, 1, &fan) != .None {
			return false
		}
		for i in 0 ..< fan.count {
			t := &fan.triangles[i]
			append_depth_triangle(
				{t[0].pos, t[1].pos, t[2].pos},
				width,
				height,
				out,
				double_sided,
			)
		}
	}
	return true
}

@(private = "file")
append_depth_triangle :: proc(
	clip: [3]vmath.Vec4,
	width, height: int,
	out: ^[dynamic]floor.Shadow_Triangle,
	double_sided: bool,
) {
	inverse_w: [3]f32
	reverse_z: [3]f32
	screen: [3]raster.Screen_Point
	for corner in 0 ..< 3 {
		inverse_w[corner] = 1 / clip[corner].w
		reverse_z[corner] = clip[corner].z * inverse_w[corner]
		screen[corner] = raster.viewport_to_screen(
			clip[corner].x * inverse_w[corner],
			clip[corner].y * inverse_w[corner],
			width,
			height,
		)
	}

	if double_sided {
		area :=
			(screen[1].x - screen[0].x) * (screen[2].y - screen[0].y) -
			(screen[1].y - screen[0].y) * (screen[2].x - screen[0].x)
		if !(area <= 0) {
			screen[1], screen[2] = screen[2], screen[1]
			inverse_w[1], inverse_w[2] = inverse_w[2], inverse_w[1]
			reverse_z[1], reverse_z[2] = reverse_z[2], reverse_z[1]
		}
	}
	setup, setup_err := raster.make_screen_triangle(screen, inverse_w, reverse_z)
	if setup_err == .None {
		append(out, floor.Shadow_Triangle{setup = setup})
	}
}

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
