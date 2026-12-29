package shade

import "src:framebuffer"
import meshes "src:mesh"
import "src:raster"

// Rasterizes one clipped triangle into the color and depth planes of `fb`.
draw_triangle :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^Shader,
	shading: Shading,
	a, b, c: raster.Clip_Vertex,
	stats: ^Stats_Local = nil,
) {
	inverse_w: [3]f32
	reverse_z: [3]f32
	screen: [3]raster.Screen_Point
	verts := [3]raster.Clip_Vertex{a, b, c}
	for corner in 0 ..< 3 {
		screen[corner], inverse_w[corner], reverse_z[corner] = raster.project(
			verts[corner].pos,
			fb.width,
			fb.height,
		)
	}

	fixup_backfacing(&verts, &screen, &inverse_w, &reverse_z, shader.material.double_sided)
	setup, err := raster.make_screen_triangle(screen, inverse_w, reverse_z)
	if err != .None {
		return
	}
	if stats != nil {
		stats.prepared_triangles += 1
	}
	tri := Prepared_Triangle {
		setup    = setup,
		vertices = verts,
	}

	rasterize_prepared(fb, shader, &tri, shading)
	if stats != nil {
		stats.rasterized_triangle_submissions += 1
	}
}

// Serial draw of the whole mesh. With chunks, only chunks surviving the
// frustum test are drawn, in order; without chunks every triangle is.
draw_mesh :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^Shader,
	mesh: ^meshes.Mesh,
	shading: Shading,
	diagnostics: ^Stats = nil,
	chunks: []meshes.Chunk = nil,
) -> bool {
	local: Stats_Local
	triangle_count := len(mesh.indices) / 3
	if len(chunks) == 0 {
		for triangle_index in 0 ..< triangle_count {
			if !draw_triangle_indexed(fb, shader, shading, mesh, triangle_index, &local) {
				diagnostics_merge(&local, diagnostics)
				return false
			}
		}

		diagnostics_merge(&local, diagnostics)
		return true
	}
	for chunk in chunks {
		local.source_chunks += 1
		if meshes.chunk_outside_clip_frustum(shader.model_view_projection, chunk, 1.0) {
			local.frustum_rejected_chunks += 1
			continue
		}

		for triangle_index in chunk.first_triangle ..< min(chunk.first_triangle + chunk.triangle_count, triangle_count) {
			if !draw_triangle_indexed(fb, shader, shading, mesh, triangle_index, &local) {
				diagnostics_merge(&local, diagnostics)
				return false
			}
		}
	}

	diagnostics_merge(&local, diagnostics)
	return true
}

@(private = "file")
draw_triangle_indexed :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^Shader,
	shading: Shading,
	mesh: ^meshes.Mesh,
	triangle_index: int,
	stats: ^Stats_Local,
) -> bool {
	fan: raster.Clip_Fan = ---
	ok := clip_source_triangle(Shader, vertex, shader, mesh, triangle_index, 1, &fan, stats)
	if !ok {
		return false
	}
	for clipped in 0 ..< fan.count {
		tri := fan.triangles[clipped]
		draw_triangle(fb, shader, shading, tri[0], tri[1], tri[2], stats)
	}
	return true
}
