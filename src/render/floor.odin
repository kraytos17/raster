package render

import "src:assets"
import "src:memory"
import "src:raster"
import "src:vmath"

Floor_Shader :: struct {
	model_view_projection: vmath.Mat4f,
	light_view_projection: vmath.Mat4f,
	texture:               ^memory.Texture2D,
	shadow_map:            ^Shadow_Map, // nil disables shadowing
	sun_direction:         vmath.Vec3f, // unit, from surface toward the sun
	ambient:               f32,
	sun_scale:             f32,
	shadow_bias:           f32,
	shadow_slope:          f32,
}

// Attribute layout in Clip_Vertex.attrs, matching the C++ varying order
// (uv, normal, position, light_clip, tangent).
@(private = "file")
ATTR_UV :: 0
@(private = "file")
ATTR_NORMAL :: 2
@(private = "file")
ATTR_POSITION :: 5
@(private = "file")
ATTR_LIGHT :: 8
@(private = "file")
ATTR_TANGENT :: 12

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
}

floor_interpolate_diffuse :: proc(
	a, b, c: raster.Clip_Vertex,
	bary: raster.Pixel_Barycentrics,
) -> Diffuse_Sample {
	wa := bary.a0
	wb := bary.a1
	wc := bary.a2
	return Diffuse_Sample {
		uv = vmath.lerp3(
			attr_vec2(a.attrs, ATTR_UV),
			attr_vec2(b.attrs, ATTR_UV),
			attr_vec2(c.attrs, ATTR_UV),
			wa,
			wb,
			wc,
		),
		normal = vmath.lerp3(
			attr_vec3(a.attrs, ATTR_NORMAL),
			attr_vec3(b.attrs, ATTR_NORMAL),
			attr_vec3(c.attrs, ATTR_NORMAL),
			wa,
			wb,
			wc,
		),
		light = vmath.lerp3(
			attr_vec4(a.attrs, ATTR_LIGHT),
			attr_vec4(b.attrs, ATTR_LIGHT),
			attr_vec4(c.attrs, ATTR_LIGHT),
			wa,
			wb,
			wc,
		),
		tangent = vmath.lerp3(
			attr_vec4(a.attrs, ATTR_TANGENT),
			attr_vec4(b.attrs, ATTR_TANGENT),
			attr_vec4(c.attrs, ATTR_TANGENT),
			wa,
			wb,
			wc,
		),
	}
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
store_diffuse_quad :: proc(
	color: []u32,
	width: int,
	shader: ^Floor_Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Diffuse_Sample,
	lod: f32,
) {
	u: [4]f32
	v: [4]f32
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv.x
		v[lane] = samples[lane].uv.y
	}

	packed := memory.texture_sample_trilinear_quad4(shader.texture, u, v, lod)
	red, green, blue: [4]f32
	ndotl: [4]f32
	lane_sun: [4]f32
	for lane in 0 ..< 4 {
		red[lane] = f32((packed[lane] >> 16) & 0xFF) / 255
		green[lane] = f32((packed[lane] >> 8) & 0xFF) / 255
		blue[lane] = f32(packed[lane] & 0xFF) / 255
		normal := vmath.normalize(samples[lane].normal)
		ndotl[lane] = vmath.dot(normal, shader.sun_direction)
		lit :=
			(quad.visible_mask & (1 << uint(lane))) == 0 ||
			shadow_lit_dot(shader, samples[lane].light, ndotl[lane])
		lane_sun[lane] = lit ? shader.sun_scale : 0
	}
	for lane in 0 ..< 4 {
		diffuse := max(ndotl[lane], 0)
		gain := shader.ambient + diffuse * lane_sun[lane]
		red[lane] = red[lane] * gain
		green[lane] = green[lane] * gain
		blue[lane] = blue[lane] * gain
	}
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 {
			continue
		}

		pixel := Rgb{red[lane], green[lane], blue[lane]}
		color[(quad_y + (lane >> 1)) * width + quad_x + (lane & 1)] = to_argb(pixel)
	}
}

// Rasterizer user context for one triangle's quads.
@(private = "file")
Draw_Context :: struct {
	color:   []u32,
	width:   int,
	shader:  ^Floor_Shader,
	a, b, c: raster.Clip_Vertex,
}

@(private = "file")
draw_quad_emit :: proc(user: rawptr, quad_x, quad_y: int, quad: ^raster.Quad_Barycentrics) {
	ctx := (^Draw_Context)(user)
	samples: [4]Diffuse_Sample
	for lane in 0 ..< 4 {
		samples[lane] = floor_interpolate_diffuse(ctx.a, ctx.b, ctx.c, quad.lanes[lane])
	}

	u: [4]vmath.Vec2f
	for lane in 0 ..< 4 {
		u[lane] = samples[lane].uv
	}

	derivatives := memory.quad_derivatives(u)
	lod := memory.mip_lod(
		derivatives,
		ctx.shader.texture.levels[0].width,
		ctx.shader.texture.levels[0].height,
	)
	store_diffuse_quad(ctx.color, ctx.width, ctx.shader, quad, quad_x, quad_y, &samples, lod)
}

// Rasterizes one clipped triangle with the diffuse shader into the color
// and depth planes of `fb`.
draw_floor_triangle :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Floor_Shader,
	a, b, c: raster.Clip_Vertex,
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

	setup, err := raster.make_screen_triangle(screen, inverse_w, reverse_z)
	if err != .None {
		return
	}

	ctx := Draw_Context {
		color  = fb.color,
		width  = fb.width,
		shader = shader,
		a      = a,
		b      = b,
		c      = c,
	}
	raster.rasterize_triangle_quads(setup, fb.width, fb.height, fb.depth, &ctx, draw_quad_emit)
}

// Serial draw of the whole mesh: clip each source triangle, then rasterize
// every surviving clipped triangle. Returns false on a clip error.
draw_floor_mesh :: proc(
	fb: ^memory.Framebuffer,
	shader: ^Floor_Shader,
	mesh: ^assets.Mesh,
) -> bool {
	for triangle_index in 0 ..< len(mesh.indices) / 3 {
		fan, ok := clip_source_triangle(floor_vertex, shader, mesh, triangle_index, 1)
		if !ok {
			return false
		}
		for clipped in 0 ..< fan.count {
			tri := fan.triangles[clipped]
			draw_floor_triangle(fb, shader, tri[0], tri[1], tri[2])
		}
	}
	return true
}
