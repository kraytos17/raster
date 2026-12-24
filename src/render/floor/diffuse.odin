package floor

import simd "core:simd"
import "src:assets"
import "src:memory"
import "src:memory/texture"
import "src:raster"
import "src:vmath"
import "src:wide"

Diffuse_Sample :: struct {
	uv:      vmath.Vec2,
	normal:  vmath.Vec3,
	light:   vmath.Vec4,
	tangent: vmath.Vec4,
	color:   vmath.Vec4,
	uv1:     vmath.Vec2,
}

interpolate_diffuse_quad :: proc(
	a, b, c: raster.Clip_Vertex,
	lanes: [4]raster.Pixel_Barycentrics,
) -> [4]Diffuse_Sample {
	common := interpolate_quad(a, b, c, lanes)
	out: [4]Diffuse_Sample
	for lane in 0 ..< 4 {
		out[lane] = {
			common[lane].uv,
			common[lane].normal,
			common[lane].light,
			common[lane].tangent,
			common[lane].color,
			common[lane].uv1,
		}
	}
	return out
}


store_diffuse_quad :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Diffuse_Sample,
	lod: f32,
) {
	u: [4]f32
	v: [4]f32
	u1: [4]f32
	v1: [4]f32
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv.x
		v[lane] = samples[lane].uv.y
		u1[lane] = samples[lane].uv1.x
		v1[lane] = samples[lane].uv1.y
	}

	base_u, base_v := u, v
	if shader.material.base_texcoord == 1 {
		base_u, base_v = u1, v1
	}

	apply_uv_transform(&base_u, &base_v, shader.material.base_transform)
	packed := texture.sample_trilinear_quad4_lod(shader.texture, base_u, base_v, lod)
	red, green, blue: [4]f32
	ndotl: [4]f32
	lane_sun: [4]f32
	discarded: [4]bool
	lane_alpha: [4]f32
	normals: [3][4]f32
	lights: [4]vmath.Vec4
	for lane in 0 ..< 4 {
		red[lane] = f32((packed[lane] >> 16) & 0xFF) / 255
		green[lane] = f32((packed[lane] >> 8) & 0xFF) / 255
		blue[lane] = f32(packed[lane] & 0xFF) / 255
		lane_alpha[lane] = f32((packed[lane] >> 24) & 0xFF) / 255 * shader.material.alpha
		discarded[lane] =
			shader.material.alpha_mode == .Mask && lane_alpha[lane] < shader.material.alpha_cutoff
		normal := vmath.normalize(samples[lane].normal)
		normals.x[lane], normals.y[lane], normals.z[lane] = normal.x, normal.y, normal.z
		lights[lane] = samples[lane].light
		ndotl[lane] = vmath.dot(normal, shader.sun_direction)
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}
		if shader.soft_shadow == nil && shadow_lit_dot(shader, samples[lane].light, ndotl[lane]) {
			lane_sun[lane] = shader.sun_scale
		}
	}

	if shader.soft_shadow != nil {
		visibility := soft_shadow_visibility4(
			shader.soft_shadow,
			lights,
			{
				simd.from_array(normals.x),
				simd.from_array(normals.y),
				simd.from_array(normals.z),
			},
			shader.sun_direction,
			quad.visible_mask,
		)
		lane_sun = shader.sun_scale * visibility
	}

	// One normalize + dot per lane shared by the shadow slope and the
	// diffuse term; the light application and packing run wide.
	lit_red, lit_green, lit_blue := wide.apply_light_dot4(
		simd.from_array(red),
		simd.from_array(green),
		simd.from_array(blue),
		simd.from_array(ndotl),
		shader.ambient,
		simd.from_array(lane_sun),
	)
	color_r := [4]f32 {
		samples[0].color.x,
		samples[1].color.x,
		samples[2].color.x,
		samples[3].color.x,
	}
	color_g := [4]f32 {
		samples[0].color.y,
		samples[1].color.y,
		samples[2].color.y,
		samples[3].color.y,
	}
	color_b := [4]f32 {
		samples[0].color.z,
		samples[1].color.z,
		samples[2].color.z,
		samples[3].color.z,
	}

	lit_red *= simd.from_array(color_r)
	lit_green *= simd.from_array(color_g)
	lit_blue *= simd.from_array(color_b)
	if hdr != nil {
		lit_r := simd.to_array(lit_red)
		lit_g := simd.to_array(lit_green)
		lit_b := simd.to_array(lit_blue)
		for lane in 0 ..< 4 {
			if quad.visible_mask & (1 << uint(lane)) == 0 || discarded[lane] {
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
		if quad.visible_mask & (1 << uint(lane)) == 0 || discarded[lane] {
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
	color:   []u32,
	hdr:     []f32,
	width:   int,
	shader:  ^Shader,
	a, b, c: raster.Clip_Vertex,
}

diffuse_quad_lod :: proc(shader: ^Shader, u: [4]vmath.Vec2) -> f32 {
	derivatives := texture.quad_derivatives(u)
	return texture.mip_lod(
		derivatives,
		shader.texture.levels[0].width,
		shader.texture.levels[0].height,
	)
}

store_diffuse_samples :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Diffuse_Sample,
) {
	u: [4]vmath.Vec2
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv
	}
	store_diffuse_quad(
		color,
		hdr,
		width,
		shader,
		quad,
		quad_x,
		quad_y,
		samples,
		diffuse_quad_lod(shader, u),
	)
}

@(private = "file")
draw_quad_emit :: proc(user: ^Draw_Context, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	ctx := user
	samples := interpolate_diffuse_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
	store_diffuse_samples(
		ctx.color,
		ctx.hdr,
		ctx.width,
		ctx.shader,
		quad,
		quad_x,
		quad_y,
		&samples,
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
		color  = fb.color,
		hdr    = fb.hdr,
		width  = fb.width,
		shader = shader,
		a      = tri.vertices[0],
		b      = tri.vertices[1],
		c      = tri.vertices[2],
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
