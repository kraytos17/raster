package render

import "core:math"
import simd "core:simd"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:raster"
import "src:vmath"
import "src:wide"

Floor_Shading :: enum {
	Diffuse,
	Pbr,
}

Floor_Shader :: struct {
	model_view_projection:         vmath.Mat4f,
	light_view_projection:         vmath.Mat4f,
	texture:                       ^memory.Texture2D,
	shadow_map:                    ^Shadow_Map, // nil disables shadowing
	sun_direction:                 vmath.Vec3f, // unit, from surface toward the sun
	ambient:                       f32,
	sun_scale:                     f32,
	sun_radiance:                  vmath.Vec3f,
	punctual:                      [MAX_PUNCTUAL_LIGHTS]Punctual_Light,
	punctual_count:                int,
	shadow_bias:                   f32,
	shadow_slope:                  f32,
	// PBR uniforms below; ignored on the diffuse path.
	shading:                       Floor_Shading,
	material:                      pbr.Material,
	metallic_roughness_texture:    ^memory.Texture2D, // nil disables the MR map
	normal_map:                    ^memory.Texture2D, // nil disables normal mapping
	emissive_texture:              ^memory.Texture2D, // nil = factor only
	occlusion_texture:             ^memory.Texture2D, // nil = no occlusion
	clearcoat_texture:             ^memory.Texture2D, // nil = factor only (B channel)
	clearcoat_roughness_texture:   ^memory.Texture2D, // nil = factor only (G channel)
	specular_texture:              ^memory.Texture2D, // nil = factor only (B channel)
	specular_color_texture:        ^memory.Texture2D, // nil = factor only (RGB)
	sheen_color_texture:           ^memory.Texture2D, // nil = factor only (RGB)
	sheen_roughness_texture:       ^memory.Texture2D, // nil = factor only (A channel)
	anisotropy_texture:            ^memory.Texture2D, // nil = factor only (RG direction, B strength)
	iridescence_texture:           ^memory.Texture2D, // nil = factor only (R strength)
	iridescence_thickness_texture: ^memory.Texture2D, // nil = thickness maximum (G)
	transmission_texture:          ^memory.Texture2D, // nil = opaque transmission
	transmission_factor_texture:   ^memory.Texture2D, // nil = factor only (R channel)
	environment:                   ^assets.Ibl_Environment, // nil disables IBL
	eye_position:                  vmath.Vec3f,
}

// Attribute layout in Clip_Vertex.attrs, matching the C++ varying order
// (uv, normal, position, light_clip, tangent).
@(private)
ATTR_UV :: 0

@(private)
ATTR_NORMAL :: 2

@(private)
ATTR_POSITION :: 5

@(private)
ATTR_LIGHT :: 8

@(private)
ATTR_TANGENT :: 12

@(private)
ATTR_COLOR :: 16

@(private)
ATTR_UV1 :: 20

@(private = "file")
attr_vec2 :: proc(attrs: [raster.CLIP_ATTR_CAPACITY]f32, offset: int) -> vmath.Vec2f {
	return {attrs[offset], attrs[offset + 1]}
}

@(private = "file")
attr_vec3 :: proc(attrs: [raster.CLIP_ATTR_CAPACITY]f32, offset: int) -> vmath.Vec3f {
	return {attrs[offset], attrs[offset + 1], attrs[offset + 2]}
}

@(private = "file")
attr_vec4 :: proc(attrs: [raster.CLIP_ATTR_CAPACITY]f32, offset: int) -> vmath.Vec4f {
	return {attrs[offset], attrs[offset + 1], attrs[offset + 2], attrs[offset + 3]}
}

@(private = "file")
put_vec2 :: proc(attrs: ^[raster.CLIP_ATTR_CAPACITY]f32, offset: int, value: vmath.Vec2f) {
	attrs[offset] = value.x
	attrs[offset + 1] = value.y
}

@(private = "file")
put_vec3 :: proc(attrs: ^[raster.CLIP_ATTR_CAPACITY]f32, offset: int, value: vmath.Vec3f) {
	attrs[offset] = value.x
	attrs[offset + 1] = value.y
	attrs[offset + 2] = value.z
}

@(private = "file")
put_vec4 :: proc(attrs: ^[raster.CLIP_ATTR_CAPACITY]f32, offset: int, value: vmath.Vec4f) {
	attrs[offset] = value.x
	attrs[offset + 1] = value.y
	attrs[offset + 2] = value.z
	attrs[offset + 3] = value.w
}

floor_vertex :: proc(
	user: rawptr,
	position: vmath.Vec3f,
	uv: vmath.Vec2f,
	normal: vmath.Vec3f,
	tangent: vmath.Vec4f,
) -> raster.Clip_Vertex {
	shader := (^Floor_Shader)(user)
	world := vmath.Vec4f{position.x, position.y, position.z, 1}
	out: raster.Clip_Vertex
	out.pos = vmath.mul(shader.model_view_projection, world)

	put_vec2(&out.attrs, ATTR_UV, uv)
	put_vec3(&out.attrs, ATTR_NORMAL, normal)
	put_vec3(&out.attrs, ATTR_POSITION, position)
	put_vec4(&out.attrs, ATTR_LIGHT, vmath.mul(shader.light_view_projection, world))
	put_vec4(&out.attrs, ATTR_TANGENT, tangent)
	return out
}

// Diffuse interpolation: uv, normal, light clip, and tangent at perspective
// weights a0..a2. Position is skipped (the diffuse path never reads it).
Diffuse_Sample :: struct {
	uv:      vmath.Vec2f,
	normal:  vmath.Vec3f,
	light:   vmath.Vec4f,
	tangent: vmath.Vec4f,
	color:   vmath.Vec4f,
	uv1:     vmath.Vec2f,
}

floor_interpolate_diffuse_quad :: proc(
	a, b, c: raster.Clip_Vertex,
	lanes: [4]raster.Pixel_Barycentrics,
) -> [4]Diffuse_Sample {
	w0 := simd.f32x4{lanes[0].a0, lanes[1].a0, lanes[2].a0, lanes[3].a0}
	w1 := simd.f32x4{lanes[0].a1, lanes[1].a1, lanes[2].a1, lanes[3].a1}
	w2 := simd.f32x4{lanes[0].a2, lanes[1].a2, lanes[2].a2, lanes[3].a2}
	// One attribute component across four lanes: a*w0 + b*w1 + c*w2,
	// the scalar lerp3 order per lane.
	lerp4 :: proc(ac, bc, cc: f32, w0, w1, w2: simd.f32x4) -> [4]f32 {
		return transmute([4]f32)(simd.f32x4(ac) * w0 + simd.f32x4(bc) * w1 + simd.f32x4(cc) * w2)
	}

	uvx := lerp4(a.attrs[ATTR_UV], b.attrs[ATTR_UV], c.attrs[ATTR_UV], w0, w1, w2)
	uvy := lerp4(a.attrs[ATTR_UV + 1], b.attrs[ATTR_UV + 1], c.attrs[ATTR_UV + 1], w0, w1, w2)
	u1x := lerp4(a.attrs[ATTR_UV1], b.attrs[ATTR_UV1], c.attrs[ATTR_UV1], w0, w1, w2)
	u1y := lerp4(a.attrs[ATTR_UV1 + 1], b.attrs[ATTR_UV1 + 1], c.attrs[ATTR_UV1 + 1], w0, w1, w2)
	nx := lerp4(a.attrs[ATTR_NORMAL], b.attrs[ATTR_NORMAL], c.attrs[ATTR_NORMAL], w0, w1, w2)
	ny := lerp4(
		a.attrs[ATTR_NORMAL + 1],
		b.attrs[ATTR_NORMAL + 1],
		c.attrs[ATTR_NORMAL + 1],
		w0,
		w1,
		w2,
	)
	nz := lerp4(
		a.attrs[ATTR_NORMAL + 2],
		b.attrs[ATTR_NORMAL + 2],
		c.attrs[ATTR_NORMAL + 2],
		w0,
		w1,
		w2,
	)

	lx := lerp4(a.attrs[ATTR_LIGHT], b.attrs[ATTR_LIGHT], c.attrs[ATTR_LIGHT], w0, w1, w2)
	ly := lerp4(
		a.attrs[ATTR_LIGHT + 1],
		b.attrs[ATTR_LIGHT + 1],
		c.attrs[ATTR_LIGHT + 1],
		w0,
		w1,
		w2,
	)
	lz := lerp4(
		a.attrs[ATTR_LIGHT + 2],
		b.attrs[ATTR_LIGHT + 2],
		c.attrs[ATTR_LIGHT + 2],
		w0,
		w1,
		w2,
	)
	lw := lerp4(
		a.attrs[ATTR_LIGHT + 3],
		b.attrs[ATTR_LIGHT + 3],
		c.attrs[ATTR_LIGHT + 3],
		w0,
		w1,
		w2,
	)

	tx := lerp4(a.attrs[ATTR_TANGENT], b.attrs[ATTR_TANGENT], c.attrs[ATTR_TANGENT], w0, w1, w2)
	ty := lerp4(
		a.attrs[ATTR_TANGENT + 1],
		b.attrs[ATTR_TANGENT + 1],
		c.attrs[ATTR_TANGENT + 1],
		w0,
		w1,
		w2,
	)
	tz := lerp4(
		a.attrs[ATTR_TANGENT + 2],
		b.attrs[ATTR_TANGENT + 2],
		c.attrs[ATTR_TANGENT + 2],
		w0,
		w1,
		w2,
	)
	tw := lerp4(
		a.attrs[ATTR_TANGENT + 3],
		b.attrs[ATTR_TANGENT + 3],
		c.attrs[ATTR_TANGENT + 3],
		w0,
		w1,
		w2,
	)

	cr := lerp4(a.attrs[ATTR_COLOR], b.attrs[ATTR_COLOR], c.attrs[ATTR_COLOR], w0, w1, w2)
	cg := lerp4(
		a.attrs[ATTR_COLOR + 1],
		b.attrs[ATTR_COLOR + 1],
		c.attrs[ATTR_COLOR + 1],
		w0,
		w1,
		w2,
	)
	cb := lerp4(
		a.attrs[ATTR_COLOR + 2],
		b.attrs[ATTR_COLOR + 2],
		c.attrs[ATTR_COLOR + 2],
		w0,
		w1,
		w2,
	)
	ca := lerp4(
		a.attrs[ATTR_COLOR + 3],
		b.attrs[ATTR_COLOR + 3],
		c.attrs[ATTR_COLOR + 3],
		w0,
		w1,
		w2,
	)
	// Constant vertex color interpolates to itself exactly; the weighted
	// sum of a constant can drift by ulps and flip quantized pixels on
	// meshes with no COLOR_0 (white default must stay bit-identical).
	if a.attrs[ATTR_COLOR] == b.attrs[ATTR_COLOR] && b.attrs[ATTR_COLOR] == c.attrs[ATTR_COLOR] {
		cr = {a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR]}
	}
	if a.attrs[ATTR_COLOR + 1] == b.attrs[ATTR_COLOR + 1] &&
	   b.attrs[ATTR_COLOR + 1] == c.attrs[ATTR_COLOR + 1] {
		cg = {
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
		}
	}
	if a.attrs[ATTR_COLOR + 2] == b.attrs[ATTR_COLOR + 2] &&
	   b.attrs[ATTR_COLOR + 2] == c.attrs[ATTR_COLOR + 2] {
		cb = {
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
		}
	}
	if a.attrs[ATTR_COLOR + 3] == b.attrs[ATTR_COLOR + 3] &&
	   b.attrs[ATTR_COLOR + 3] == c.attrs[ATTR_COLOR + 3] {
		ca = {
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
		}
	}

	out: [4]Diffuse_Sample
	for lane in 0 ..< 4 {
		out[lane] = {
			{uvx[lane], uvy[lane]},
			{nx[lane], ny[lane], nz[lane]},
			{lx[lane], ly[lane], lz[lane], lw[lane]},
			{tx[lane], ty[lane], tz[lane], tw[lane]},
			{cr[lane], cg[lane], cb[lane], ca[lane]},
			{u1x[lane], u1y[lane]},
		}
	}
	return out
}

// Single-sample shadow test given dot(normalize(normal), sun). Outside the
// shadow frustum, or with no shadow map, the point counts as lit.
shadow_lit_dot :: proc(shader: ^Floor_Shader, light_clip: vmath.Vec4f, dot: f32) -> bool {
	if shader.shadow_map == nil || light_clip.w <= 0 {
		return true
	}

	inv_w := 1 / light_clip.w
	ndc_x := light_clip.x * inv_w
	ndc_y := light_clip.y * inv_w
	ndc_z := light_clip.z * inv_w
	if !is_finite_f32(ndc_x) || !is_finite_f32(ndc_y) || !is_finite_f32(ndc_z) {
		return true
	}
	if ndc_x < -1 || ndc_x > 1 || ndc_y < -1 || ndc_y > 1 || ndc_z < 0 || ndc_z > 1 {
		return true
	}

	sample := raster.viewport_to_screen(ndc_x, ndc_y, SHADOW_MAP_SIZE, SHADOW_MAP_SIZE)
	size := f32(SHADOW_MAP_SIZE)
	if sample.x < 0 || sample.y < 0 || sample.x >= size || sample.y >= size {
		return true
	}

	ix := int(sample.x)
	iy := int(sample.y)
	texel := shader.shadow_map.depth[iy * SHADOW_MAP_SIZE + ix]
	slope := 1 - max(dot, 0)
	bias := shader.shadow_bias + shader.shadow_slope * slope
	return ndc_z + bias >= texel
}

@(private)
is_finite_f32 :: proc(value: f32) -> bool {
	return !is_nan_f32(value) && !is_inf_f32(value)
}

@(private)
is_nan_f32 :: proc(value: f32) -> bool {
	return value != value
}

@(private)
is_inf_f32 :: proc(value: f32) -> bool {
	return value > max(f32) || value < -max(f32)
}

// Textured diffuse store for one 2x2 quad: sample the base texture per
// lane, light with the lane's dot product and shadow visibility, then
// quantize and write visible lanes. Mirrors the textured diffuse branch of
// detail::store_shaded_quad.
@(private = "file")
apply_uv_transform :: proc(u, v: ^[4]f32, t: pbr.Uv_Transform) {
	// Zero scale means unset (raw zero-value materials); resolved
	// materials already normalized it, this covers raw shader.material.
	scale := t.scale
	if scale.x == 0 && scale.y == 0 {
		scale = {1, 1}
	}
	if t.rotation == 0 && t.offset.x == 0 && t.offset.y == 0 && scale.x == 1 && scale.y == 1 {
		return
	}

	c := math.cos(t.rotation)
	s := math.sin(t.rotation)
	for lane in 0 ..< 4 {
		x := u[lane] * scale.x
		y := v[lane] * scale.y
		u[lane] = t.offset.x + x * c - y * s
		v[lane] = t.offset.y + x * s + y * c
	}
}

store_diffuse_quad :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Floor_Shader,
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

	packed := memory.texture_sample_trilinear_quad4(shader.texture, base_u, base_v, lod)
	red, green, blue: [4]f32
	ndotl: [4]f32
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
		normal := vmath.normalize(samples[lane].normal)
		ndotl[lane] = vmath.dot(normal, shader.sun_direction)
		lit :=
			(quad.visible_mask & (1 << uint(lane))) == 0 ||
			shadow_lit_dot(shader, samples[lane].light, ndotl[lane])
		lane_sun[lane] = lit ? shader.sun_scale : 0
	}
	// One normalize + dot per lane shared by the shadow slope and the
	// diffuse term; the light application and packing run wide.
	lit_red, lit_green, lit_blue := wide.apply_light_dot4(
		transmute(simd.f32x4)red,
		transmute(simd.f32x4)green,
		transmute(simd.f32x4)blue,
		transmute(simd.f32x4)ndotl,
		shader.ambient,
		transmute(simd.f32x4)lane_sun,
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

	lit_red *= transmute(simd.f32x4)color_r
	lit_green *= transmute(simd.f32x4)color_g
	lit_blue *= transmute(simd.f32x4)color_b
	if hdr != nil {
		lit_r := transmute([4]f32)lit_red
		lit_g := transmute([4]f32)lit_green
		lit_b := transmute([4]f32)lit_blue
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
			color[pixel_index] = memory.pack_channels(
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
	shader:  ^Floor_Shader,
	a, b, c: raster.Clip_Vertex,
}

diffuse_quad_lod :: proc(shader: ^Floor_Shader, u: [4]vmath.Vec2f) -> f32 {
	derivatives := memory.quad_derivatives(u)
	return memory.mip_lod(
		derivatives,
		shader.texture.levels[0].width,
		shader.texture.levels[0].height,
	)
}

store_diffuse_samples :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Floor_Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Diffuse_Sample,
) {
	u: [4]vmath.Vec2f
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
draw_quad_emit :: proc(user: rawptr, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	ctx := (^Draw_Context)(user)
	samples := floor_interpolate_diffuse_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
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
	shader: ^Floor_Shader,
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
	shader: ^Floor_Shader,
	a, b, c: raster.Clip_Vertex,
	stats: ^SceneRenderDiagnostics_Local = nil,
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
	shader: ^Floor_Shader,
	mesh: ^assets.Mesh,
	diagnostics: ^SceneRenderDiagnostics = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3f = {},
) -> bool {
	local: SceneRenderDiagnostics_Local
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
	shader: ^Floor_Shader,
	mesh: ^assets.Mesh,
	triangle_index: int,
	stats: ^SceneRenderDiagnostics_Local,
) -> bool {
	fan: raster.Clip_Fan
	ok := clip_source_triangle(floor_vertex, shader, mesh, triangle_index, 1, &fan, stats)
	if !ok {
		return false
	}
	for clipped in 0 ..< fan.count {
		tri := fan.triangles[clipped]
		draw_floor_triangle(fb, shader, tri[0], tri[1], tri[2], stats)
	}
	return true
}

// PBR interpolation: uv, normal, position, light clip, and tangent at
// perspective weights a0..a2.
Pbr_Sample :: struct {
	uv:       vmath.Vec2f,
	normal:   vmath.Vec3f,
	position: vmath.Vec3f,
	light:    vmath.Vec4f,
	tangent:  vmath.Vec4f,
	color:    vmath.Vec4f,
	uv1:      vmath.Vec2f,
}

floor_interpolate_pbr_quad :: proc(
	a, b, c: raster.Clip_Vertex,
	lanes: [4]raster.Pixel_Barycentrics,
) -> [4]Pbr_Sample {
	w0 := simd.f32x4{lanes[0].a0, lanes[1].a0, lanes[2].a0, lanes[3].a0}
	w1 := simd.f32x4{lanes[0].a1, lanes[1].a1, lanes[2].a1, lanes[3].a1}
	w2 := simd.f32x4{lanes[0].a2, lanes[1].a2, lanes[2].a2, lanes[3].a2}
	// One attribute component across four lanes: a*w0 + b*w1 + c*w2,
	// the scalar lerp3 order per lane.
	lerp4 :: proc(ac, bc, cc: f32, w0, w1, w2: simd.f32x4) -> [4]f32 {
		return transmute([4]f32)(simd.f32x4(ac) * w0 + simd.f32x4(bc) * w1 + simd.f32x4(cc) * w2)
	}

	uvx := lerp4(a.attrs[ATTR_UV], b.attrs[ATTR_UV], c.attrs[ATTR_UV], w0, w1, w2)
	uvy := lerp4(a.attrs[ATTR_UV + 1], b.attrs[ATTR_UV + 1], c.attrs[ATTR_UV + 1], w0, w1, w2)
	u1x := lerp4(a.attrs[ATTR_UV1], b.attrs[ATTR_UV1], c.attrs[ATTR_UV1], w0, w1, w2)
	u1y := lerp4(a.attrs[ATTR_UV1 + 1], b.attrs[ATTR_UV1 + 1], c.attrs[ATTR_UV1 + 1], w0, w1, w2)
	nx := lerp4(a.attrs[ATTR_NORMAL], b.attrs[ATTR_NORMAL], c.attrs[ATTR_NORMAL], w0, w1, w2)
	ny := lerp4(
		a.attrs[ATTR_NORMAL + 1],
		b.attrs[ATTR_NORMAL + 1],
		c.attrs[ATTR_NORMAL + 1],
		w0,
		w1,
		w2,
	)
	nz := lerp4(
		a.attrs[ATTR_NORMAL + 2],
		b.attrs[ATTR_NORMAL + 2],
		c.attrs[ATTR_NORMAL + 2],
		w0,
		w1,
		w2,
	)

	px := lerp4(a.attrs[ATTR_POSITION], b.attrs[ATTR_POSITION], c.attrs[ATTR_POSITION], w0, w1, w2)
	py := lerp4(
		a.attrs[ATTR_POSITION + 1],
		b.attrs[ATTR_POSITION + 1],
		c.attrs[ATTR_POSITION + 1],
		w0,
		w1,
		w2,
	)
	pz := lerp4(
		a.attrs[ATTR_POSITION + 2],
		b.attrs[ATTR_POSITION + 2],
		c.attrs[ATTR_POSITION + 2],
		w0,
		w1,
		w2,
	)

	lx := lerp4(a.attrs[ATTR_LIGHT], b.attrs[ATTR_LIGHT], c.attrs[ATTR_LIGHT], w0, w1, w2)
	ly := lerp4(
		a.attrs[ATTR_LIGHT + 1],
		b.attrs[ATTR_LIGHT + 1],
		c.attrs[ATTR_LIGHT + 1],
		w0,
		w1,
		w2,
	)
	lz := lerp4(
		a.attrs[ATTR_LIGHT + 2],
		b.attrs[ATTR_LIGHT + 2],
		c.attrs[ATTR_LIGHT + 2],
		w0,
		w1,
		w2,
	)
	lw := lerp4(
		a.attrs[ATTR_LIGHT + 3],
		b.attrs[ATTR_LIGHT + 3],
		c.attrs[ATTR_LIGHT + 3],
		w0,
		w1,
		w2,
	)

	tx := lerp4(a.attrs[ATTR_TANGENT], b.attrs[ATTR_TANGENT], c.attrs[ATTR_TANGENT], w0, w1, w2)
	ty := lerp4(
		a.attrs[ATTR_TANGENT + 1],
		b.attrs[ATTR_TANGENT + 1],
		c.attrs[ATTR_TANGENT + 1],
		w0,
		w1,
		w2,
	)
	tz := lerp4(
		a.attrs[ATTR_TANGENT + 2],
		b.attrs[ATTR_TANGENT + 2],
		c.attrs[ATTR_TANGENT + 2],
		w0,
		w1,
		w2,
	)
	tw := lerp4(
		a.attrs[ATTR_TANGENT + 3],
		b.attrs[ATTR_TANGENT + 3],
		c.attrs[ATTR_TANGENT + 3],
		w0,
		w1,
		w2,
	)

	cr := lerp4(a.attrs[ATTR_COLOR], b.attrs[ATTR_COLOR], c.attrs[ATTR_COLOR], w0, w1, w2)
	cg := lerp4(
		a.attrs[ATTR_COLOR + 1],
		b.attrs[ATTR_COLOR + 1],
		c.attrs[ATTR_COLOR + 1],
		w0,
		w1,
		w2,
	)
	cb := lerp4(
		a.attrs[ATTR_COLOR + 2],
		b.attrs[ATTR_COLOR + 2],
		c.attrs[ATTR_COLOR + 2],
		w0,
		w1,
		w2,
	)
	ca := lerp4(
		a.attrs[ATTR_COLOR + 3],
		b.attrs[ATTR_COLOR + 3],
		c.attrs[ATTR_COLOR + 3],
		w0,
		w1,
		w2,
	)
	// Constant vertex color interpolates to itself exactly; the weighted
	// sum of a constant can drift by ulps and flip quantized pixels on
	// meshes with no COLOR_0 (white default must stay bit-identical).
	if a.attrs[ATTR_COLOR] == b.attrs[ATTR_COLOR] && b.attrs[ATTR_COLOR] == c.attrs[ATTR_COLOR] {
		cr = {a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR], a.attrs[ATTR_COLOR]}
	}
	if a.attrs[ATTR_COLOR + 1] == b.attrs[ATTR_COLOR + 1] &&
	   b.attrs[ATTR_COLOR + 1] == c.attrs[ATTR_COLOR + 1] {
		cg = {
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
		}
	}
	if a.attrs[ATTR_COLOR + 2] == b.attrs[ATTR_COLOR + 2] &&
	   b.attrs[ATTR_COLOR + 2] == c.attrs[ATTR_COLOR + 2] {
		cb = {
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
		}
	}
	if a.attrs[ATTR_COLOR + 3] == b.attrs[ATTR_COLOR + 3] &&
	   b.attrs[ATTR_COLOR + 3] == c.attrs[ATTR_COLOR + 3] {
		ca = {
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
		}
	}

	out: [4]Pbr_Sample
	for lane in 0 ..< 4 {
		out[lane] = {
			{uvx[lane], uvy[lane]},
			{nx[lane], ny[lane], nz[lane]},
			{px[lane], py[lane], pz[lane]},
			{lx[lane], ly[lane], lz[lane], lw[lane]},
			{tx[lane], ty[lane], tz[lane], tw[lane]},
			{cr[lane], cg[lane], cb[lane], ca[lane]},
			{u1x[lane], u1y[lane]},
		}
	}
	return out
}

// Single-sample shadow test with an inner normalize, matching
// FloorShader::shadow_lit. Used by the PBR quad path; the diffuse path
// shares one normalize via shadow_lit_dot instead.
shadow_lit :: proc(shader: ^Floor_Shader, light_clip: vmath.Vec4f, normal: vmath.Vec3f) -> bool {
	if shader.shadow_map == nil || light_clip.w <= 0 {
		return true
	}

	inv_w := 1 / light_clip.w
	ndc_x := light_clip.x * inv_w
	ndc_y := light_clip.y * inv_w
	ndc_z := light_clip.z * inv_w
	if !is_finite_f32(ndc_x) || !is_finite_f32(ndc_y) || !is_finite_f32(ndc_z) {
		return true
	}
	if ndc_x < -1 || ndc_x > 1 || ndc_y < -1 || ndc_y > 1 || ndc_z < 0 || ndc_z > 1 {
		return true
	}

	sample := raster.viewport_to_screen(ndc_x, ndc_y, SHADOW_MAP_SIZE, SHADOW_MAP_SIZE)
	size := f32(SHADOW_MAP_SIZE)
	if sample.x < 0 || sample.y < 0 || sample.x >= size || sample.y >= size {
		return true
	}

	ix := int(sample.x)
	iy := int(sample.y)
	texel := shader.shadow_map.depth[iy * SHADOW_MAP_SIZE + ix]
	dot := vmath.dot(vmath.normalize(normal), shader.sun_direction)
	slope := 1 - max(dot, 0)
	bias := shader.shadow_bias + shader.shadow_slope * slope
	return ndc_z + bias >= texel
}

// Perturbs an interpolated normal by a tangent-space normal-map sample
// (linear 0..1 channels). With a flat (0.5, 0.5, 1.0) sample the result is
// the input normal.
perturb_normal :: proc(
	normal: vmath.Vec3f,
	tangent: vmath.Vec4f,
	normal_sample: vmath.Vec3f,
) -> vmath.Vec3f {
	axis := vmath.normalize(vmath.Vec3f{tangent.x, tangent.y, tangent.z})
	bitangent := vmath.cross(normal, axis) * tangent.w
	return vmath.normalize(
		vmath.Vec3f {
			axis.x * normal_sample.x + bitangent.x * normal_sample.y + normal.x * normal_sample.z,
			axis.y * normal_sample.x + bitangent.y * normal_sample.y + normal.y * normal_sample.z,
			axis.z * normal_sample.x + bitangent.z * normal_sample.y + normal.z * normal_sample.z,
		},
	)
}

// Decodes one byte-domain normal texel to signed tangent space.
decode_normal_sample :: proc(texel: u32) -> vmath.Vec3f {
	return vmath.Vec3f {
		f32((texel >> 16) & 0xFF) / 255 * 2 - 1,
		f32((texel >> 8) & 0xFF) / 255 * 2 - 1,
		f32(texel & 0xFF) / 255 * 2 - 1,
	}
}

// Ambient plus one sun-lit Cook-Torrance lobe with split-sum IBL. The
// irradiance fill replaces the flat ambient when an environment is bound;
// with none bound the caller passes a uniform-ambient irradiance and zero
// specular/coat, which keeps the legacy computation bit-identical.
punctual_attenuation :: proc(distance, range: f32) -> f32 {
	if distance <= 0 {
		return 0
	}

	inv_d2 := 1 / (distance * distance)
	if range <= 0 {
		return inv_d2
	}

	x := distance / range
	cutoff := clamp(1 - x * x * x * x, 0, 1)
	return cutoff * cutoff * inv_d2
}

spot_cone_falloff :: proc(cos_view, inner_cosine, outer_cosine: f32) -> f32 {
	if inner_cosine == outer_cosine {
		return cos_view >= inner_cosine ? 1 : 0
	}

	t := clamp((cos_view - outer_cosine) / (inner_cosine - outer_cosine), 0, 1)
	return t * t * (3 - 2 * t)
}

shade_pbr :: proc(
	shader: ^Floor_Shader,
	resolved: pbr.Material,
	position, normal: vmath.Vec3f,
	tangent: vmath.Vec4f,
	lit: bool,
	irradiance, env_specular: vmath.Vec3f,
	dfg: vmath.Vec2f,
	coat_light: vmath.Vec3f,
	ambient_occlusion: f32,
) -> vmath.Vec3f {
	if resolved.unlit {
		return resolved.base_color
	}

	n := vmath.normalize(normal)
	view := vmath.normalize(shader.eye_position - position)
	sun_radiance := shader.sun_radiance
	visibility := f32(1) if lit else f32(0)
	direct := pbr.evaluate_direct(
		resolved,
		n,
		view,
		shader.sun_direction,
		sun_radiance,
		visibility,
		tangent,
	)
	for li in 0 ..< shader.punctual_count {
		pl := shader.punctual[li]
		switch pl.kind {
		case .Directional:
			direct += pbr.evaluate_direct(
				resolved,
				n,
				view,
				-pl.direction,
				pl.radiance,
				1,
				tangent,
			)
		case .Point:
			to_light := pl.position - position
			dist := vmath.length(to_light)
			if dist > 0 {
				att := punctual_attenuation(dist, pl.range)
				direct += pbr.evaluate_direct(
					resolved,
					n,
					view,
					to_light / dist,
					pl.radiance * att,
					1,
					tangent,
				)
			}
		case .Spot:
			to_light := pl.position - position
			dist := vmath.length(to_light)
			if dist > 0 {
				l_dir := to_light / dist
				cone := spot_cone_falloff(
					vmath.dot(-l_dir, pl.direction),
					pl.inner_cosine,
					pl.outer_cosine,
				)
				if cone > 0 {
					att := punctual_attenuation(dist, pl.range) * cone
					direct += pbr.evaluate_direct(
						resolved,
						n,
						view,
						l_dir,
						pl.radiance * att,
						1,
						tangent,
					)
				}
			}
		}
	}

	dielectric := 1 - vmath.saturate(resolved.metallic)
	diffuse := vmath.Vec3f {
		resolved.base_color.x * (irradiance.x * dielectric) * ambient_occlusion,
		resolved.base_color.y * (irradiance.y * dielectric) * ambient_occlusion,
		resolved.base_color.z * (irradiance.z * dielectric) * ambient_occlusion,
	}

	sheen_scaling := f32(1)
	sheen_color := resolved.sheen_color_factor
	sheen_max := max(sheen_color.x, max(sheen_color.y, sheen_color.z))
	if sheen_max > 0 {
		sheen_e := pbr.sheen_energy(
			vmath.saturate(vmath.dot(n, view)),
			resolved.sheen_roughness_factor,
		)

		sheen_scaling = clamp(1 - sheen_max * sheen_e, 0, 1)
		diffuse = {
			(resolved.base_color.x * dielectric * sheen_scaling + sheen_color.x * sheen_e) *
			irradiance.x *
			ambient_occlusion,
			(resolved.base_color.y * dielectric * sheen_scaling + sheen_color.y * sheen_e) *
			irradiance.y *
			ambient_occlusion,
			(resolved.base_color.z * dielectric * sheen_scaling + sheen_color.z * sheen_e) *
			irradiance.z *
			ambient_occlusion,
		}
	}

	parameters := pbr.make_metallic_roughness(
		resolved.base_color,
		resolved.metallic,
		resolved.perceptual_roughness,
		0,
		pbr.specular_tint(resolved),
		pbr.dielectric_f0(resolved),
	)
	specular := pbr.apply_split_sum_specular(
		env_specular,
		parameters.f0,
		dfg,
		resolved.env_specular_scale * sheen_scaling,
	)

	specular.x *= ambient_occlusion
	specular.y *= ambient_occlusion
	specular.z *= ambient_occlusion
	transmission_amount := vmath.saturate(resolved.transmission)
	transmitted_contrib: vmath.Vec3f = {}
	if transmission_amount > 0 && shader.transmission_texture != nil {
		ior := resolved.ior
		if ior < 1 {
			ior = 1.5
		}

		eta := 1 / ior
		cos_theta := vmath.saturate(vmath.dot(n, view))
		k := 1 - eta * eta * (1 - cos_theta * cos_theta)
		incident := -view
		refr := incident - n * (2 * vmath.dot(n, incident))
		if k >= 0 {
			refr = eta * incident + n * (eta * cos_theta - math.sqrt(k))
		}

		view_dist := vmath.length(shader.eye_position - position)
		probe_dist := view_dist * 0.02
		if probe_dist > 0 {
			probe := position + refr * probe_dist
			clip := vmath.mul_mat_vec(shader.model_view_projection, {probe.x, probe.y, probe.z, 1})
			if clip.w > 0 {
				suv := vmath.Vec2f{clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5}
				tt := shader.transmission_texture
				rough := vmath.saturate(resolved.perceptual_roughness)
				lod_t := rough * rough * f32(len(tt.levels) - 1)
				sampled := memory.texture_sample_trilinear_linear(tt, suv.x, suv.y, lod_t)
				att := vmath.Vec3f{1, 1, 1}
				if resolved.attenuation_distance > 0 {
					att_c := resolved.attenuation_color
					if att_c.x == 0 && att_c.y == 0 && att_c.z == 0 {
						att_c = {1, 1, 1}
					}

					ratio := probe_dist / resolved.attenuation_distance
					att = {
						math.pow(clamp(att_c.x, 0, 1), ratio),
						math.pow(clamp(att_c.y, 0, 1), ratio),
						math.pow(clamp(att_c.z, 0, 1), ratio),
					}
				}
				transmitted_contrib = {
					sampled.x * att.x * resolved.base_color.x * transmission_amount,
					sampled.y * att.y * resolved.base_color.y * transmission_amount,
					sampled.z * att.z * resolved.base_color.z * transmission_amount,
				}
				diffuse *= (1 - transmission_amount)
			}
		}
	}
	return vmath.Vec3f {
		direct.x +
		diffuse.x +
		specular.x +
		coat_light.x +
		resolved.emissive.x +
		transmitted_contrib.x,
		direct.y +
		diffuse.y +
		specular.y +
		coat_light.y +
		resolved.emissive.y +
		transmitted_contrib.y,
		direct.z +
		diffuse.z +
		specular.z +
		coat_light.z +
		resolved.emissive.z +
		transmitted_contrib.z,
	}
}

// Textured PBR store for one 2x2 quad. Lanes run the same scalar
// arithmetic in the same order as the wide SIMD path in
// detail::store_shaded_quad, so output is bit-identical: base/MR/normal
// RGB gathers, tangent-space perturb, per-lane resolve and shadow test,
// then IBL (irradiance, per-lane-LOD specular, coat lobe) and shade.
store_pbr_quad :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Floor_Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Pbr_Sample,
	lod, mr_lod, normal_lod: f32,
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

	mr_u, mr_v := u, v
	if shader.material.mr_texcoord == 1 {
		mr_u, mr_v = u1, v1
	}

	normal_u, normal_v := u, v
	if shader.material.normal_texcoord == 1 {
		normal_u, normal_v = u1, v1
	}

	emissive_u, emissive_v := u, v
	if shader.material.emissive_texcoord == 1 {
		emissive_u, emissive_v = u1, v1
	}

	occlusion_u, occlusion_v := u, v
	if shader.material.occlusion_texcoord == 1 {
		occlusion_u, occlusion_v = u1, v1
	}

	coat_u, coat_v := u, v
	if shader.material.clearcoat_texcoord == 1 {
		coat_u, coat_v = u1, v1
	}

	coat_rough_u, coat_rough_v := u, v
	if shader.material.coat_rough_texcoord == 1 {
		coat_rough_u, coat_rough_v = u1, v1
	}

	spec_u, spec_v := u, v
	if shader.material.specular_texcoord == 1 {
		spec_u, spec_v = u1, v1
	}

	spec_color_u, spec_color_v := u, v
	if shader.material.specular_color_texcoord == 1 {
		spec_color_u, spec_color_v = u1, v1
	}

	sheen_color_u, sheen_color_v := u, v
	if shader.material.sheen_color_texcoord == 1 {
		sheen_color_u, sheen_color_v = u1, v1
	}

	aniso_u, aniso_v := u, v
	if shader.material.anisotropy_texcoord == 1 {
		aniso_u, aniso_v = u1, v1
	}

	irid_u, irid_v := u, v
	if shader.material.iridescence_texcoord == 1 {
		irid_u, irid_v = u1, v1
	}

	irid_thick_u, irid_thick_v := u, v
	if shader.material.iridescence_thickness_texcoord == 1 {
		irid_thick_u, irid_thick_v = u1, v1
	}

	trans_u, trans_v := u, v
	if shader.material.transmission_texcoord == 1 {
		trans_u, trans_v = u1, v1
	}

	sheen_rough_u, sheen_rough_v := u, v
	if shader.material.sheen_roughness_texcoord == 1 {
		sheen_rough_u, sheen_rough_v = u1, v1
	}

	apply_uv_transform(&base_u, &base_v, shader.material.base_transform)
	apply_uv_transform(&mr_u, &mr_v, shader.material.mr_transform)
	apply_uv_transform(&normal_u, &normal_v, shader.material.normal_transform)
	apply_uv_transform(&emissive_u, &emissive_v, shader.material.emissive_transform)
	apply_uv_transform(&occlusion_u, &occlusion_v, shader.material.occlusion_transform)
	apply_uv_transform(&coat_u, &coat_v, shader.material.clearcoat_transform)
	apply_uv_transform(&coat_rough_u, &coat_rough_v, shader.material.coat_rough_transform)
	apply_uv_transform(&spec_u, &spec_v, shader.material.specular_transform)
	apply_uv_transform(&spec_color_u, &spec_color_v, shader.material.specular_color_transform)
	apply_uv_transform(&sheen_color_u, &sheen_color_v, shader.material.sheen_color_transform)
	apply_uv_transform(&sheen_rough_u, &sheen_rough_v, shader.material.sheen_roughness_transform)
	apply_uv_transform(&aniso_u, &aniso_v, shader.material.anisotropy_transform)
	apply_uv_transform(&irid_u, &irid_v, shader.material.iridescence_transform)
	apply_uv_transform(
		&irid_thick_u,
		&irid_thick_v,
		shader.material.iridescence_thickness_transform,
	)
	apply_uv_transform(&trans_u, &trans_v, shader.material.transmission_transform)

	sampled_base := memory.texture_sample_trilinear_rgb_quad4(shader.texture, base_u, base_v, lod)
	sampled_mr: [4]vmath.Vec3f
	if shader.metallic_roughness_texture != nil {
		sampled_mr = memory.texture_sample_trilinear_rgb_quad4(
			shader.metallic_roughness_texture,
			mr_u,
			mr_v,
			mr_lod,
		)
	}

	sampled_normal: [4]vmath.Vec3f
	use_normal_map := shader.normal_map != nil
	if use_normal_map {
		sampled_normal = memory.texture_sample_trilinear_rgb_quad4(
			shader.normal_map,
			normal_u,
			normal_v,
			normal_lod,
		)
	}

	sampled_emissive: [4]vmath.Vec3f = {{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}}
	if shader.emissive_texture != nil {
		sampled_emissive = memory.texture_sample_trilinear_rgb_quad4(
			shader.emissive_texture,
			emissive_u,
			emissive_v,
			lod,
		)
	}

	sampled_occlusion: [4]vmath.Vec3f = {{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}}
	if shader.occlusion_texture != nil {
		sampled_occlusion = memory.texture_sample_trilinear_rgb_quad4(
			shader.occlusion_texture,
			occlusion_u,
			occlusion_v,
			lod,
		)
	}

	sampled_alpha: [4]f32 = {1, 1, 1, 1}
	if shader.material.alpha_mode != .Opaque {
		packed_alpha := memory.texture_sample_trilinear_quad4(shader.texture, base_u, base_v, lod)
		for lane in 0 ..< 4 {
			sampled_alpha[lane] = f32((packed_alpha[lane] >> 24) & 0xFF) / 255
		}
	}

	sampled_coat: [4]vmath.Vec3f = {{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}}
	if shader.clearcoat_texture != nil {
		sampled_coat = memory.texture_sample_trilinear_rgb_quad4(
			shader.clearcoat_texture,
			coat_u,
			coat_v,
			lod,
		)
	}

	sampled_coat_rough: [4]vmath.Vec3f = {{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}}
	if shader.clearcoat_roughness_texture != nil {
		sampled_coat_rough = memory.texture_sample_trilinear_rgb_quad4(
			shader.clearcoat_roughness_texture,
			coat_rough_u,
			coat_rough_v,
			lod,
		)
	}

	sampled_specular: [4]vmath.Vec3f = {{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}}
	if shader.specular_texture != nil {
		sampled_specular = memory.texture_sample_trilinear_rgb_quad4(
			shader.specular_texture,
			spec_u,
			spec_v,
			lod,
		)
	}

	sampled_spec_color: [4]vmath.Vec3f = {{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}}
	if shader.specular_color_texture != nil {
		sampled_spec_color = memory.texture_sample_trilinear_rgb_quad4(
			shader.specular_color_texture,
			spec_color_u,
			spec_color_v,
			lod,
		)
	}

	sampled_sheen_color: [4]vmath.Vec3f = {{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {1, 1, 1}}
	if shader.sheen_color_texture != nil {
		sampled_sheen_color = memory.texture_sample_trilinear_rgb_quad4(
			shader.sheen_color_texture,
			sheen_color_u,
			sheen_color_v,
			lod,
		)
	}

	sampled_irid: [4]vmath.Vec3f = {{1, 0, 0}, {1, 0, 0}, {1, 0, 0}, {1, 0, 0}}
	if shader.iridescence_texture != nil {
		sampled_irid = memory.texture_sample_trilinear_rgb_quad4(
			shader.iridescence_texture,
			irid_u,
			irid_v,
			lod,
		)
	}

	sampled_transmission: [4]vmath.Vec3f = {{1, 0, 0}, {1, 0, 0}, {1, 0, 0}, {1, 0, 0}}
	if shader.transmission_factor_texture != nil {
		sampled_transmission = memory.texture_sample_trilinear_rgb_quad4(
			shader.transmission_factor_texture,
			trans_u,
			trans_v,
			lod,
		)
	}

	sampled_irid_thick: [4]vmath.Vec3f = {{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}}
	if shader.iridescence_thickness_texture != nil {
		sampled_irid_thick = memory.texture_sample_trilinear_rgb_quad4(
			shader.iridescence_thickness_texture,
			irid_thick_u,
			irid_thick_v,
			lod,
		)
	}

	sampled_aniso: [4]vmath.Vec3f = {{0.5, 0.5, 1}, {0.5, 0.5, 1}, {0.5, 0.5, 1}, {0.5, 0.5, 1}}
	if shader.anisotropy_texture != nil {
		sampled_aniso = memory.texture_sample_trilinear_rgb_quad4(
			shader.anisotropy_texture,
			aniso_u,
			aniso_v,
			lod,
		)
	}

	// glTF sheenRoughnessTexture reads the A channel of the packed texel.
	sampled_sheen_rough_a := [4]f32{1, 1, 1, 1}
	if shader.sheen_roughness_texture != nil {
		packed := memory.texture_sample_trilinear_quad4(
			shader.sheen_roughness_texture,
			sheen_rough_u,
			sheen_rough_v,
			lod,
		)
		for lane in 0 ..< 4 {
			sampled_sheen_rough_a[lane] = f32(packed[lane] >> 24) / 255
		}
	}

	surf_normals: [4]vmath.Vec3f
	if use_normal_map {
		// Transpose to SoA, perturb all four lanes identically, transpose
		// back. Invisible lanes compute defined values that are never read.
		pnx, pny, pnz, ptx, pty, ptz, ptw, pmx, pmy, pmz: [4]f32
		for lane in 0 ..< 4 {
			normal := samples[lane].normal
			tangent := samples[lane].tangent
			decoded := sampled_normal[lane]
			pnx[lane], pny[lane], pnz[lane] = normal.x, normal.y, normal.z
			ptx[lane], pty[lane], ptz[lane], ptw[lane] = tangent.x, tangent.y, tangent.z, tangent.w
			pmx[lane] = decoded.x * 2 - 1
			pmy[lane] = decoded.y * 2 - 1
			pmz[lane] = decoded.z * 2 - 1
		}

		pox, poy, poz := wide.perturb_normals4(
			transmute(simd.f32x4)pnx,
			transmute(simd.f32x4)pny,
			transmute(simd.f32x4)pnz,
			transmute(simd.f32x4)ptx,
			transmute(simd.f32x4)pty,
			transmute(simd.f32x4)ptz,
			transmute(simd.f32x4)ptw,
			transmute(simd.f32x4)pmx,
			transmute(simd.f32x4)pmy,
			transmute(simd.f32x4)pmz,
		)

		ox := transmute([4]f32)pox
		oy := transmute([4]f32)poy
		oz := transmute([4]f32)poz
		for lane in 0 ..< 4 {
			surf_normals[lane] = {ox[lane], oy[lane], oz[lane]}
		}
	} else {
		for lane in 0 ..< 4 {
			surf_normals[lane] = samples[lane].normal
		}
	}

	resolved_quads: [4]pbr.Material
	lit_quads: [4]bool
	aniso_cos := math.cos(shader.material.anisotropy_rotation)
	aniso_sin := math.sin(shader.material.anisotropy_rotation)
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}

		resolved_quads[lane] = pbr.resolve_textured_material(
			shader.material,
			sampled_base[lane],
			sampled_mr[lane],
			shader.metallic_roughness_texture != nil,
		)
		resolved_quads[lane].base_color = {
			resolved_quads[lane].base_color.x * samples[lane].color.x,
			resolved_quads[lane].base_color.y * samples[lane].color.y,
			resolved_quads[lane].base_color.z * samples[lane].color.z,
		}
		resolved_quads[lane].emissive = {
			resolved_quads[lane].emissive.x * sampled_emissive[lane].x,
			resolved_quads[lane].emissive.y * sampled_emissive[lane].y,
			resolved_quads[lane].emissive.z * sampled_emissive[lane].z,
		}

		resolved_quads[lane].alpha *= sampled_alpha[lane]
		resolved_quads[lane].clearcoat = vmath.saturate(
			resolved_quads[lane].clearcoat * sampled_coat[lane].z,
		)
		resolved_quads[lane].clearcoat_roughness = vmath.saturate(
			resolved_quads[lane].clearcoat_roughness * sampled_coat_rough[lane].y,
		)
		resolved_quads[lane].specular_factor = vmath.saturate(
			resolved_quads[lane].specular_factor * sampled_specular[lane].z,
		)

		spec_cf := resolved_quads[lane].specular_color_factor
		resolved_quads[lane].specular_color_factor = {
			spec_cf.x * sampled_spec_color[lane].x,
			spec_cf.y * sampled_spec_color[lane].y,
			spec_cf.z * sampled_spec_color[lane].z,
		}

		sheen_cf := resolved_quads[lane].sheen_color_factor
		resolved_quads[lane].sheen_color_factor = {
			sheen_cf.x * sampled_sheen_color[lane].x,
			sheen_cf.y * sampled_sheen_color[lane].y,
			sheen_cf.z * sampled_sheen_color[lane].z,
		}
		resolved_quads[lane].sheen_roughness_factor = vmath.saturate(
			resolved_quads[lane].sheen_roughness_factor * sampled_sheen_rough_a[lane],
		)
		if shader.iridescence_texture != nil {
			resolved_quads[lane].iridescence = vmath.saturate(
				resolved_quads[lane].iridescence * sampled_irid[lane].x,
			)
		}
		if shader.transmission_factor_texture != nil {
			resolved_quads[lane].transmission = vmath.saturate(
				resolved_quads[lane].transmission * sampled_transmission[lane].x,
			)
		}
		if shader.iridescence_thickness_texture != nil {
			resolved_quads[lane].iridescence_thickness = vmath.lerp(
				resolved_quads[lane].iridescence_thickness_minimum,
				resolved_quads[lane].iridescence_thickness_maximum,
				sampled_irid_thick[lane].y,
			)
		}
		if shader.anisotropy_texture != nil {
			resolved_quads[lane].anisotropy = vmath.saturate(
				resolved_quads[lane].anisotropy * sampled_aniso[lane].z,
			)

			aniso_dir2 := vmath.Vec2f{sampled_aniso[lane].x * 2 - 1, sampled_aniso[lane].y * 2 - 1}
			aniso_len2 := aniso_dir2.x * aniso_dir2.x + aniso_dir2.y * aniso_dir2.y
			if aniso_len2 > 0 {
				aniso_inv_len := 1 / math.sqrt(aniso_len2)
				aniso_dir2 = {aniso_dir2.x * aniso_inv_len, aniso_dir2.y * aniso_inv_len}
				resolved_quads[lane].anisotropy_direction = {
					aniso_cos * aniso_dir2.x - aniso_sin * aniso_dir2.y,
					aniso_sin * aniso_dir2.x + aniso_cos * aniso_dir2.y,
				}
			}
		}
		lit_quads[lane] = shadow_lit(shader, samples[lane].light, surf_normals[lane])
	}

	ambient_irradiance := vmath.Vec3f{shader.ambient, shader.ambient, shader.ambient}
	irradiance: [4]vmath.Vec3f
	env_specular: [4]vmath.Vec3f
	dfg: [4]vmath.Vec2f
	coat_light: [4]vmath.Vec3f
	for lane in 0 ..< 4 {
		irradiance[lane] = ambient_irradiance
	}
	if shader.environment != nil {
		ibl := shader.environment
		shading_normal: [4]vmath.Vec3f
		view_direction: [4]vmath.Vec3f
		view_dot: [4]f32
		rough: [4]f32
		// SoA copies for the vector block below; invisible lanes hold zeros.
		snx, sny, snz, vdx, vdy, vdz: [4]f32
		for lane in 0 ..< 4 {
			if quad.visible_mask & (1 << uint(lane)) == 0 {
				continue
			}

			sn := vmath.normalize(surf_normals[lane])
			vd := vmath.normalize(shader.eye_position - samples[lane].position)
			shading_normal[lane] = sn
			view_direction[lane] = vd
			view_dot[lane] = vmath.dot(sn, vd)
			rough[lane] = resolved_quads[lane].perceptual_roughness
			snx[lane], sny[lane], snz[lane] = sn.x, sn.y, sn.z
			vdx[lane], vdy[lane], vdz[lane] = vd.x, vd.y, vd.z
		}

		dfg_x, dfg_y := wide.brdf_dfg4(transmute(simd.f32x4)view_dot, transmute(simd.f32x4)rough)
		rnx, rny, rnz := wide.reflection4(
			transmute(simd.f32x4)snx,
			transmute(simd.f32x4)sny,
			transmute(simd.f32x4)snz,
			transmute(simd.f32x4)vdx,
			transmute(simd.f32x4)vdy,
			transmute(simd.f32x4)vdz,
			transmute(simd.f32x4)view_dot,
		)
		eu, ev := wide.octahedral_encode4(
			transmute(simd.f32x4)snx,
			transmute(simd.f32x4)sny,
			transmute(simd.f32x4)snz,
		)

		su, sv := wide.octahedral_encode4(rnx, rny, rnz)
		ax := transmute([4]f32)dfg_x
		ay := transmute([4]f32)dfg_y
		eu_arr := transmute([4]f32)eu
		ev_arr := transmute([4]f32)ev
		su_arr := transmute([4]f32)su
		sv_arr := transmute([4]f32)sv
		env_u, env_v: [4]f32
		spec_u1, spec_v1: [4]f32
		for lane in 0 ..< 4 {
			dfg[lane] = {ax[lane], ay[lane]}
			env_u[lane] = eu_arr[lane]
			env_v[lane] = ev_arr[lane]
			spec_u1[lane] = su_arr[lane]
			spec_v1[lane] = sv_arr[lane]
		}

		sampled_irradiance := memory.texture_sample_trilinear_rgb_quad4(
			&ibl.irradiance,
			env_u,
			env_v,
			0,
		)

		do_specular := shader.material.env_specular_scale != 0
		spec_lods: [4]f32
		for lane in 0 ..< 4 {
			if quad.visible_mask & (1 << uint(lane)) == 0 {
				continue
			}

			irradiance[lane] = sampled_irradiance[lane]
			if do_specular {
				spec_lods[lane] = pbr.env_specular_lod(
					resolved_quads[lane].perceptual_roughness,
					len(ibl.specular.levels),
				)
			}
		}
		if do_specular {
			env_specular = memory.texture_sample_trilinear_rgb_quad4_per_lane_lod(
				&ibl.specular,
				spec_u1,
				spec_v1,
				spec_lods,
			)
		}

		coat_factor := vmath.saturate(shader.material.clearcoat)
		if coat_factor != 0 && do_specular {
			if shader.clearcoat_texture != nil || shader.clearcoat_roughness_texture != nil {
				coat_factors: [4]f32
				coat_roughs: [4]f32
				coat_lods: [4]f32
				for lane in 0 ..< 4 {
					coat_factors[lane] = resolved_quads[lane].clearcoat
					coat_roughs[lane] = resolved_quads[lane].clearcoat_roughness
					coat_lods[lane] = pbr.env_specular_lod(
						coat_roughs[lane],
						len(ibl.specular.levels),
					)
				}

				sampled_coat_env := memory.texture_sample_trilinear_rgb_quad4_per_lane_lod(
					&ibl.specular,
					spec_u1,
					spec_v1,
					coat_lods,
				)
				coat_dfg_x, coat_dfg_y := wide.brdf_dfg4(
					transmute(simd.f32x4)view_dot,
					transmute(simd.f32x4)coat_roughs,
				)

				coat_xx := transmute([4]f32)coat_dfg_x
				coat_xy := transmute([4]f32)coat_dfg_y
				for lane in 0 ..< 4 {
					if quad.visible_mask & (1 << uint(lane)) == 0 {
						continue
					}
					coat_light[lane] = pbr.apply_coat_specular_irradiance(
						sampled_coat_env[lane],
						{coat_xx[lane], coat_xy[lane]},
						coat_factors[lane],
						shader.material.env_specular_scale,
					)
				}
			} else {
				coat_roughness := vmath.saturate(shader.material.clearcoat_roughness)
				coat_lod := pbr.env_specular_lod(coat_roughness, len(ibl.specular.levels))
				sampled_coat1 := memory.texture_sample_trilinear_rgb_quad4(
					&ibl.specular,
					spec_u1,
					spec_v1,
					coat_lod,
				)

				coat_vdot := transmute(simd.f32x4)view_dot
				coat_rough := simd.f32x4(coat_roughness)
				coat_dfg_x, coat_dfg_y := wide.brdf_dfg4(coat_vdot, coat_rough)
				coat_xx := transmute([4]f32)coat_dfg_x
				coat_xy := transmute([4]f32)coat_dfg_y
				for lane in 0 ..< 4 {
					if quad.visible_mask & (1 << uint(lane)) == 0 {
						continue
					}
					coat_light[lane] = pbr.apply_coat_specular_irradiance(
						sampled_coat1[lane],
						{coat_xx[lane], coat_xy[lane]},
						coat_factor,
						shader.material.env_specular_scale,
					)
				}
			}
		}
	}
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}
		if resolved_quads[lane].alpha_mode == .Mask &&
		   resolved_quads[lane].alpha < resolved_quads[lane].alpha_cutoff {
			continue
		}

		shaded := shade_pbr(
			shader,
			resolved_quads[lane],
			samples[lane].position,
			surf_normals[lane],
			samples[lane].tangent,
			lit_quads[lane],
			irradiance[lane],
			env_specular[lane],
			dfg[lane],
			coat_light[lane],
			vmath.saturate(
				1 + (sampled_occlusion[lane].x - 1) * resolved_quads[lane].occlusion_strength,
			),
		)
		if hdr != nil {
			index := ((quad_y + (lane >> 1)) * width + quad_x + (lane & 1)) * 3
			if resolved_quads[lane].alpha_mode == .Blend {
				a := resolved_quads[lane].alpha
				hdr[index] = shaded.x * a + hdr[index] * (1 - a)
				hdr[index + 1] = shaded.y * a + hdr[index + 1] * (1 - a)
				hdr[index + 2] = shaded.z * a + hdr[index + 2] * (1 - a)
			} else {
				hdr[index] = shaded.x
				hdr[index + 1] = shaded.y
				hdr[index + 2] = shaded.z
			}
			continue
		}

		pixel_index := (quad_y + (lane >> 1)) * width + quad_x + (lane & 1)
		sr := memory.linear_to_srgb(shaded.x) * 255
		sg := memory.linear_to_srgb(shaded.y) * 255
		sb := memory.linear_to_srgb(shaded.z) * 255
		if resolved_quads[lane].alpha_mode == .Blend {
			a := resolved_quads[lane].alpha
			dst := color[pixel_index]
			dr := f32((dst >> 16) & 0xFF)
			dg := f32((dst >> 8) & 0xFF)
			db := f32(dst & 0xFF)
			color[pixel_index] = memory.pack_channels(
				{sb * a + db * (1 - a), sg * a + dg * (1 - a), sr * a + dr * (1 - a), 255},
			)
		} else {
			color[pixel_index] = memory.pack_channels({sb, sg, sr, 255})
		}
	}
}

// Rasterizer user context for one PBR triangle's quads.
@(private = "file")
Pbr_Draw_Context :: struct {
	color:   []u32,
	hdr:     []f32,
	width:   int,
	shader:  ^Floor_Shader,
	a, b, c: raster.Clip_Vertex,
}

pbr_quad_lods :: proc(shader: ^Floor_Shader, u: [4]vmath.Vec2f) -> (lod, mr_lod, normal_lod: f32) {
	derivatives := memory.quad_derivatives(u)
	lod = memory.mip_lod(
		derivatives,
		shader.texture.levels[0].width,
		shader.texture.levels[0].height,
	)

	mr_lod = lod
	if shader.metallic_roughness_texture != nil {
		mr_lod = memory.mip_lod(
			derivatives,
			shader.metallic_roughness_texture.levels[0].width,
			shader.metallic_roughness_texture.levels[0].height,
		)
	}

	normal_lod = lod
	if shader.normal_map != nil {
		normal_lod = memory.mip_lod(
			derivatives,
			shader.normal_map.levels[0].width,
			shader.normal_map.levels[0].height,
		)
	}
	return lod, mr_lod, normal_lod
}

store_pbr_samples :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Floor_Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Pbr_Sample,
) {
	u: [4]vmath.Vec2f
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv
	}

	lod, mr_lod, normal_lod := pbr_quad_lods(shader, u)
	store_pbr_quad(
		color,
		hdr,
		width,
		shader,
		quad,
		quad_x,
		quad_y,
		samples,
		lod,
		mr_lod,
		normal_lod,
	)
}

@(private = "file")
draw_pbr_quad_emit :: proc(user: rawptr, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	ctx := (^Pbr_Draw_Context)(user)
	samples := floor_interpolate_pbr_quad(ctx.a, ctx.b, ctx.c, quad.lanes)
	store_pbr_samples(ctx.color, ctx.hdr, ctx.width, ctx.shader, quad, quad_x, quad_y, &samples)
}

// Rasterizes one prepared triangle with the PBR shader into the color and
// depth planes of `fb`, restricted to `region`.
rasterize_prepared_pbr :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Floor_Shader,
	tri: ^Prepared_Triangle,
	region: raster.Raster_Region = raster.FULL_REGION,
	hiz: ^raster.HiZ_Pyramid = nil,
) {
	ctx := Pbr_Draw_Context {
		color  = fb.color,
		hdr    = fb.hdr,
		width  = fb.width,
		shader = shader,
		a      = tri.vertices[0],
		b      = tri.vertices[1],
		c      = tri.vertices[2],
	}
	raster.rasterize_triangle_quads(
		tri.setup,
		fb.width,
		fb.height,
		fb.depth,
		&ctx,
		draw_pbr_quad_emit,
		region,
		hiz,
	)
}

// Rasterizes one clipped triangle with the PBR shader into the color and
// depth planes of `fb`.
draw_pbr_triangle :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Floor_Shader,
	a, b, c: raster.Clip_Vertex,
	stats: ^SceneRenderDiagnostics_Local = nil,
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

	tri := Prepared_Triangle {
		setup    = setup,
		vertices = verts,
	}
	if stats != nil {
		stats.prepared_triangles += 1
	}

	rasterize_prepared_pbr(fb, shader, &tri, raster.FULL_REGION)
	if stats != nil {
		stats.rasterized_triangle_submissions += 1
	}
}

// Serial draw of the whole mesh through the PBR path. With chunks, only
// chunks surviving the frustum test are drawn, in order; without chunks
// the loop below is the exact legacy path. Returns false on a clip error.
draw_pbr_mesh :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Floor_Shader,
	mesh: ^assets.Mesh,
	diagnostics: ^SceneRenderDiagnostics = nil,
	chunks: []assets.SceneChunk = nil,
	lod: vmath.Vec3f = {},
) -> bool {
	local: SceneRenderDiagnostics_Local
	triangle_count := len(mesh.indices) / 3
	if len(chunks) == 0 {
		for triangle_index in 0 ..< triangle_count {
			if !draw_pbr_triangle_indexed(fb, shader, mesh, triangle_index, &local) {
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
			if !draw_pbr_triangle_indexed(fb, shader, mesh, triangle_index, &local) {
				diagnostics_merge(&local, diagnostics)
				return false
			}
		}
	}

	diagnostics_merge(&local, diagnostics)
	return true
}

@(private = "file")
draw_pbr_triangle_indexed :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Floor_Shader,
	mesh: ^assets.Mesh,
	triangle_index: int,
	stats: ^SceneRenderDiagnostics_Local,
) -> bool {
	fan: raster.Clip_Fan
	ok := clip_source_triangle(floor_vertex, shader, mesh, triangle_index, 1, &fan, stats)
	if !ok {
		return false
	}
	for clipped in 0 ..< fan.count {
		tri := fan.triangles[clipped]
		draw_pbr_triangle(fb, shader, tri[0], tri[1], tri[2], stats)
	}
	return true
}
