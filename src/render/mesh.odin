package render

import "src:assets"
import "src:raster"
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

Prepared_Triangle :: struct {
	setup:    raster.Screen_Triangle,
	vertices: [3]raster.Clip_Vertex,
}

// Per-vertex tangent, or (1,0,0,1) when the mesh has no frames.
tangent_or_default :: proc(mesh: ^assets.Mesh, vertex: int) -> vmath.Vec4 {
	if len(mesh.tangents) == len(mesh.positions) {
		return mesh.tangents[vertex]
	}
	return {1, 0, 0, 1}
}

// Per-vertex color, or white when the mesh carries no COLOR_0 data.
uv1_or_default :: proc(mesh: ^assets.Mesh, vertex: int) -> vmath.Vec2 {
	if len(mesh.uv1s) == len(mesh.positions) {
		return mesh.uv1s[vertex]
	}
	return {0, 0}
}

color_or_default :: proc(mesh: ^assets.Mesh, vertex: int) -> vmath.Vec4 {
	if len(mesh.colors) == len(mesh.positions) {
		return mesh.colors[vertex]
	}
	return {1, 1, 1, 1}
}

// Vertex fetch, finite check, and clip for one source triangle.
clip_source_triangle :: proc(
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
	triangle_index: int,
	guard_band: f32,
	fan: ^raster.Clip_Fan,
	stats: ^SceneRenderDiagnostics_Local = nil,
) -> bool {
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

	ua := uv1_or_default(mesh, ia)
	a.attrs[ATTR_UV1] = ua.x
	a.attrs[ATTR_UV1 + 1] = ua.y
	ub := uv1_or_default(mesh, ib)
	b.attrs[ATTR_UV1] = ub.x
	b.attrs[ATTR_UV1 + 1] = ub.y
	uc := uv1_or_default(mesh, ic)
	c.attrs[ATTR_UV1] = uc.x
	c.attrs[ATTR_UV1 + 1] = uc.y

	ca := color_or_default(mesh, ia)
	a.attrs[ATTR_COLOR] = ca.x
	a.attrs[ATTR_COLOR + 1] = ca.y
	a.attrs[ATTR_COLOR + 2] = ca.z
	a.attrs[ATTR_COLOR + 3] = ca.w

	cb := color_or_default(mesh, ib)
	b.attrs[ATTR_COLOR] = cb.x
	b.attrs[ATTR_COLOR + 1] = cb.y
	b.attrs[ATTR_COLOR + 2] = cb.z
	b.attrs[ATTR_COLOR + 3] = cb.w

	cc := color_or_default(mesh, ic)
	c.attrs[ATTR_COLOR] = cc.x
	c.attrs[ATTR_COLOR + 1] = cc.y
	c.attrs[ATTR_COLOR + 2] = cc.z
	c.attrs[ATTR_COLOR + 3] = cc.w
	if stats != nil {
		stats.source_triangles += 1
	}

	shared_reject := false
	err := raster.clip_triangle_into(a, b, c, guard_band, fan, &shared_reject)
	if err != .None {
		return false
	}
	if stats != nil {
		if shared_reject {
			stats.frustum_rejected_triangles += 1
		} else {
			stats.clipped_triangles += 1
		}
	}
	return true
}

// Double-sided fixup: a back-facing triangle (positive shoelace area in
// y-down screen space, mirroring make_screen_triangle_points) is swapped
// to front-facing and its normals/tangents negated so shading faces the
// viewer. No-op when single-sided or already front-facing.
fixup_backfacing :: proc(
	vertices: ^[3]raster.Clip_Vertex,
	screen: ^[3]raster.Screen_Point,
	inverse_w, reverse_z: ^[3]f32,
	double_sided: bool,
) {
	if !double_sided {
		return
	}

	area :=
		(screen[1].x - screen[0].x) * (screen[2].y - screen[0].y) -
		(screen[1].y - screen[0].y) * (screen[2].x - screen[0].x)
	if area <= 0 {
		return
	}

	vertices[1], vertices[2] = vertices[2], vertices[1]
	screen[1], screen[2] = screen[2], screen[1]
	inverse_w[1], inverse_w[2] = inverse_w[2], inverse_w[1]
	reverse_z[1], reverse_z[2] = reverse_z[2], reverse_z[1]
	for corner in 0 ..< 3 {
		for c in 0 ..< 3 {
			vertices[corner].attrs[ATTR_NORMAL + c] = -vertices[corner].attrs[ATTR_NORMAL + c]
			vertices[corner].attrs[ATTR_TANGENT + c] = -vertices[corner].attrs[ATTR_TANGENT + c]
		}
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
	prepared: ^[dynamic]Prepared_Triangle,
	local: ^SceneRenderDiagnostics_Local,
	clear_first: bool = true,
	double_sided: bool = false,
) -> bool {
	if clear_first {
		clear(prepared)
	}
	for triangle_index in begin ..< min(end, len(mesh.indices) / 3) {
		fan: raster.Clip_Fan
		ok := clip_source_triangle(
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

			fixup_backfacing(&vertices, &screen, &inverse_w, &reverse_z, double_sided)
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
	prepared: ^[dynamic]Prepared_Triangle,
	diagnostics: ^SceneRenderDiagnostics = nil,
	double_sided: bool = false,
) -> bool {
	local: SceneRenderDiagnostics_Local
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

	diagnostics_merge(&local, diagnostics)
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
	prepared: ^[dynamic]Prepared_Triangle,
	diagnostics: ^SceneRenderDiagnostics = nil,
	double_sided: bool = false,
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
			diagnostics_merge(&local, diagnostics)
			return false
		}
	}

	diagnostics_merge(&local, diagnostics)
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
	prepared: ^[dynamic]Prepared_Triangle,
	diagnostics: ^SceneRenderDiagnostics = nil,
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
