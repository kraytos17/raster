package shade

import "core:simd"
import colors "src:color"
import "src:framebuffer"
import meshes "src:mesh"
import "src:raster"
import "src:shadow"
import "src:texture"
import "src:wide"

// Textured diffuse store for one or two quads of a draw: samples the base
// texture, lights it with the sun and shadow visibility, then writes the visible
// lanes. Lanes 0 to 3 are the first quad, 4 to 7 the second.
@(private)
store_diffuse_quads :: proc(
	color: []u32,
	hdr: [][3]f32,
	width: int,
	shader: ^Shader,
	quads: []Shading_Quad,
) {
	material := &shader.material
	base := &shader.texture.levels[0]
	bytes: [2][4]simd.f32x4
	visible: u32
	for quad, i in quads {
		set := 1 if material.base_texcoord == 1 else 0
		uv := quad.samples.uv1 if set == 1 else quad.samples.uv
		u, v := simd.to_array(uv.x), simd.to_array(uv.y)

		apply_uv_transform(&u, &v, material.base_transform)
		lods: [4]f32
		if quad.mixed == nil {
			derivatives := transform_derivatives(quad.derivatives[set], material.base_transform)
			lods = texture.mip_lod(derivatives, base.width, base.height)
		} else {
			room: texture.Lane_Derivatives = ---
			mixed := transform_mixed(&quad.mixed[set], material.base_transform, &room)
			for &lod, lane in lods {
				lod = texture.mip_lod(mixed.sets[mixed.of[lane]], base.width, base.height)
			}
		}

		bytes[i] = texture.sample_trilinear_bytes4_lods(shader.texture, u, v, lods)
		visible |= quad.visible << uint(4 * i)
	}

	// A single quad fills both halves; the second has no visible lanes.
	first, second := quads[0].samples, quads[len(quads) - 1].samples
	texel := join4(bytes[0], bytes[1])
	normal := join3(first.normal, second.normal)
	light := join4(first.light, second.light)
	vertex_color := join4(first.color, second.color)
	normal.x, normal.y, normal.z = wide.normalize(normal.x, normal.y, normal.z)
	sun := shader.sun_direction
	ndotl :=
		normal.x * simd.f32x8(sun.x) + normal.y * simd.f32x8(sun.y) + normal.z * simd.f32x8(sun.z)

	sunlight := simd.f32x8(shader.sun_scale)
	if shader.soft_shadow != nil {
		sunlight *= simd.from_array(
			shadow.soft_visibility_lanes(shader.soft_shadow, light, normal, sun, visible),
		)
	} else {
		sunlight = simd.select(shadow_lit_lanes(shader, light, ndotl), sunlight, simd.f32x8(0))
	}

	full := simd.f32x8(255)
	lit: Vec8x3
	lit.r, lit.g, lit.b = wide.apply_light_dot(
		texel[2] / full,
		texel[1] / full,
		texel[0] / full,
		ndotl,
		shader.ambient,
		sunlight,
	)

	lit.r *= vertex_color.r
	lit.g *= vertex_color.g
	lit.b *= vertex_color.b
	if hdr != nil && material.alpha_mode == .Opaque && visible == 0xFF {
		store_hdr_quads8(hdr, width, quads, lit)
		return
	}

	alphas := simd.to_array(texel[3] / full * simd.f32x8(material.alpha))
	red, green, blue := simd.to_array(lit.r), simd.to_array(lit.g), simd.to_array(lit.b)
	pixels: [8]u32
	if hdr == nil {
		pixels = wide.quantize_pack(lit.r, lit.g, lit.b)
	}
	for quad, i in quads {
		for corner in 0 ..< 4 {
			lane := 4 * i + corner
			a := alphas[lane]
			if visible & (1 << uint(lane)) == 0 ||
			   material.alpha_mode == .Mask && a < material.alpha_cutoff {
				continue
			}

			pixel := (quad.y + (corner >> 1)) * width + quad.x + (corner & 1)
			if quad.depth != nil {
				quad.depth[pixel] = quad.z[corner]
			}

			blend := material.alpha_mode == .Blend
			if hdr != nil {
				shaded := [3]f32{red[lane], green[lane], blue[lane]}
				under := &hdr[pixel]
				under^ = shaded * a + under^ * (1 - a) if blend else shaded
			} else if blend {
				src, dst := pixels[lane], color[pixel]
				sr := f32((src >> 16) & 0xFF)
				sg := f32((src >> 8) & 0xFF)
				sb := f32(src & 0xFF)
				dr := f32((dst >> 16) & 0xFF)
				dg := f32((dst >> 8) & 0xFF)
				db := f32(dst & 0xFF)
				color[pixel] = colors.pack(
					{sb * a + db * (1 - a), sg * a + dg * (1 - a), sr * a + dr * (1 - a), 255},
				)
			} else {
				color[pixel] = pixels[lane]
			}
		}
	}
}

// Rasterizes one clipped triangle with the diffuse shader into the color
// and depth planes of `fb`.
draw_floor_triangle :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^Shader,
	a, b, c: raster.Clip_Vertex,
	stats: ^Stats_Local = nil,
) {
	inverse_w: [3]f32
	reverse_z: [3]f32
	screen: [3]raster.Screen_Point
	verts := [3]raster.Clip_Vertex{a, b, c}
	for corner in 0 ..< 3 {
		clip := verts[corner].pos
		inverse_w[corner] = 1 / clip.w
		reverse_z[corner] = clip.z * inverse_w[corner]
		screen[corner] = raster.viewport_to_screen(
			clip.x * inverse_w[corner],
			clip.y * inverse_w[corner],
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

	rasterize_prepared(fb, shader, &tri, .Diffuse)
	if stats != nil {
		stats.rasterized_triangle_submissions += 1
	}
}

// Serial draw of the whole mesh. With chunks, only chunks surviving the
// frustum test are drawn, in order; without chunks every triangle is.
draw_floor_mesh :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^Shader,
	mesh: ^meshes.Mesh,
	diagnostics: ^Stats = nil,
	chunks: []meshes.Chunk = nil,
) -> bool {
	local: Stats_Local
	triangle_count := len(mesh.indices) / 3
	if len(chunks) == 0 {
		for triangle_index in 0 ..< triangle_count {
			if !draw_floor_triangle_indexed(fb, shader, mesh, triangle_index, &local) {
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
			if !draw_floor_triangle_indexed(fb, shader, mesh, triangle_index, &local) {
				diagnostics_merge(&local, diagnostics)
				return false
			}
		}
	}

	diagnostics_merge(&local, diagnostics)
	return true
}

@(private = "file")
draw_floor_triangle_indexed :: proc(
	fb: ^framebuffer.Framebuffer,
	shader: ^Shader,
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
		draw_floor_triangle(fb, shader, tri[0], tri[1], tri[2], stats)
	}
	return true
}
