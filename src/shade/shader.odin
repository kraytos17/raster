package shade

import "core:math"
import "core:simd"
import environments "src:environment"
import "src:openness"
import "src:pbr"
import "src:raster"
import "src:shadow"
import "src:texture"
import "src:vmath"

Shading :: enum {
	Diffuse,
	Pbr,
}

// The sun's shadow map: a hard depth map, or the soft filtered one.
Shadow_Source :: union {
	^shadow.Map,
	^shadow.Soft,
}

Shader :: struct {
	model_view_projection: vmath.Mat4,
	light_view_projection: vmath.Mat4,
	textures:              [pbr.Texture_Slot]^texture.Texture,
	background:            ^texture.Texture, // captured frame behind transmissive surfaces
	shadow:                Shadow_Source, // the sun's shadow map; nil = all lit
	sun_direction:         vmath.Vec3, // unit, from surface toward the sun
	ambient:               f32,
	sun_scale:             f32,
	sun_radiance:          vmath.Vec3,
	sun_gloss:             f32, // 1, or 0 for a sun without highlights
	punctual:              [dynamic; MAX_PUNCTUAL_LIGHTS]Punctual_Light,
	shadow_bias:           f32,
	shadow_slope:          f32,
	// PBR uniforms below; ignored on the diffuse path.
	shading:               Shading,
	material:              pbr.Material,
	environment:           ^environments.Ibl, // nil disables IBL
	openness:              ^openness.Volume, // nil = nothing blocks reflections
	eye_position:          vmath.Vec3,
}

// Attribute layout in Clip_Vertex.attrs: uv, normal, position, light_clip,
// tangent, then colour and the second uv set.
ATTR_UV :: int(offset_of(Quad_Samples, uv) / size_of(simd.f32x4))

ATTR_NORMAL :: int(offset_of(Quad_Samples, normal) / size_of(simd.f32x4))

ATTR_POSITION :: int(offset_of(Quad_Samples, position) / size_of(simd.f32x4))

ATTR_LIGHT :: int(offset_of(Quad_Samples, light) / size_of(simd.f32x4))

ATTR_TANGENT :: int(offset_of(Quad_Samples, tangent) / size_of(simd.f32x4))

ATTR_COLOR :: int(offset_of(Quad_Samples, color) / size_of(simd.f32x4))

ATTR_UV1 :: int(offset_of(Quad_Samples, uv1) / size_of(simd.f32x4))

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

#assert(int(offset_of(Quad_Samples, uv)) == ATTR_UV * size_of(simd.f32x4))
#assert(int(offset_of(Quad_Samples, normal)) == ATTR_NORMAL * size_of(simd.f32x4))
#assert(int(offset_of(Quad_Samples, position)) == ATTR_POSITION * size_of(simd.f32x4))
#assert(int(offset_of(Quad_Samples, light)) == ATTR_LIGHT * size_of(simd.f32x4))
#assert(int(offset_of(Quad_Samples, tangent)) == ATTR_TANGENT * size_of(simd.f32x4))
#assert(int(offset_of(Quad_Samples, color)) == ATTR_COLOR * size_of(simd.f32x4))
#assert(int(offset_of(Quad_Samples, uv1)) == ATTR_UV1 * size_of(simd.f32x4))
#assert(QUAD_SAMPLE_COUNT <= raster.CLIP_ATTR_CAPACITY)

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
shadow_lit_lanes :: proc(depth_map: ^shadow.Map, shader: ^Shader, light_clip: [4]$T/#simd[$N]f32, dot: T) -> #simd[N]u32 {
	Index :: #simd[N]i32
	Mask :: #simd[N]u32
	if depth_map == nil {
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
		depths[lane] = depth_map.depth[texel]
	}

	bias := T(shader.shadow_bias) + T(shader.shadow_slope) * (one - simd.max(dot, zero))
	return ~inside | simd.lanes_ge(z + bias, simd.from_array(depths))
}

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
	if t.rotation == 0 {
		for lane in 0 ..< 4 {
			u[lane] = t.offset.x + u[lane] * scale.x
			v[lane] = t.offset.y + v[lane] * scale.y
		}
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

// transform_derivatives for a quad that several triangles share. The result is `d`
// itself when nothing changes, else `room`.
transform_mixed :: #force_inline proc(
	d: ^texture.Lane_Derivatives,
	t: pbr.Uv_Transform,
	room: ^texture.Lane_Derivatives,
) -> ^texture.Lane_Derivatives {
	if keeps_derivatives(t) {
		return d
	}

	room^ = d^
	for &set in room.sets[:d.count] {
		set = turned_derivatives(set, t)
	}
	return room
}

@(private = "file")
keeps_derivatives :: #force_inline proc(t: pbr.Uv_Transform) -> bool {
	// Zero scale means unset, as in apply_uv_transform.
	unit := (t.scale.x == 1 && t.scale.y == 1) || (t.scale.x == 0 && t.scale.y == 0)
	return t.rotation == 0 && unit
}

// The derivatives of coordinates after apply_uv_transform; the offset drops out.
transform_derivatives :: #force_inline proc(
	d: texture.Quad_Derivatives,
	t: pbr.Uv_Transform,
) -> texture.Quad_Derivatives {
	if keeps_derivatives(t) {
		return d
	}
	return turned_derivatives(d, t)
}

@(private = "file")
turned_derivatives :: #force_no_inline proc(
	d: texture.Quad_Derivatives,
	t: pbr.Uv_Transform,
) -> texture.Quad_Derivatives {
	scale := t.scale
	if scale.x == 0 && scale.y == 0 {
		scale = {1, 1}
	}
	if t.rotation == 0 {
		return {duv_dx = d.duv_dx * scale, duv_dy = d.duv_dy * scale}
	}

	c, s := math.cos(t.rotation), math.sin(t.rotation)
	turn :: proc(v, scale: vmath.Vec2, c, s: f32) -> vmath.Vec2 {
		x, y := v.x * scale.x, v.y * scale.y
		return {x * c - y * s, x * s + y * c}
	}
	return {duv_dx = turn(d.duv_dx, scale, c, s), duv_dy = turn(d.duv_dy, scale, c, s)}
}
