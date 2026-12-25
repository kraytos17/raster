package floor

import simd "core:simd"
import "src:assets"
import "src:memory"
import "src:memory/texture"
import "src:raster"
import "src:vmath"
import "src:wide"

store_diffuse_quad :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	visible: u32,
	quad_x, quad_y: int,
	samples: ^Quad_Samples,
	derivatives: texture.Quad_Derivatives,
) {
	uv := samples.uv1 if shader.material.base_texcoord == 1 else samples.uv
	base_u, base_v := simd.to_array(uv.x), simd.to_array(uv.y)
	apply_uv_transform(&base_u, &base_v, shader.material.base_transform)
	base := &shader.texture.levels[0]
	lod := texture.mip_lod(derivatives, base.width, base.height)
	packed := texture.sample_trilinear_quad4_lod(shader.texture, base_u, base_v, lod)
	red, green, blue: [4]f32
	lane_sun: [4]f32
	discarded: [4]bool
	lane_alpha: [4]f32
	for lane in 0 ..< 4 {
		red[lane] = f32((packed[lane] >> 16) & 0xFF) / 255
		green[lane] = f32((packed[lane] >> 8) & 0xFF) / 255
		blue[lane] = f32(packed[lane] & 0xFF) / 255
		lane_alpha[lane] = f32((packed[lane] >> 24) & 0xFF) / 255 * shader.material.alpha
		discarded[lane] =
			shader.material.alpha_mode == .Mask && lane_alpha[lane] < shader.material.alpha_cutoff
	}

	normal: [3]simd.f32x4
	normal.x, normal.y, normal.z = wide.normalize(
		samples.normal.x,
		samples.normal.y,
		samples.normal.z,
	)
	sun := shader.sun_direction
	ndotl :=
		normal.x * simd.f32x4(sun.x) + normal.y * simd.f32x4(sun.y) + normal.z * simd.f32x4(sun.z)
	if shader.soft_shadow != nil {
		visibility := soft_shadow_visibility_lanes(
			shader.soft_shadow,
			samples.light,
			normal,
			sun,
			visible,
		)
		lane_sun = shader.sun_scale * visibility
	} else {
		lights := unload4(samples.light)
		for dot, lane in simd.to_array(ndotl) {
			if visible & (1 << uint(lane)) != 0 && shadow_lit_dot(shader, lights[lane], dot) {
				lane_sun[lane] = shader.sun_scale
			}
		}
	}

	// One normalize + dot per lane shared by the shadow slope and the
	// diffuse term; the light application and packing run wide.
	lit_red, lit_green, lit_blue := wide.apply_light_dot4(
		simd.from_array(red),
		simd.from_array(green),
		simd.from_array(blue),
		ndotl,
		shader.ambient,
		simd.from_array(lane_sun),
	)
	lit_red *= samples.color.r
	lit_green *= samples.color.g
	lit_blue *= samples.color.b
	if hdr != nil {
		lit_r := simd.to_array(lit_red)
		lit_g := simd.to_array(lit_green)
		lit_b := simd.to_array(lit_blue)
		for lane in 0 ..< 4 {
			if visible & (1 << uint(lane)) == 0 || discarded[lane] {
				continue
			}

			index := ((quad_y + (lane >> 1)) * width + quad_x + (lane & 1)) * 3
			if shader.material.alpha_mode == .Blend {
				a := lane_alpha[lane]
				hdr[index] = lit_r[lane] * a + hdr[index] * (1 - a)
				hdr[index + 1] = lit_g[lane] * a + hdr[index + 1] * (1 - a)
				hdr[index + 2] = lit_b[lane] * a + hdr[index + 2] * (1 - a)
			} else {
				hdr[index] = lit_r[lane]
				hdr[index + 1] = lit_g[lane]
				hdr[index + 2] = lit_b[lane]
			}
		}
		return
	}

	lit_pixels := wide.quantize_pack4(lit_red, lit_green, lit_blue)
	for lane in 0 ..< 4 {
		if visible & (1 << uint(lane)) == 0 || discarded[lane] {
			continue
		}

		pixel_index := (quad_y + (lane >> 1)) * width + quad_x + (lane & 1)
		if shader.material.alpha_mode == .Blend {
			a := lane_alpha[lane]
			src := lit_pixels[lane]
			dst := color[pixel_index]
			sr := f32((src >> 16) & 0xFF)
			sg := f32((src >> 8) & 0xFF)
			sb := f32(src & 0xFF)
			dr := f32((dst >> 16) & 0xFF)
			dg := f32((dst >> 8) & 0xFF)
			db := f32(dst & 0xFF)
			color[pixel_index] = texture.pack_channels(
				{sb * a + db * (1 - a), sg * a + dg * (1 - a), sr * a + dr * (1 - a), 255},
			)
		} else {
			color[pixel_index] = lit_pixels[lane]
		}
	}
}

// Rasterizer user context for one triangle's quads.
@(private = "file")
Draw_Context :: struct {
	color:    []u32,
	hdr:      []f32,
	width:    int,
	shader:   ^Shader,
	vertices: ^[3]raster.Clip_Vertex,
}

@(private = "file")
draw_quad_emit :: proc(user: ^Draw_Context, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	ctx := user
	samples: Quad_Samples = ---
	interpolate_quad(&samples, ctx.vertices, quad.a)
	store_diffuse_quad(
		ctx.color,
		ctx.hdr,
		ctx.width,
		ctx.shader,
		quad.visible_mask,
		quad_x,
		quad_y,
		&samples,
		texture.quad_derivatives(samples.uv),
	)
}

// Rasterizes one prepared triangle with the diffuse shader into the color
// and depth planes of `fb`, restricted to `region`.
rasterize_prepared_diffuse :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	tri: ^Prepared_Triangle,
	region: raster.Raster_Region = raster.FULL_REGION,
	hiz: ^raster.HiZ_Pyramid = nil,
) {
	ctx := Draw_Context {
		color    = fb.color,
		hdr      = fb.hdr,
		width    = fb.width,
		shader   = shader,
		vertices = &tri.vertices,
	}
	raster.rasterize_triangle_quads(
		Draw_Context,
		tri.setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		draw_quad_emit,
		region,
		hiz,
	)
}

// Rasterizes one clipped triangle with the diffuse shader into the color
// and depth planes of `fb`.
draw_floor_triangle :: proc(
	fb: ^memory.Framebuffer,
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

	rasterize_prepared_diffuse(fb, shader, &tri, raster.FULL_REGION)
	if stats != nil {
		stats.rasterized_triangle_submissions += 1
	}
}

// Serial draw of the whole mesh. With chunks, only chunks surviving the
// frustum test are drawn, in order; without chunks the loop below is the
// exact legacy path. `lod` binds upstream; it is only used for the
// (discarded) per-chunk distance, mirroring the C++ future-LOD hook.
draw_floor_mesh :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	mesh: ^assets.Mesh,
	diagnostics: ^Stats = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3 = {},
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
		if assets.chunk_outside_clip_frustum(shader.model_view_projection, chunk, 1.0) {
			local.frustum_rejected_chunks += 1
			continue
		}

		_ = assets.chunk_distance_to(chunk, lod)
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
	fb: ^memory.Framebuffer,
	shader: ^Shader,
	mesh: ^assets.Mesh,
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

@(private = "file")
unload4 :: #force_inline proc(v: [4]simd.f32x4) -> (lanes: [4]vmath.Vec4) {
	x, y, z, w := simd.to_array(v.x), simd.to_array(v.y), simd.to_array(v.z), simd.to_array(v.w)
	for lane in 0 ..< 4 {
		lanes[lane] = {x[lane], y[lane], z[lane], w[lane]}
	}
	return lanes
}
