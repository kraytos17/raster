package floor

import "core:math"
import simd "core:simd"
import "src:memory/texture"
import "src:pbr"
import "src:vmath"
import "src:wide"

// Shades one or two quads of metallic-roughness pixels, optionally with sheen
// and clearcoat, staying in SIMD lanes from the texture samples to the
// framebuffer. Lanes 0 to 3 are the first quad, 4 to 7 the second. Every
// operation keeps the order of the scalar path (store_pbr_quad_scalar), so each
// lane is bit-identical to it. Unlit, anisotropic, iridescent and transmissive
// draws stay on the scalar path.

@(private = "file")
F32x8 :: #simd[8]f32
@(private = "file")
Vec8x3 :: [3]F32x8

@(private = "file")
join :: #force_inline proc(a, b: simd.f32x4) -> F32x8 {
	return simd.shuffle(a, b, 0, 1, 2, 3, 4, 5, 6, 7)
}

@(private = "file")
join3 :: #force_inline proc(a, b: [3]simd.f32x4) -> Vec8x3 {
	return {join(a.x, b.x), join(a.y, b.y), join(a.z, b.z)}
}

@(private = "file")
join4 :: #force_inline proc(a, b: [4]simd.f32x4) -> [4]F32x8 {
	return {join(a.x, b.x), join(a.y, b.y), join(a.z, b.z), join(a.w, b.w)}
}

// Whether store_pbr_quads8 covers every term shade_pbr would evaluate for this
// draw.
pbr_core_eligible :: proc(shader: ^Shader, base: ^pbr.Material) -> bool {
	return(
		!base.unlit &&
		base.anisotropy == 0 &&
		base.iridescence == 0 &&
		(base.transmission == 0 || shader.transmission_texture == nil) \
	)
}

// clamp(x, 0, 1) as the scalar code compiles it: NaN maps to 0.
@(private = "file")
sat8 :: #force_inline proc(x: F32x8) -> F32x8 {
	zero, one := F32x8(0), F32x8(1)
	return simd.select(simd.lanes_gt(x, zero), simd.select(simd.lanes_lt(x, one), x, one), zero)
}

@(private = "file")
splat3 :: #force_inline proc(v: vmath.Vec3) -> Vec8x3 {
	return {F32x8(v.x), F32x8(v.y), F32x8(v.z)}
}

@(private = "file")
dot8 :: #force_inline proc(a, b: Vec8x3) -> F32x8 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

@(private = "file")
normalize3 :: #force_inline proc(v: Vec8x3) -> Vec8x3 {
	x, y, z := wide.normalize(v.x, v.y, v.z)
	return {x, y, z}
}

// Per-pixel BRDF inputs shared by every light.
@(private = "file")
Lobe8 :: struct {
	normal, view, diffuse, f0: Vec8x3,
	no_v, alpha2:              F32x8,
	has_coat:                  bool,
	coat, coat_alpha2:         F32x8,
	has_sheen:                 bool,
	sheened:                   #simd[8]u32, // lanes with a nonzero sheen colour
	sheen:                     Vec8x3, // saturated
	sheen_max, sheen_energy_v: F32x8,
	sheen_rough:               [8]f32,
}

@(private = "file")
max3 :: #force_inline proc(v: Vec8x3) -> F32x8 {
	yz := simd.select(simd.lanes_gt(v.y, v.z), v.y, v.z)
	return simd.select(simd.lanes_gt(v.x, yz), v.x, yz)
}

// pbr.sheen_energy.
@(private = "file")
sheen_energy8 :: proc(cosine, roughness: F32x8) -> F32x8 {
	x, y := wide.brdf_dfg(cosine, roughness)
	return sat8(x + y)
}

// perceptual_roughness_to_alpha with the clamp the lobes apply, squared.
@(private = "file")
roughness_alpha2 :: #force_inline proc(roughness: F32x8) -> F32x8 {
	rough := sat8(roughness)
	squared := rough * rough
	minimum := F32x8(pbr.MINIMUM_ALPHA)
	alpha := simd.select(simd.lanes_gt(squared, minimum), squared, minimum)
	return alpha * alpha
}

@(private = "file")
ggx8 :: #force_inline proc(no_h, alpha2: F32x8) -> F32x8 {
	one := F32x8(1)
	denominator_base := no_h * no_h * (alpha2 - one) + one
	return alpha2 / (F32x8(f32(math.PI)) * denominator_base * denominator_base)
}

// smith_ggx_correlated_visibility for positive cosines.
@(private = "file")
smith8 :: #force_inline proc(no_v, no_l, alpha2: F32x8) -> F32x8 {
	zero, one := F32x8(0), F32x8(1)
	lambda_v := no_l * simd.sqrt(no_v * no_v * (one - alpha2) + alpha2)
	lambda_l := no_v * simd.sqrt(no_l * no_l * (one - alpha2) + alpha2)
	denominator := lambda_v + lambda_l
	return simd.select(
		simd.lanes_gt(denominator, zero),
		F32x8(0.5) / denominator,
		zero,
	)
}

// evaluate_direct for one directional light.
@(private = "file")
direct8 :: proc(
	lobe: ^Lobe8,
	light, radiance: Vec8x3,
	visibility: F32x8,
) -> (
	out: Vec8x3,
) {
	zero, one := F32x8(0), F32x8(1)
	no_l := sat8(dot8(lobe.normal, light))
	half_sum := Vec8x3{lobe.view.x + light.x, lobe.view.y + light.y, lobe.view.z + light.z}
	half_length_squared := dot8(half_sum, half_sum)
	half := normalize3(half_sum)
	no_h := sat8(dot8(lobe.normal, half))
	vo_h := sat8(dot8(lobe.view, half))

	one_minus_cosine := one - vo_h
	x2 := one_minus_cosine * one_minus_cosine
	x4 := x2 * x2
	x5 := x4 * one_minus_cosine
	specular_scale := ggx8(no_h, lobe.alpha2) * smith8(lobe.no_v, no_l, lobe.alpha2)
	diffuse_scale := F32x8(1 / f32(math.PI))

	valid :=
		simd.lanes_gt(no_l, zero) &
		simd.lanes_gt(lobe.no_v, zero) &
		simd.lanes_gt(half_length_squared, zero) &
		simd.lanes_le(half_length_squared, F32x8(max(f32)))
	lit := simd.lanes_gt(no_l, zero) & simd.lanes_gt(visibility, zero)
	sheen_scaling, sheen_lobe: F32x8
	if lobe.has_sheen {
		by_view := one - lobe.sheen_max * lobe.sheen_energy_v
		by_light := one - lobe.sheen_max * sheen_energy8(no_l, simd.from_array(lobe.sheen_rough))
		sheen_scaling = sat8(simd.select(simd.lanes_lt(by_view, by_light), by_view, by_light))
		// pow and exp have no bit-identical vector form here.
		active := simd.to_array(valid & lit & lobe.sheened)
		h, v, l := simd.to_array(no_h), simd.to_array(lobe.no_v), simd.to_array(no_l)
		lobes: [8]f32
		for lane in 0 ..< 8 {
			if active[lane] != 0 {
				lobes[lane] =
					pbr.charlie_distribution(h[lane], lobe.sheen_rough[lane]) *
					pbr.sheen_visibility(v[lane], l[lane], lobe.sheen_rough[lane])
			}
		}
		sheen_lobe = simd.from_array(lobes)
	}

	coated: #simd[8]u32
	coat_attenuation, coat_scale: F32x8
	if lobe.has_coat {
		coated = simd.lanes_ne(lobe.coat, zero)
		coat_fresnel := F32x8(0.04) + (one - F32x8(0.04)) * x5
		coat_attenuation = one - coat_fresnel * lobe.coat
		coat_scale =
			lobe.coat *
			ggx8(no_h, lobe.coat_alpha2) *
			smith8(lobe.no_v, no_l, lobe.coat_alpha2) *
			coat_fresnel
	}
	scale := no_l * visibility
	for c in 0 ..< 3 {
		fresnel := lobe.f0[c] + (one - lobe.f0[c]) * x5
		brdf := lobe.diffuse[c] * (one - fresnel) * diffuse_scale + fresnel * specular_scale
		if lobe.has_sheen {
			brdf = simd.select(
				lobe.sheened,
				brdf * sheen_scaling + lobe.sheen[c] * sheen_lobe,
				brdf,
			)
		}
		if lobe.has_coat {
			brdf = simd.select(coated, brdf * coat_attenuation + coat_scale, brdf)
		}
		brdf = simd.select(valid, brdf, zero)
		out[c] = simd.select(lit, brdf * radiance[c] * scale, zero)
	}
	return out
}

// One point or spot light: punctual_attenuation, spot_cone_falloff, then
// evaluate_direct.
@(private = "file")
local_light8 :: proc(
	lobe: ^Lobe8,
	position: Vec8x3,
	light: ^Punctual_Light,
) -> (
	out: Vec8x3,
) {
	zero, one := F32x8(0), F32x8(1)
	to_light := splat3(light.position)
	for c in 0 ..< 3 {
		to_light[c] -= position[c]
	}
	dist := simd.sqrt(dot8(to_light, to_light))
	direction := Vec8x3{to_light.x / dist, to_light.y / dist, to_light.z / dist}
	valid := simd.lanes_gt(dist, zero)
	attenuation := one / (dist * dist)
	if light.range > 0 {
		x := dist / F32x8(light.range)
		cutoff := sat8(one - x * x * x * x)
		attenuation = cutoff * cutoff * attenuation
	}
	if light.kind == .Spot {
		away := Vec8x3{-direction.x, -direction.y, -direction.z}
		cos_view := dot8(away, splat3(light.direction))
		inner, outer := F32x8(light.inner_cosine), F32x8(light.outer_cosine)
		cone: F32x8
		if light.inner_cosine == light.outer_cosine {
			cone = simd.select(simd.lanes_ge(cos_view, inner), one, zero)
		} else {
			t := sat8((cos_view - outer) / (inner - outer))
			cone = t * t * (F32x8(3) - F32x8(2) * t)
		}
		valid &= simd.lanes_gt(cone, zero)
		attenuation *= cone
	}

	radiance := splat3(light.radiance)
	for c in 0 ..< 3 {
		radiance[c] *= attenuation
	}
	out = direct8(lobe, direction, radiance, one)
	for c in 0 ..< 3 {
		out[c] = simd.select(valid, out[c], zero)
	}
	return out
}

// Texture lookups of one quad. Material textures usually share size and
// coordinates, hence the cache.
@(private = "file")
Quad_Textures :: struct {
	uvs:         [2][2][4]f32, // u and v of each texture coordinate set
	derivatives: texture.Quad_Derivatives,
	footprints:  texture.Footprint_Cache,
}

// White where the slot is empty. Inlined, so an empty slot costs one check.
@(private = "file")
sample_slot8 :: #force_inline proc(
	quads: []Quad_Textures,
	tex: ^texture.Texture2D,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
) -> Vec8x3 {
	if tex == nil {
		return splat3({1, 1, 1})
	}
	return sample_bound8(quads, tex, 1 if texcoord == 1 else 0, transform)
}

@(private = "file")
sample_bound8 :: #force_no_inline proc(
	quads: []Quad_Textures,
	tex: ^texture.Texture2D,
	set: int,
	transform: ^pbr.Uv_Transform,
) -> Vec8x3 {
	colors: [2]texture.Rgb4
	for &quad, i in quads {
		uv := quad.uvs[set]
		apply_uv_transform(&uv[0], &uv[1], transform^)
		colors[i] = texture.sample_trilinear_rgb4(
			tex,
			uv[0],
			uv[1],
			quad.derivatives,
			&quad.footprints,
		)
	}
	return join3(colors[0], colors[1])
}

@(private = "file")
sample_alpha8 :: proc(
	quads: []Quad_Textures,
	tex: ^texture.Texture2D,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
) -> F32x8 {
	alpha: [2][4]f32
	for &quad, i in quads {
		uv := quad.uvs[1 if texcoord == 1 else 0]
		apply_uv_transform(&uv[0], &uv[1], transform^)
		packed := texture.sample_trilinear_quad4(
			tex,
			uv[0],
			uv[1],
			quad.derivatives,
			&quad.footprints,
		)
		for lane in 0 ..< 4 {
			alpha[i][lane] = f32(packed[lane] >> 24) / 255
		}
	}
	return simd.from_array(transmute([8]f32)alpha)
}

// The normal-mapped normal, not normalized.
@(private = "file")
mapped_normal8 :: proc(
	tangent: [4]F32x8,
	normal, texel: Vec8x3,
) -> (
	mapped: Vec8x3,
) {
	one, two := F32x8(1), F32x8(2)
	mapped.x, mapped.y, mapped.z = wide.perturb_normals(
		normal.x,
		normal.y,
		normal.z,
		tangent.x,
		tangent.y,
		tangent.z,
		tangent.w,
		texel.x * two - one,
		texel.y * two - one,
		texel.z * two - one,
	)
	return mapped
}

// Sun visibility of the visible lanes whose shading normal faces the sun. The
// others get no sunlight anyway, so their shadow lookup is skipped. `unit` is
// `mapped` normalized.
@(private = "file")
sun_visibility8 :: proc(
	shader: ^Shader,
	light: [4]F32x8,
	geometric, mapped, unit: Vec8x3,
	visible: u32,
) -> (
	visibility: [8]f32,
	any_lit: bool,
) {
	facing := simd.lanes_gt(dot8(unit, splat3(shader.sun_direction)), F32x8(0))
	wanted := visible & u32(transmute(u8)simd.extract_msbs(facing))
	if wanted == 0 {
		return {}, false
	}

	if shader.soft_shadow != nil {
		visibility = soft_shadow_visibility_lanes(
			shader.soft_shadow,
			light,
			unit if shader.normal_map == nil else normalize3(geometric),
			shader.sun_direction,
			wanted,
		)
	} else {
		normals := unload3(mapped)
		x, y := simd.to_array(light.x), simd.to_array(light.y)
		z, w := simd.to_array(light.z), simd.to_array(light.w)
		for normal, lane in normals {
			if wanted & (1 << uint(lane)) != 0 &&
			   shadow_lit(shader, {x[lane], y[lane], z[lane], w[lane]}, normal) {
				visibility[lane] = 1
			}
		}
	}
	return visibility, visibility != {}
}

@(private = "file")
unload3 :: #force_inline proc(v: Vec8x3) -> (lanes: [8]vmath.Vec3) {
	x, y, z := simd.to_array(v.x), simd.to_array(v.y), simd.to_array(v.z)
	for lane in 0 ..< 8 {
		lanes[lane] = {x[lane], y[lane], z[lane]}
	}
	return lanes
}

// Prefiltered environment light times the split-sum specular response.
@(private = "file")
split_sum8 :: #force_inline proc(
	environment, f0: Vec8x3,
	dfg_x, dfg_y, scale: F32x8,
) -> (
	specular: Vec8x3,
) {
	for c in 0 ..< 3 {
		specular[c] = environment[c] * (f0[c] * dfg_x + dfg_y) * scale
	}
	return specular
}

// Shades and stores one or two quads.
@(private)
store_pbr_quads8 :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	base: ^pbr.Material,
	quads: []Pbr_Quad,
) {
	zero, one := F32x8(0), F32x8(1)
	factors := &shader.material
	quad_textures: [2]Quad_Textures = ---
	visible: u32
	for quad, i in quads {
		uv, uv1 := &quad.samples.uv, &quad.samples.uv1
		quad_textures[i] = {
			uvs         = {
				{simd.to_array(uv.x), simd.to_array(uv.y)},
				{simd.to_array(uv1.x), simd.to_array(uv1.y)},
			},
			derivatives = quad.derivatives,
		}
		visible |= quad.visible << uint(4 * i)
	}
	textures := quad_textures[:len(quads)]
	// A single quad fills both halves; the second has no visible lanes.
	first, second := quads[0].samples, quads[len(quads) - 1].samples
	geometric := join3(first.normal, second.normal)
	position := join3(first.position, second.position)
	vertex_color := join4(first.color, second.color)
	mapped := geometric
	if shader.normal_map != nil {
		texel := sample_slot8(
			textures,
			shader.normal_map,
			factors.normal_texcoord,
			&factors.normal_transform,
		)
		tangent := join4(first.tangent, second.tangent)
		mapped = mapped_normal8(tangent, geometric, texel)
	}
	eye := splat3(shader.eye_position)
	lobe: Lobe8
	lobe.normal = normalize3(mapped)
	lobe.view = normalize3({eye.x - position.x, eye.y - position.y, eye.z - position.z})
	view_dot := dot8(lobe.normal, lobe.view)
	lobe.no_v = sat8(view_dot)

	albedo := sample_slot8(
		textures,
		shader.texture,
		factors.base_texcoord,
		&factors.base_transform,
	)
	metal_rough := sample_slot8(
		textures,
		shader.metallic_roughness_texture,
		factors.mr_texcoord,
		&factors.mr_transform,
	)
	emissive := sample_slot8(
		textures,
		shader.emissive_texture,
		factors.emissive_texcoord,
		&factors.emissive_transform,
	)
	occlusion := sample_slot8(
		textures,
		shader.occlusion_texture,
		factors.occlusion_texcoord,
		&factors.occlusion_transform,
	)
	specular_factor := sample_slot8(
		textures,
		shader.specular_texture,
		factors.specular_texcoord,
		&factors.specular_transform,
	)
	specular_color := sample_slot8(
		textures,
		shader.specular_color_texture,
		factors.specular_color_texcoord,
		&factors.specular_color_transform,
	)
	alpha := one
	if base.alpha_mode != .Opaque {
		alpha = sample_alpha8(
			textures,
			shader.texture,
			factors.base_texcoord,
			&factors.base_transform,
		)
	}
	alpha *= F32x8(base.alpha)

	metal := sat8(F32x8(factors.metallic) * metal_rough.z)
	roughness := sat8(F32x8(factors.perceptual_roughness) * metal_rough.y)
	dielectric := one - metal
	d0 := F32x8(pbr.dielectric_f0(base^))
	// A zero specular factor or colour means unset.
	strength := one_if_zero8(sat8(F32x8(base.specular_factor) * specular_factor.z))
	base_color: Vec8x3
	for c in 0 ..< 3 {
		base_color[c] = sat8(F32x8(factors.base_color[c]) * albedo[c]) * vertex_color[c]
		emissive[c] *= F32x8(base.emissive[c])
		tint :=
			strength *
			one_if_zero8(F32x8(base.specular_color_factor[c]) * specular_color[c])
		lobe.diffuse[c] = base_color[c] * dielectric
		lobe.f0[c] = d0 * dielectric * tint + base_color[c] * metal
	}
	lobe.alpha2 = roughness_alpha2(roughness)

	coat_roughness: F32x8
	lobe.has_coat = base.clearcoat != 0
	if lobe.has_coat {
		coat := sample_slot8(
			textures,
			shader.clearcoat_texture,
			factors.clearcoat_texcoord,
			&factors.clearcoat_transform,
		)
		rough := sample_slot8(
			textures,
			shader.clearcoat_roughness_texture,
			factors.coat_rough_texcoord,
			&factors.coat_rough_transform,
		)
		lobe.coat = sat8(F32x8(base.clearcoat) * coat.z)
		coat_roughness = sat8(F32x8(base.clearcoat_roughness) * rough.y)
		lobe.coat_alpha2 = roughness_alpha2(coat_roughness)
	}

	sheen: Vec8x3
	ambient_scaling: F32x8
	lobe.has_sheen = base.sheen_color_factor != {}
	if lobe.has_sheen {
		sheen = sample_slot8(
			textures,
			shader.sheen_color_texture,
			factors.sheen_color_texcoord,
			&factors.sheen_color_transform,
		)
		for c in 0 ..< 3 {
			sheen[c] *= F32x8(base.sheen_color_factor[c])
		}
		rough := one
		if shader.sheen_roughness_texture != nil {
			rough = sample_alpha8(
				textures,
				shader.sheen_roughness_texture,
				factors.sheen_roughness_texcoord,
				&factors.sheen_roughness_transform,
			)
		}
		rough = sat8(F32x8(base.sheen_roughness_factor) * rough)
		lobe.sheen_rough = simd.to_array(rough)
		strongest := max3(sheen)
		lobe.sheened = simd.lanes_gt(strongest, zero)
		lobe.sheen = {sat8(sheen.x), sat8(sheen.y), sat8(sheen.z)}
		lobe.sheen_max = max3(lobe.sheen)
		lobe.sheen_energy_v = sheen_energy8(lobe.no_v, rough)
		ambient_scaling = simd.select(
			lobe.sheened,
			sat8(one - strongest * lobe.sheen_energy_v),
			one,
		)
	}

	direct: Vec8x3
	visibility, any_lit := sun_visibility8(
		shader,
		join4(first.light, second.light),
		geometric,
		mapped,
		lobe.normal,
		visible,
	)
	if any_lit {
		direct = direct8(
			&lobe,
			splat3(shader.sun_direction),
			splat3(shader.sun_radiance),
			simd.from_array(visibility),
		)
	}
	for i in 0 ..< shader.punctual_count {
		light := &shader.punctual[i]
		added: Vec8x3
		switch light.kind {
		case .Directional:
			added = direct8(&lobe, splat3(-light.direction), splat3(light.radiance), one)
		case .Point, .Spot:
			added = local_light8(&lobe, position, light)
		}
		for c in 0 ..< 3 {
			direct[c] += added[c]
		}
	}

	irradiance := splat3({shader.ambient, shader.ambient, shader.ambient})
	specular, coat_light: Vec8x3
	if ibl := shader.environment; ibl != nil {
		n, v := lobe.normal, lobe.view
		normal_u, normal_v := wide.octahedral_encode(n.x, n.y, n.z)
		irradiance = texture.sample_environment_base8(&ibl.irradiance, normal_u, normal_v)
		if factors.env_specular_scale != 0 {
			scale := F32x8(factors.env_specular_scale)
			top := F32x8(f32(len(ibl.specular.levels) - 1))
			x, y, z := wide.reflection(n.x, n.y, n.z, v.x, v.y, v.z, view_dot)
			mirror_u, mirror_v := wide.octahedral_encode(x, y, z)
			environment := texture.sample_environment8(
				&ibl.specular,
				mirror_u,
				mirror_v,
				roughness * top,
			)
			dfg_x, dfg_y := wide.brdf_dfg(view_dot, roughness)
			ambient_scale := scale * ambient_scaling if lobe.has_sheen else scale
			specular = split_sum8(environment, lobe.f0, dfg_x, dfg_y, ambient_scale)
			if lobe.has_coat {
				environment = texture.sample_environment8(
					&ibl.specular,
					mirror_u,
					mirror_v,
					coat_roughness * top,
				)
				dfg_x, dfg_y = wide.brdf_dfg(view_dot, coat_roughness)
				coat_f0 := splat3({0.04, 0.04, 0.04})
				coat_light = split_sum8(environment, coat_f0, dfg_x, dfg_y, scale)
				for c in 0 ..< 3 {
					coat_light[c] *= lobe.coat
				}
			}
		}
	}

	ambient_occlusion := sat8(
		one + (occlusion.x - one) * F32x8(base.occlusion_strength),
	)
	result: Vec8x3
	for c in 0 ..< 3 {
		diffuse := base_color[c] * (irradiance[c] * dielectric) * ambient_occlusion
		if lobe.has_sheen {
			layered :=
				(base_color[c] * dielectric * ambient_scaling + sheen[c] * lobe.sheen_energy_v) *
				irradiance[c] *
				ambient_occlusion
			diffuse = simd.select(lobe.sheened, layered, diffuse)
		}
		result[c] =
			direct[c] +
			diffuse +
			specular[c] * ambient_occlusion +
			coat_light[c] +
			emissive[c]
	}

	if hdr != nil && base.alpha_mode == .Opaque && visible == 0xFF {
		store_hdr_quads8(hdr, width, quads, result)
		return
	}
	shaded, alphas := unload3(result), simd.to_array(alpha)
	for quad, i in quads {
		for lane in 0 ..< 4 {
			index := 4 * i + lane
			if quad.visible & (1 << uint(lane)) == 0 ||
			   base.alpha_mode == .Mask && alphas[index] < base.alpha_cutoff {
				continue
			}

			pixel := (quad.y + (lane >> 1)) * width + quad.x + (lane & 1)
			store_pbr_pixel(color, hdr, pixel, base.alpha_mode, shaded[index], alphas[index])
		}
	}
}

// Two fully visible opaque quads: four rows of two pixels.
@(private = "file")
store_hdr_quads8 :: #force_inline proc(
	hdr: []f32,
	width: int,
	quads: []Pbr_Quad,
	colors: Vec8x3,
) {
	upper := simd.to_array(simd.shuffle(colors.x, colors.y, 0, 8, 1, 9, 4, 12, 5, 13))
	lower := simd.to_array(simd.shuffle(colors.x, colors.y, 2, 10, 3, 11, 6, 14, 7, 15))
	blue := simd.to_array(colors.z)
	for quad, i in quads {
		k := 4 * i
		for red_green, row in ([2][8]f32{upper, lower}) {
			first := ((quad.y + row) * width + quad.x) * 3
			pixels := (^[6]f32)(raw_data(hdr[first:][:6]))
			pixels^ = {
				red_green[k],
				red_green[k + 1],
				blue[k + 2 * row],
				red_green[k + 2],
				red_green[k + 3],
				blue[k + 2 * row + 1],
			}
		}
	}
}

@(private = "file")
one_if_zero8 :: #force_inline proc(x: F32x8) -> F32x8 {
	return simd.select(simd.lanes_ne(x, F32x8(0)), x, F32x8(1))
}
