package meshprep

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "src:logs"
import meshes "src:mesh"
import "src:raster"
import "src:shade"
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
	mesh: ^meshes.Mesh,
	width, height: int,
	begin, end: int,
	out: ^[dynamic]shade.Shadow_Triangle,
	double_sided: bool,
) -> bool {
	last := min(end, len(mesh.indices) / 3)
	run: Projected = ---
	stats: shade.Stats_Local
	for triangle_index in begin ..< last {
		at := (triangle_index - begin) % DISCARD_LANES
		if at == 0 {
			count := min(DISCARD_LANES, last - triangle_index)
			discard_early(
				mvp,
				mesh,
				triangle_index,
				count,
				width,
				height,
				1,
				double_sided,
				&stats,
				&run,
			)
		}
		if run.dropped & (1 << uint(at)) != 0 {
			continue
		}
		if run.unclipped & (1 << uint(at)) != 0 {
			corners, _, z := projected_corners(&run, at)
			if raster.is_front_facing(corners) {
				bounds := shade.Pixel_Bounds {
					run.min_x[at],
					run.min_y[at],
					run.max_x[at],
					run.max_y[at],
				}
				if _, err := append(out, shade.Shadow_Triangle{corners, z, bounds}); err != nil {
					return out_of_memory(.Shadow, err)
				}
			}
			continue
		}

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
					logs.error(
						.Shadow,
						"shadow triangle %d has a corner behind the light: w %v %v %v",
						triangle_index,
						p[0].w,
						p[1].w,
						p[2].w,
					)
					return false
				}

				append_depth_triangle(p, width, height, out, double_sided) or_return
				continue
			}
		}

		// Partially clipped or non-finite: the clipper decides.
		fan: raster.Clip_Fan = ---
		err := raster.clip_triangle_into({pos = p[0]}, {pos = p[1]}, {pos = p[2]}, 1, &fan)
		if err != .None {
			logs.error(
				.Shadow,
				"shadow triangle %d of %d cannot be clipped: %v, corners %v %v %v (x y z w)",
				triangle_index,
				len(mesh.indices) / 3,
				err,
				p[0],
				p[1],
				p[2],
			)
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
			) or_return
		}
	}
	return true
}

@(private = "file")
append_depth_triangle :: proc(
	clip: [3]vmath.Vec4,
	width, height: int,
	out: ^[dynamic]shade.Shadow_Triangle,
	double_sided: bool,
) -> bool {
	reverse_z: [3]f32
	screen: [3]raster.Screen_Point
	for corner in 0 ..< 3 {
		inverse_w := 1 / clip[corner].w
		reverse_z[corner] = clip[corner].z * inverse_w
		screen[corner] = raster.viewport_to_screen(
			clip[corner].x * inverse_w,
			clip[corner].y * inverse_w,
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
			reverse_z[1], reverse_z[2] = reverse_z[2], reverse_z[1]
		}
	}

	corners := raster.fixed_corners(screen)
	setup, setup_err := raster.make_screen_triangle_fixed(corners, {1, 1, 1}, reverse_z)
	if setup_err == .None {
		triangle := shade.Shadow_Triangle{corners, reverse_z, shade.setup_bounds(&setup)}
		if _, err := append(out, triangle); err != nil {
			return out_of_memory(.Shadow, err)
		}
	}
	return true
}

// Logs that a list of triangles could not grow, and fails: an entry left out would
// leave others pointing past the end.
@(private = "file")
out_of_memory :: proc(area: logs.Area, err: runtime.Allocator_Error) -> bool {
	logs.error(area, "no memory for another triangle: %v", err)
	return false
}

// How a clipped triangle's winding is treated.
@(private = "file")
Winding :: enum {
	Front_Only,
	Double_Sided, // back faces turn around, with their normals
	Either, // lines and points have no facing: normals stay
}

// Viewport transform and setup of one clipped triangle.
@(private = "file")
append_prepared :: proc(
	vertices: [3]raster.Clip_Vertex,
	width, height: int,
	winding: Winding,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	local: ^shade.Stats_Local,
) -> bool {
	vertices := vertices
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
	if winding == .Either {
		area :=
			(screen[1].x - screen[0].x) * (screen[2].y - screen[0].y) -
			(screen[1].y - screen[0].y) * (screen[2].x - screen[0].x)
		if area > 0 {
			vertices[1], vertices[2] = vertices[2], vertices[1]
			screen[1], screen[2] = screen[2], screen[1]
			inverse_w[1], inverse_w[2] = inverse_w[2], inverse_w[1]
			reverse_z[1], reverse_z[2] = reverse_z[2], reverse_z[1]
		}
	} else {
		shade.fixup_backfacing(
			&vertices,
			&screen,
			&inverse_w,
			&reverse_z,
			winding == .Double_Sided,
		)
	}

	setup, setup_err := raster.make_screen_triangle(screen, inverse_w, reverse_z)
	if setup_err == .None {
		local.prepared_triangles += 1
		local.rasterized_triangle_submissions += 1
		triangle := shade.Prepared_Triangle {
			setup    = setup,
			vertices = vertices,
		}
		if _, err := append(prepared, triangle); err != nil {
			return out_of_memory(.Render, err)
		}
	}
	return true
}

// The quad, one pixel wide, that draws a line segment or a point: a segment
// runs from the first to the second index of its triple. A segment seen end-on
// draws as a point. Returns false on a clip error.
@(private = "file")
prepare_thin_primitive :: proc(
	$Ctx: typeid,
	vertex_fn: proc(
		user: ^Ctx,
		position: vmath.Vec3,
		uv: vmath.Vec2,
		normal: vmath.Vec3,
		tangent: vmath.Vec4,
	) -> raster.Clip_Vertex,
	user: ^Ctx,
	mesh: ^meshes.Mesh,
	width, height: int,
	guard_band: f32,
	index: int,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	local: ^shade.Stats_Local,
) -> bool {
	a := shade.shade_source_vertex(Ctx, vertex_fn, user, mesh, int(mesh.indices[index * 3]))
	b := shade.shade_source_vertex(Ctx, vertex_fn, user, mesh, int(mesh.indices[index * 3 + 1]))
	local.source_triangles += 1
	// The pixel direction from a to b, scaled by both w so that it holds for an
	// endpoint behind the eye.
	dx := (b.pos.x * a.pos.w - a.pos.x * b.pos.w) * f32(width)
	dy := (b.pos.y * a.pos.w - a.pos.y * b.pos.w) * f32(height)
	length := math.sqrt(dx * dx + dy * dy)
	quad: [4]raster.Clip_Vertex
	if mesh.topology == .Lines && length > 0 {
		// Half a pixel to each side.
		x, y := -dy / length / f32(width), dx / length / f32(height)
		quad = {a, b, b, a}
		for &vertex, corner in quad {
			side: f32 = -1 if corner < 2 else 1
			vertex.pos.x += side * x * vertex.pos.w
			vertex.pos.y += side * y * vertex.pos.w
		}
	} else {
		x, y := a.pos.w / f32(width), a.pos.w / f32(height)
		quad = {a, a, a, a}
		for &vertex, corner in quad {
			vertex.pos.x += x if corner == 1 || corner == 2 else -x
			vertex.pos.y += y if corner >= 2 else -y
		}
	}
	for half in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
		fan: raster.Clip_Fan = ---
		err := raster.clip_triangle_into(
			quad[half[0]],
			quad[half[1]],
			quad[half[2]],
			guard_band,
			&fan,
		)
		if err != .None {
			logs.error(
				.Render,
				"line or point %d of %d cannot be clipped: %v, ends %v %v (x y z w), guard band %v",
				index,
				len(mesh.indices) / 3,
				err,
				a.pos,
				b.pos,
				guard_band,
			)
			return false
		}
		for i in 0 ..< fan.count {
			append_prepared(fan.triangles[i], width, height, .Either, prepared, local) or_return
		}
	}
	return true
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
	mesh: ^meshes.Mesh,
	width, height: int,
	guard_band: f32,
	begin, end: int,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	local: ^shade.Stats_Local,
	clear_first: bool = true,
	double_sided: bool = false,
) -> bool {
	if clear_first {
		clear(prepared)
	}

	last := min(end, len(mesh.indices) / 3)
	run: Projected = ---
	run.dropped = 0
	for triangle_index in begin ..< last {
		if mesh.topology != .Triangles {
			if !prepare_thin_primitive(
				Ctx,
				vertex_fn,
				user,
				mesh,
				width,
				height,
				guard_band,
				triangle_index,
				prepared,
				local,
			) {
				return false
			}
			continue
		}

		at := (triangle_index - begin) % DISCARD_LANES
		when intrinsics.type_is_struct(Ctx) {
			if at == 0 {
				count := min(DISCARD_LANES, last - triangle_index)
				discard_early(
					user.model_view_projection,
					mesh,
					triangle_index,
					count,
					width,
					height,
					guard_band,
					double_sided,
					local,
					&run,
				)
			}
		}
		if run.dropped & (1 << uint(at)) != 0 {
			continue
		}

		fan: raster.Clip_Fan = ---
		ok := shade.clip_source_triangle(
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

		winding: Winding = .Double_Sided if double_sided else .Front_Only
		for clipped_index in 0 ..< fan.count {
			append_prepared(
				fan.triangles[clipped_index],
				width,
				height,
				winding,
				prepared,
				local,
			) or_return
		}
	}
	return true
}

// prepare_mesh_range_tracked for the camera pass, which leaves the attributes to
// shade.fetch_vertices. Clipped triangles, lines and points have none in the mesh:
// they go to `clipped` in full, which is list number `list`. `scratch` is room to work in.
prepare_pending_range :: proc(
	shader: ^shade.Shader,
	mesh: ^meshes.Mesh,
	draw: u32,
	width, height: int,
	begin, end: int,
	list: int,
	out: ^[dynamic]shade.Pending_Triangle,
	clipped: ^[dynamic]shade.Prepared_Triangle,
	scratch: ^[dynamic]shade.Prepared_Triangle,
	local: ^shade.Stats_Local,
	double_sided: bool,
) -> bool {
	last := min(end, len(mesh.indices) / 3)
	run: Projected = ---
	run.dropped, run.unclipped = 0, 0
	for triangle_index in begin ..< last {
		at := (triangle_index - begin) % DISCARD_LANES
		if at == 0 && mesh.topology == .Triangles {
			discard_early(
				shader.model_view_projection,
				mesh,
				triangle_index,
				min(DISCARD_LANES, last - triangle_index),
				width,
				height,
				1,
				double_sided,
				local,
				&run,
			)
		}

		bit := u32(1) << uint(at)
		if run.dropped & bit != 0 {
			continue
		}
		if run.unclipped & bit != 0 {
			local.source_triangles += 1
			local.clipped_triangles += 1
			corners, inverse_w, z := projected_corners(&run, at)
			if raster.is_front_facing(corners) {
				local.prepared_triangles += 1
				local.rasterized_triangle_submissions += 1
				pending := shade.Pending_Triangle {
					corners   = corners,
					inverse_w = inverse_w,
					z         = z,
					bounds    = {run.min_x[at], run.min_y[at], run.max_x[at], run.max_y[at]},
					draw      = draw,
					source    = u32(triangle_index),
					list      = -1,
					turned    = run.turned & bit != 0,
				}
				if _, err := append(out, pending); err != nil {
					return out_of_memory(.Render, err)
				}
			}
			continue
		}
		if !prepare_mesh_range_tracked(
			shade.Shader,
			shade.vertex,
			shader,
			mesh,
			width,
			height,
			1,
			triangle_index,
			triangle_index + 1,
			scratch,
			local,
			true,
			double_sided,
		) {
			return false
		}
		for &tri in scratch {
			// The whole triangle first: the pending one must not point at nothing.
			if _, err := append(clipped, tri); err != nil {
				return out_of_memory(.Render, err)
			}

			pending := shade.Pending_Triangle {
				z      = tri.setup.z_ndc,
				bounds = shade.setup_bounds(&tri.setup),
				draw   = draw,
				source = u32(len(clipped) - 1),
				list   = i16(list),
			}
			if _, err := append(out, pending); err != nil {
				return out_of_memory(.Render, err)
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
	mesh: ^meshes.Mesh,
	width, height: int,
	guard_band: f32,
	begin, end: int,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	diagnostics: ^shade.Stats = nil,
	double_sided: bool = false,
) -> bool {
	local: shade.Stats_Local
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

	shade.diagnostics_merge(&local, diagnostics)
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
	mesh: ^meshes.Mesh,
	width, height: int,
	guard_band: f32,
	model_view_projection: vmath.Mat4,
	chunks: []meshes.Chunk,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	diagnostics: ^shade.Stats = nil,
	double_sided: bool = false,
) -> bool {
	clear(prepared)
	local: shade.Stats_Local
	triangle_count := len(mesh.indices) / 3
	for chunk in chunks {
		local.source_chunks += 1
		if meshes.chunk_outside_clip_frustum(model_view_projection, chunk, guard_band) {
			local.frustum_rejected_chunks += 1
			continue
		}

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
			shade.diagnostics_merge(&local, diagnostics)
			return false
		}
	}

	shade.diagnostics_merge(&local, diagnostics)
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
	mesh: ^meshes.Mesh,
	width, height: int,
	guard_band: f32,
	prepared: ^[dynamic]shade.Prepared_Triangle,
	diagnostics: ^shade.Stats = nil,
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
