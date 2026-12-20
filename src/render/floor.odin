package render

import "core:math"
import simd "core:simd"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:raster"
import "src:vmath"

Floor_Shading :: enum {
	Diffuse,
	Pbr,
}

Floor_Shader :: struct {
	model_view_projection:         vmath.Mat4,
	light_view_projection:         vmath.Mat4,
	texture:                       ^memory.Texture2D,
	shadow_map:                    ^Shadow_Map, // nil disables shadowing
	sun_direction:                 vmath.Vec3, // unit, from surface toward the sun
	ambient:                       f32,
	sun_scale:                     f32,
	sun_radiance:                  vmath.Vec3,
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
	eye_position:                  vmath.Vec3,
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

@(private)
attr_vec2 :: proc(attrs: [raster.CLIP_ATTR_CAPACITY]f32, offset: int) -> vmath.Vec2 {
	return {attrs[offset], attrs[offset + 1]}
}

@(private)
attr_vec3 :: proc(attrs: [raster.CLIP_ATTR_CAPACITY]f32, offset: int) -> vmath.Vec3 {
	return {attrs[offset], attrs[offset + 1], attrs[offset + 2]}
}

@(private)
attr_vec4 :: proc(attrs: [raster.CLIP_ATTR_CAPACITY]f32, offset: int) -> vmath.Vec4 {
	return {attrs[offset], attrs[offset + 1], attrs[offset + 2], attrs[offset + 3]}
}

@(private)
put_vec2 :: proc(attrs: ^[raster.CLIP_ATTR_CAPACITY]f32, offset: int, value: vmath.Vec2) {
	attrs[offset] = value.x
	attrs[offset + 1] = value.y
}

@(private)
put_vec3 :: proc(attrs: ^[raster.CLIP_ATTR_CAPACITY]f32, offset: int, value: vmath.Vec3) {
	attrs[offset] = value.x
	attrs[offset + 1] = value.y
	attrs[offset + 2] = value.z
}

@(private)
put_vec4 :: proc(attrs: ^[raster.CLIP_ATTR_CAPACITY]f32, offset: int, value: vmath.Vec4) {
	attrs[offset] = value.x
	attrs[offset + 1] = value.y
	attrs[offset + 2] = value.z
	attrs[offset + 3] = value.w
}

floor_vertex :: proc(
	shader: ^Floor_Shader,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	world := vmath.Vec4{position.x, position.y, position.z, 1}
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
// weights a0..a2.
Floor_Quad_Sample :: struct {
	uv:       vmath.Vec2,
	normal:   vmath.Vec3,
	position: vmath.Vec3,
	light:    vmath.Vec4,
	tangent:  vmath.Vec4,
	color:    vmath.Vec4,
	uv1:      vmath.Vec2,
}

// Shared quad interpolation pieces for the diffuse/PBR/deferred stores.
// Op order matches the historical per-proc copies exactly.
@(private)
floor_quad_weights :: proc(lanes: [4]raster.Pixel_Barycentrics) -> (w0, w1, w2: simd.f32x4) {
	w0 = {lanes[0].a0, lanes[1].a0, lanes[2].a0, lanes[3].a0}
	w1 = {lanes[0].a1, lanes[1].a1, lanes[2].a1, lanes[3].a1}
	w2 = {lanes[0].a2, lanes[1].a2, lanes[2].a2, lanes[3].a2}
	return
}

@(private)
floor_quad_lerp4 :: proc(ac, bc, cc: f32, w0, w1, w2: simd.f32x4) -> [4]f32 {
	return simd.to_array((simd.f32x4(ac) * w0 + simd.f32x4(bc) * w1 + simd.f32x4(cc) * w2))
}

// Constant vertex color interpolates to itself exactly; the weighted sum
// of a constant can drift by ulps and flip quantized pixels on meshes with
// no COLOR_0 (white default must stay bit-identical).
@(private)
floor_quad_color :: proc(
	a, b, c: raster.Clip_Vertex,
	cr, cg, cb, ca: [4]f32,
) -> (
	out_r, out_g, out_b, out_a: [4]f32,
) {
	out_r, out_g, out_b, out_a = cr, cg, cb, ca
	if a.attrs[ATTR_COLOR] == b.attrs[ATTR_COLOR] && b.attrs[ATTR_COLOR] == c.attrs[ATTR_COLOR] {
		out_r = {
			a.attrs[ATTR_COLOR],
			a.attrs[ATTR_COLOR],
			a.attrs[ATTR_COLOR],
			a.attrs[ATTR_COLOR],
		}
	}
	if a.attrs[ATTR_COLOR + 1] == b.attrs[ATTR_COLOR + 1] &&
	   b.attrs[ATTR_COLOR + 1] == c.attrs[ATTR_COLOR + 1] {
		out_g = {
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
			a.attrs[ATTR_COLOR + 1],
		}
	}
	if a.attrs[ATTR_COLOR + 2] == b.attrs[ATTR_COLOR + 2] &&
	   b.attrs[ATTR_COLOR + 2] == c.attrs[ATTR_COLOR + 2] {
		out_b = {
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
			a.attrs[ATTR_COLOR + 2],
		}
	}
	if a.attrs[ATTR_COLOR + 3] == b.attrs[ATTR_COLOR + 3] &&
	   b.attrs[ATTR_COLOR + 3] == c.attrs[ATTR_COLOR + 3] {
		out_a = {
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
			a.attrs[ATTR_COLOR + 3],
		}
	}
	return
}

floor_interpolate_quad :: proc(
	a, b, c: raster.Clip_Vertex,
	lanes: [4]raster.Pixel_Barycentrics,
	include_tangent := true,
) -> [4]Floor_Quad_Sample {
	w0, w1, w2 := floor_quad_weights(lanes)
	uvx := floor_quad_lerp4(a.attrs[ATTR_UV], b.attrs[ATTR_UV], c.attrs[ATTR_UV], w0, w1, w2)
	uvy := floor_quad_lerp4(
		a.attrs[ATTR_UV + 1],
		b.attrs[ATTR_UV + 1],
		c.attrs[ATTR_UV + 1],
		w0,
		w1,
		w2,
	)

	u1x := floor_quad_lerp4(a.attrs[ATTR_UV1], b.attrs[ATTR_UV1], c.attrs[ATTR_UV1], w0, w1, w2)
	u1y := floor_quad_lerp4(
		a.attrs[ATTR_UV1 + 1],
		b.attrs[ATTR_UV1 + 1],
		c.attrs[ATTR_UV1 + 1],
		w0,
		w1,
		w2,
	)
	nx := floor_quad_lerp4(
		a.attrs[ATTR_NORMAL],
		b.attrs[ATTR_NORMAL],
		c.attrs[ATTR_NORMAL],
		w0,
		w1,
		w2,
	)
	ny := floor_quad_lerp4(
		a.attrs[ATTR_NORMAL + 1],
		b.attrs[ATTR_NORMAL + 1],
		c.attrs[ATTR_NORMAL + 1],
		w0,
		w1,
		w2,
	)
	nz := floor_quad_lerp4(
		a.attrs[ATTR_NORMAL + 2],
		b.attrs[ATTR_NORMAL + 2],
		c.attrs[ATTR_NORMAL + 2],
		w0,
		w1,
		w2,
	)
	px := floor_quad_lerp4(
		a.attrs[ATTR_POSITION],
		b.attrs[ATTR_POSITION],
		c.attrs[ATTR_POSITION],
		w0,
		w1,
		w2,
	)
	py := floor_quad_lerp4(
		a.attrs[ATTR_POSITION + 1],
		b.attrs[ATTR_POSITION + 1],
		c.attrs[ATTR_POSITION + 1],
		w0,
		w1,
		w2,
	)
	pz := floor_quad_lerp4(
		a.attrs[ATTR_POSITION + 2],
		b.attrs[ATTR_POSITION + 2],
		c.attrs[ATTR_POSITION + 2],
		w0,
		w1,
		w2,
	)
	lx := floor_quad_lerp4(
		a.attrs[ATTR_LIGHT],
		b.attrs[ATTR_LIGHT],
		c.attrs[ATTR_LIGHT],
		w0,
		w1,
		w2,
	)
	ly := floor_quad_lerp4(
		a.attrs[ATTR_LIGHT + 1],
		b.attrs[ATTR_LIGHT + 1],
		c.attrs[ATTR_LIGHT + 1],
		w0,
		w1,
		w2,
	)
	lz := floor_quad_lerp4(
		a.attrs[ATTR_LIGHT + 2],
		b.attrs[ATTR_LIGHT + 2],
		c.attrs[ATTR_LIGHT + 2],
		w0,
		w1,
		w2,
	)
	lw := floor_quad_lerp4(
		a.attrs[ATTR_LIGHT + 3],
		b.attrs[ATTR_LIGHT + 3],
		c.attrs[ATTR_LIGHT + 3],
		w0,
		w1,
		w2,
	)

	tx: [4]f32
	ty: [4]f32
	tz: [4]f32
	tw: [4]f32
	if include_tangent {
		tx = floor_quad_lerp4(
			a.attrs[ATTR_TANGENT],
			b.attrs[ATTR_TANGENT],
			c.attrs[ATTR_TANGENT],
			w0,
			w1,
			w2,
		)
		ty = floor_quad_lerp4(
			a.attrs[ATTR_TANGENT + 1],
			b.attrs[ATTR_TANGENT + 1],
			c.attrs[ATTR_TANGENT + 1],
			w0,
			w1,
			w2,
		)
		tz = floor_quad_lerp4(
			a.attrs[ATTR_TANGENT + 2],
			b.attrs[ATTR_TANGENT + 2],
			c.attrs[ATTR_TANGENT + 2],
			w0,
			w1,
			w2,
		)
		tw = floor_quad_lerp4(
			a.attrs[ATTR_TANGENT + 3],
			b.attrs[ATTR_TANGENT + 3],
			c.attrs[ATTR_TANGENT + 3],
			w0,
			w1,
			w2,
		)
	}
	cr := floor_quad_lerp4(
		a.attrs[ATTR_COLOR],
		b.attrs[ATTR_COLOR],
		c.attrs[ATTR_COLOR],
		w0,
		w1,
		w2,
	)
	cg := floor_quad_lerp4(
		a.attrs[ATTR_COLOR + 1],
		b.attrs[ATTR_COLOR + 1],
		c.attrs[ATTR_COLOR + 1],
		w0,
		w1,
		w2,
	)
	cb := floor_quad_lerp4(
		a.attrs[ATTR_COLOR + 2],
		b.attrs[ATTR_COLOR + 2],
		c.attrs[ATTR_COLOR + 2],
		w0,
		w1,
		w2,
	)
	ca := floor_quad_lerp4(
		a.attrs[ATTR_COLOR + 3],
		b.attrs[ATTR_COLOR + 3],
		c.attrs[ATTR_COLOR + 3],
		w0,
		w1,
		w2,
	)

	cr, cg, cb, ca = floor_quad_color(a, b, c, cr, cg, cb, ca)
	out: [4]Floor_Quad_Sample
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

// Single-sample shadow test given dot(normalize(normal), sun). Outside the
// shadow frustum, or with no shadow map, the point counts as lit.
shadow_lit_dot :: proc(shader: ^Floor_Shader, light_clip: vmath.Vec4, dot: f32) -> bool {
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
@(private)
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

// Perturbs an interpolated normal by a tangent-space normal-map sample
// (linear 0..1 channels). With a flat (0.5, 0.5, 1.0) sample the result is
// the input normal.
perturb_normal :: proc(
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
	normal_sample: vmath.Vec3,
) -> vmath.Vec3 {
	axis := vmath.normalize(vmath.Vec3{tangent.x, tangent.y, tangent.z})
	bitangent := vmath.cross(normal, axis) * tangent.w
	return vmath.normalize(
		vmath.Vec3 {
			axis.x * normal_sample.x + bitangent.x * normal_sample.y + normal.x * normal_sample.z,
			axis.y * normal_sample.x + bitangent.y * normal_sample.y + normal.y * normal_sample.z,
			axis.z * normal_sample.x + bitangent.z * normal_sample.y + normal.z * normal_sample.z,
		},
	)
}

// Decodes one byte-domain normal texel to signed tangent space.
decode_normal_sample :: proc(texel: u32) -> vmath.Vec3 {
	return vmath.Vec3 {
		f32((texel >> 16) & 0xFF) / 255 * 2 - 1,
		f32((texel >> 8) & 0xFF) / 255 * 2 - 1,
		f32(texel & 0xFF) / 255 * 2 - 1,
	}
}
