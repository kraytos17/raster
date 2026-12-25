package shade

import "core:math"
import "core:simd"
import environments "src:environment"
import "src:pbr"
import "src:raster"
import "src:shadow"
import textures "src:texture"
import "src:vmath"

Shading :: enum {
	Diffuse,
	Pbr,
}

Shader :: struct {
	model_view_projection:         vmath.Mat4,
	light_view_projection:         vmath.Mat4,
	texture:                       ^textures.Texture,
	shadow_map:                    ^shadow.Map, // nil disables shadowing
	sun_direction:                 vmath.Vec3, // unit, from surface toward the sun
	ambient:                       f32,
	sun_scale:                     f32,
	sun_radiance:                  vmath.Vec3,
	punctual:                      [MAX_PUNCTUAL_LIGHTS]Punctual_Light,
	punctual_count:                int,
	shadow_bias:                   f32,
	shadow_slope:                  f32,
	soft_shadow:                   ^shadow.Soft, // replaces the shadow_map test when set
	// PBR uniforms below; ignored on the diffuse path.
	shading:                       Shading,
	material:                      pbr.Material,
	metallic_roughness_texture:    ^textures.Texture, // nil disables the MR map
	normal_map:                    ^textures.Texture, // nil disables normal mapping
	emissive_texture:              ^textures.Texture, // nil = factor only
	occlusion_texture:             ^textures.Texture, // nil = no occlusion
	clearcoat_texture:             ^textures.Texture, // nil = factor only (B channel)
	clearcoat_roughness_texture:   ^textures.Texture, // nil = factor only (G channel)
	specular_texture:              ^textures.Texture, // nil = factor only (B channel)
	specular_color_texture:        ^textures.Texture, // nil = factor only (RGB)
	sheen_color_texture:           ^textures.Texture, // nil = factor only (RGB)
	sheen_roughness_texture:       ^textures.Texture, // nil = factor only (A channel)
	anisotropy_texture:            ^textures.Texture, // nil = factor only (RG axis, B strength)
	iridescence_texture:           ^textures.Texture, // nil = factor only (R strength)
	iridescence_thickness_texture: ^textures.Texture, // nil = thickness maximum (G)
	transmission_texture:          ^textures.Texture, // nil = opaque transmission
	transmission_factor_texture:   ^textures.Texture, // nil = factor only (R channel)
	environment:                   ^environments.Ibl, // nil disables IBL
	eye_position:                  vmath.Vec3,
}

// Attribute layout in Clip_Vertex.attrs, matching the C++ varying order
// (uv, normal, position, light_clip, tangent).
ATTR_UV :: 0

ATTR_NORMAL :: 2

ATTR_POSITION :: 5

ATTR_LIGHT :: 8

ATTR_TANGENT :: 12

ATTR_COLOR :: 16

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

vertex :: proc(
	shader: ^Shader,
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

// Interpolated vertex attributes of a 2x2 quad, one vector per component. The
// fields follow the ATTR_ offsets: attribute i is vector i.
Quad_Samples :: struct {
	uv:       [2]simd.f32x4,
	normal:   [3]simd.f32x4,
	position: [3]simd.f32x4,
	light:    [4]simd.f32x4,
	tangent:  [4]simd.f32x4,
	color:    [4]simd.f32x4,
	uv1:      [2]simd.f32x4,
}

QUAD_SAMPLE_COUNT :: size_of(Quad_Samples) / size_of(simd.f32x4)

// Fills `samples` in place: returning them would copy all of them twice.
interpolate_quad :: proc(
	samples: ^Quad_Samples,
	vertices: ^[3]raster.Clip_Vertex,
	weights: [3]simd.f32x4,
) {
	lanes := (^[QUAD_SAMPLE_COUNT]simd.f32x4)(samples)
	a, b, c := &vertices[0].attrs, &vertices[1].attrs, &vertices[2].attrs
	#unroll for i in 0 ..< QUAD_SAMPLE_COUNT {
		lanes[i] =
			simd.f32x4(a[i]) * weights[0] +
			simd.f32x4(b[i]) * weights[1] +
			simd.f32x4(c[i]) * weights[2]
	}
	// Constant vertex color interpolates to itself exactly; the weighted sum
	// of a constant can drift by ulps and flip quantized pixels on meshes with
	// no COLOR_0 (white default must stay bit-identical).
	#unroll for i in ATTR_COLOR ..< ATTR_COLOR + 4 {
		if a[i] == b[i] && b[i] == c[i] {
			lanes[i] = simd.f32x4(a[i])
		}
	}
}

// Shadow-map test of every lane, as masks, given dot(unit normal, sun). Outside
// the shadow frustum, or with no shadow map, a point counts as lit.
@(private)
shadow_lit_lanes :: proc(shader: ^Shader, light_clip: [4]$T/#simd[$N]f32, dot: T) -> #simd[N]u32 {
	Index :: #simd[N]i32
	Mask :: #simd[N]u32
	if shader.shadow_map == nil {
		return Mask(max(u32))
	}

	zero, one, size := T(0), T(1), T(shadow.MAP_SIZE)
	inverse := one / light_clip.w
	x, y, z := light_clip.x * inverse, light_clip.y * inverse, light_clip.z * inverse
	column := (x + one) * T(0.5) * size
	row := (one - y) * T(0.5) * size
	// False for NaN, so points without a valid position count as lit. The last
	// two also exclude x of 1 or more and y of -1 or less.
	inside :=
		simd.lanes_gt(light_clip.w, zero) &
		simd.lanes_ge(x, -one) &
		simd.lanes_le(y, one) &
		simd.lanes_ge(z, zero) &
		simd.lanes_le(z, one) &
		simd.lanes_lt(column, size) &
		simd.lanes_lt(row, size)
	index :=
		Index(simd.select(inside, row, zero)) * Index(shadow.MAP_SIZE) +
		Index(simd.select(inside, column, zero))

	depths: [N]f32
	for texel, lane in simd.to_array(index) {
		depths[lane] = shader.shadow_map.depth[texel]
	}

	bias := T(shader.shadow_bias) + T(shader.shadow_slope) * (one - simd.max(dot, zero))
	return ~inside | simd.lanes_ge(z + bias, simd.from_array(depths))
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

// Applies a KHR_texture_transform to the coordinates of a quad.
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

// The derivatives of coordinates after apply_uv_transform; the offset drops out.
transform_derivatives :: #force_inline proc(
	d: textures.Quad_Derivatives,
	t: pbr.Uv_Transform,
) -> textures.Quad_Derivatives {
	// Zero scale means unset, as in apply_uv_transform.
	unit := (t.scale.x == 1 && t.scale.y == 1) || (t.scale.x == 0 && t.scale.y == 0)
	if t.rotation == 0 && unit {
		return d
	}
	return turned_derivatives(d, t)
}

@(private = "file")
turned_derivatives :: #force_no_inline proc(
	d: textures.Quad_Derivatives,
	t: pbr.Uv_Transform,
) -> textures.Quad_Derivatives {
	scale := t.scale
	if scale.x == 0 && scale.y == 0 {
		scale = {1, 1}
	}

	c, s := math.cos(t.rotation), math.sin(t.rotation)
	turn :: proc(v, scale: vmath.Vec2, c, s: f32) -> vmath.Vec2 {
		x, y := v.x * scale.x, v.y * scale.y
		return {x * c - y * s, x * s + y * c}
	}
	return {duv_dx = turn(d.duv_dx, scale, c, s), duv_dy = turn(d.duv_dy, scale, c, s)}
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
