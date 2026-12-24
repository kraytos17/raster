package floor

import "core:math"
import simd "core:simd"
import "src:memory/texture"
import "src:pbr"
import "src:raster"
import "src:vmath"
import "src:wide"

// Shades a quad of metallic-roughness pixels, optionally with sheen and
// clearcoat, staying in SIMD lanes from the texture samples to the framebuffer.
// Every operation keeps the order of the scalar path (store_pbr_quad_scalar),
// so each lane is bit-identical to it. Unlit, anisotropic, iridescent and
// transmissive draws stay on the scalar path.

@(private = "file")
Vec4x3 :: [3]simd.f32x4

// Whether store_pbr_quad4 covers every term shade_pbr would evaluate for this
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
sat4 :: #force_inline proc(x: simd.f32x4) -> simd.f32x4 {
	zero, one := simd.f32x4(0), simd.f32x4(1)
	return simd.select(simd.lanes_gt(x, zero), simd.select(simd.lanes_lt(x, one), x, one), zero)
}

@(private = "file")
splat3 :: #force_inline proc(v: vmath.Vec3) -> Vec4x3 {
	return {simd.f32x4(v.x), simd.f32x4(v.y), simd.f32x4(v.z)}
}

@(private = "file")
load3 :: #force_inline proc(v: [4]vmath.Vec3) -> Vec4x3 {
	return {
		simd.f32x4{v[0].x, v[1].x, v[2].x, v[3].x},
		simd.f32x4{v[0].y, v[1].y, v[2].y, v[3].y},
		simd.f32x4{v[0].z, v[1].z, v[2].z, v[3].z},
	}
}

@(private = "file")
dot4 :: #force_inline proc(a, b: Vec4x3) -> simd.f32x4 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

@(private = "file")
normalize3 :: #force_inline proc(v: Vec4x3) -> Vec4x3 {
	x, y, z := wide.normalize4(v.x, v.y, v.z)
	return {x, y, z}
}

// Per-pixel BRDF inputs shared by every light.
@(private = "file")
Lobe4 :: struct {
	normal, view, diffuse, f0: Vec4x3,
	no_v, alpha2:              simd.f32x4,
	has_coat:                  bool,
	coat, coat_alpha2:         simd.f32x4,
	has_sheen:                 bool,
	sheened:                   #simd[4]u32, // lanes with a nonzero sheen colour
	sheen:                     Vec4x3, // saturated
	sheen_max, sheen_energy_v: simd.f32x4,
	sheen_rough:               [4]f32,
}

@(private = "file")
max3 :: #force_inline proc(v: Vec4x3) -> simd.f32x4 {
	yz := simd.select(simd.lanes_gt(v.y, v.z), v.y, v.z)
	return simd.select(simd.lanes_gt(v.x, yz), v.x, yz)
}

// pbr.sheen_energy.
@(private = "file")
sheen_energy4 :: proc(cosine, roughness: simd.f32x4) -> simd.f32x4 {
	x, y := wide.brdf_dfg4(cosine, roughness)
	return sat4(x + y)
}

// perceptual_roughness_to_alpha with the clamp the lobes apply, squared.
@(private = "file")
roughness_alpha2 :: #force_inline proc(roughness: simd.f32x4) -> simd.f32x4 {
	rough := sat4(roughness)
	squared := rough * rough
	minimum := simd.f32x4(pbr.MINIMUM_ALPHA)
	alpha := simd.select(simd.lanes_gt(squared, minimum), squared, minimum)
	return alpha * alpha
}

@(private = "file")
ggx4 :: #force_inline proc(no_h, alpha2: simd.f32x4) -> simd.f32x4 {
	one := simd.f32x4(1)
	denominator_base := no_h * no_h * (alpha2 - one) + one
	return alpha2 / (simd.f32x4(f32(math.PI)) * denominator_base * denominator_base)
}

// smith_ggx_correlated_visibility for positive cosines.
@(private = "file")
smith4 :: #force_inline proc(no_v, no_l, alpha2: simd.f32x4) -> simd.f32x4 {
	zero, one := simd.f32x4(0), simd.f32x4(1)
	lambda_v := no_l * simd.sqrt(no_v * no_v * (one - alpha2) + alpha2)
	lambda_l := no_v * simd.sqrt(no_l * no_l * (one - alpha2) + alpha2)
	denominator := lambda_v + lambda_l
	return simd.select(
		simd.lanes_gt(denominator, zero),
		simd.f32x4(0.5) / denominator,
		zero,
	)
}

// evaluate_direct for one directional light.
@(private = "file")
direct4 :: proc(
	lobe: ^Lobe4,
	light, radiance: Vec4x3,
	visibility: simd.f32x4,
) -> (
	out: Vec4x3,
) {
	zero, one := simd.f32x4(0), simd.f32x4(1)
	no_l := sat4(dot4(lobe.normal, light))
	half_sum := Vec4x3{lobe.view.x + light.x, lobe.view.y + light.y, lobe.view.z + light.z}
	half_length_squared := dot4(half_sum, half_sum)
	half := normalize3(half_sum)
	no_h := sat4(dot4(lobe.normal, half))
	vo_h := sat4(dot4(lobe.view, half))

	one_minus_cosine := one - vo_h
	x2 := one_minus_cosine * one_minus_cosine
	x4 := x2 * x2
	x5 := x4 * one_minus_cosine
	specular_scale := ggx4(no_h, lobe.alpha2) * smith4(lobe.no_v, no_l, lobe.alpha2)
	diffuse_scale := simd.f32x4(1 / f32(math.PI))

	valid :=
		simd.lanes_gt(no_l, zero) &
		simd.lanes_gt(lobe.no_v, zero) &
		simd.lanes_gt(half_length_squared, zero) &
		simd.lanes_le(half_length_squared, simd.f32x4(max(f32)))
	lit := simd.lanes_gt(no_l, zero) & simd.lanes_gt(visibility, zero)
	sheen_scaling, sheen_lobe: simd.f32x4
	if lobe.has_sheen {
		by_view := one - lobe.sheen_max * lobe.sheen_energy_v
		by_light := one - lobe.sheen_max * sheen_energy4(no_l, simd.from_array(lobe.sheen_rough))
		sheen_scaling = sat4(simd.select(simd.lanes_lt(by_view, by_light), by_view, by_light))
		// pow and exp have no bit-identical vector form here.
		active := simd.to_array(valid & lit & lobe.sheened)
		h, v, l := simd.to_array(no_h), simd.to_array(lobe.no_v), simd.to_array(no_l)
		lobes: [4]f32
		for lane in 0 ..< 4 {
			if active[lane] != 0 {
				lobes[lane] =
					pbr.charlie_distribution(h[lane], lobe.sheen_rough[lane]) *
					pbr.sheen_visibility(v[lane], l[lane], lobe.sheen_rough[lane])
			}
		}
		sheen_lobe = simd.from_array(lobes)
	}

	coated: #simd[4]u32
	coat_attenuation, coat_scale: simd.f32x4
	if lobe.has_coat {
		coated = simd.lanes_ne(lobe.coat, zero)
		coat_fresnel := simd.f32x4(0.04) + (one - simd.f32x4(0.04)) * x5
		coat_attenuation = one - coat_fresnel * lobe.coat
		coat_scale =
			lobe.coat *
			ggx4(no_h, lobe.coat_alpha2) *
			smith4(lobe.no_v, no_l, lobe.coat_alpha2) *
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
local_light4 :: proc(
	lobe: ^Lobe4,
	position: Vec4x3,
	light: ^Punctual_Light,
) -> (
	out: Vec4x3,
) {
	zero, one := simd.f32x4(0), simd.f32x4(1)
	to_light := splat3(light.position)
	for c in 0 ..< 3 {
		to_light[c] -= position[c]
	}
	dist := simd.sqrt(dot4(to_light, to_light))
	direction := Vec4x3{to_light.x / dist, to_light.y / dist, to_light.z / dist}
	valid := simd.lanes_gt(dist, zero)
	attenuation := one / (dist * dist)
	if light.range > 0 {
		x := dist / simd.f32x4(light.range)
		cutoff := sat4(one - x * x * x * x)
		attenuation = cutoff * cutoff * attenuation
	}
	if light.kind == .Spot {
		away := Vec4x3{-direction.x, -direction.y, -direction.z}
		cos_view := dot4(away, splat3(light.direction))
		inner, outer := simd.f32x4(light.inner_cosine), simd.f32x4(light.outer_cosine)
		cone: simd.f32x4
		if light.inner_cosine == light.outer_cosine {
			cone = simd.select(simd.lanes_ge(cos_view, inner), one, zero)
		} else {
			t := sat4((cos_view - outer) / (inner - outer))
			cone = t * t * (simd.f32x4(3) - simd.f32x4(2) * t)
		}
		valid &= simd.lanes_gt(cone, zero)
		attenuation *= cone
	}

	radiance := splat3(light.radiance)
	for c in 0 ..< 3 {
		radiance[c] *= attenuation
	}
	out = direct4(lobe, direction, radiance, one)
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
sample_slot4 :: #force_inline proc(
	quad: ^Quad_Textures,
	tex: ^texture.Texture2D,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
) -> Vec4x3 {
	if tex == nil {
		return splat3({1, 1, 1})
	}
	return sample_bound4(quad, tex, 1 if texcoord == 1 else 0, transform)
}

@(private = "file")
sample_bound4 :: #force_no_inline proc(
	quad: ^Quad_Textures,
	tex: ^texture.Texture2D,
	set: int,
	transform: ^pbr.Uv_Transform,
) -> Vec4x3 {
	uv := quad.uvs[set]
	apply_uv_transform(&uv[0], &uv[1], transform^)
	return texture.sample_trilinear_rgb4(tex, uv[0], uv[1], quad.derivatives, &quad.footprints)
}

@(private = "file")
sample_alpha4 :: proc(
	quad: ^Quad_Textures,
	tex: ^texture.Texture2D,
	texcoord: int,
	transform: ^pbr.Uv_Transform,
) -> simd.f32x4 {
	uv := quad.uvs[1 if texcoord == 1 else 0]
	apply_uv_transform(&uv[0], &uv[1], transform^)
	packed := texture.sample_trilinear_quad4(
		tex,
		uv[0],
		uv[1],
		quad.derivatives,
		&quad.footprints,
	)
	alpha: [4]f32
	for lane in 0 ..< 4 {
		alpha[lane] = f32(packed[lane] >> 24) / 255
	}
	return simd.from_array(alpha)
}

// The normal-mapped normal, not normalized.
@(private = "file")
mapped_normal4 :: proc(
	samples: ^[4]Pbr_Sample,
	normal, texel: Vec4x3,
) -> (
	mapped: Vec4x3,
) {
	tangents: [4]vmath.Vec3
	signs: [4]f32
	for lane in 0 ..< 4 {
		tangent := samples[lane].tangent
		tangents[lane], signs[lane] = {tangent.x, tangent.y, tangent.z}, tangent.w
	}
	axis := load3(tangents)
	one, two := simd.f32x4(1), simd.f32x4(2)
	mapped.x, mapped.y, mapped.z = wide.perturb_normals4(
		normal.x,
		normal.y,
		normal.z,
		axis.x,
		axis.y,
		axis.z,
		simd.from_array(signs),
		texel.x * two - one,
		texel.y * two - one,
		texel.z * two - one,
	)
	return mapped
}

// Sun visibility of the visible lanes whose shading normal faces the sun. The
// others get no sunlight anyway, so their shadow lookup is skipped.
@(private = "file")
sun_visibility4 :: proc(
	shader: ^Shader,
	samples: ^[4]Pbr_Sample,
	geometric, mapped, unit: Vec4x3,
	visible_mask: u32,
) -> (
	visibility: [4]f32,
	any_lit: bool,
) {
	no_l := simd.to_array(dot4(unit, splat3(shader.sun_direction)))
	soft := shader.soft_shadow
	normals := unload3(normalize3(geometric) if soft != nil else mapped)
	for lane in 0 ..< 4 {
		if !(no_l[lane] > 0) || visible_mask & (1 << uint(lane)) == 0 {
			continue
		}

		light := samples[lane].light
		if soft != nil {
			visibility[lane] = soft_shadow_visibility(
				soft,
				light,
				normals[lane],
				shader.sun_direction,
			)
		} else if shadow_lit(shader, light, normals[lane]) {
			visibility[lane] = 1
		}
		any_lit |= visibility[lane] > 0
	}
	return visibility, any_lit
}

@(private = "file")
unload3 :: #force_inline proc(v: Vec4x3) -> (lanes: [4]vmath.Vec3) {
	x, y, z := simd.to_array(v.x), simd.to_array(v.y), simd.to_array(v.z)
	for lane in 0 ..< 4 {
		lanes[lane] = {x[lane], y[lane], z[lane]}
	}
	return lanes
}

@(private = "file")
sample_environment4 :: #force_inline proc(
	environment: ^texture.Environment_Map,
	u, v, lod: simd.f32x4,
) -> Vec4x3 {
	return load3(
		texture.sample_environment_quad4(
			environment,
			simd.to_array(u),
			simd.to_array(v),
			simd.to_array(lod),
		),
	)
}

// Prefiltered environment light times the split-sum specular response.
@(private = "file")
split_sum4 :: #force_inline proc(
	environment, f0: Vec4x3,
	dfg_x, dfg_y, scale: simd.f32x4,
) -> (
	specular: Vec4x3,
) {
	for c in 0 ..< 3 {
		specular[c] = environment[c] * (f0[c] * dfg_x + dfg_y) * scale
	}
	return specular
}

@(private)
store_pbr_quad4 :: proc(
	color: []u32,
	hdr: []f32,
	width: int,
	shader: ^Shader,
	quad: ^raster.Quad_Barycentrics,
	quad_x, quad_y: int,
	samples: ^[4]Pbr_Sample,
	derivatives: texture.Quad_Derivatives,
	base: ^pbr.Material,
) {
	zero, one := simd.f32x4(0), simd.f32x4(1)
	factors := &shader.material
	normals, positions, vertex_colors: [4]vmath.Vec3
	textures: Quad_Textures
	textures.derivatives = derivatives
	for lane in 0 ..< 4 {
		sample := &samples[lane]
		normals[lane], positions[lane] = sample.normal, sample.position
		vertex_colors[lane] = {sample.color.x, sample.color.y, sample.color.z}
		textures.uvs[0][0][lane], textures.uvs[0][1][lane] = sample.uv.x, sample.uv.y
		textures.uvs[1][0][lane], textures.uvs[1][1][lane] = sample.uv1.x, sample.uv1.y
	}

	geometric, position := load3(normals), load3(positions)
	mapped := geometric
	if shader.normal_map != nil {
		texel := sample_slot4(
			&textures,
			shader.normal_map,
			factors.normal_texcoord,
			&factors.normal_transform,
		)
		mapped = mapped_normal4(samples, geometric, texel)
	}
	eye := splat3(shader.eye_position)
	lobe: Lobe4
	lobe.normal = normalize3(mapped)
	lobe.view = normalize3({eye.x - position.x, eye.y - position.y, eye.z - position.z})
	view_dot := dot4(lobe.normal, lobe.view)
	lobe.no_v = sat4(view_dot)

	albedo := sample_slot4(
		&textures,
		shader.texture,
		factors.base_texcoord,
		&factors.base_transform,
	)
	metal_rough := sample_slot4(
		&textures,
		shader.metallic_roughness_texture,
		factors.mr_texcoord,
		&factors.mr_transform,
	)
	emissive := sample_slot4(
		&textures,
		shader.emissive_texture,
		factors.emissive_texcoord,
		&factors.emissive_transform,
	)
	occlusion := sample_slot4(
		&textures,
		shader.occlusion_texture,
		factors.occlusion_texcoord,
		&factors.occlusion_transform,
	)
	specular_factor := sample_slot4(
		&textures,
		shader.specular_texture,
		factors.specular_texcoord,
		&factors.specular_transform,
	)
	specular_color := sample_slot4(
		&textures,
		shader.specular_color_texture,
		factors.specular_color_texcoord,
		&factors.specular_color_transform,
	)
	alpha := one
	if base.alpha_mode != .Opaque {
		alpha = sample_alpha4(
			&textures,
			shader.texture,
			factors.base_texcoord,
			&factors.base_transform,
		)
	}
	alpha *= simd.f32x4(base.alpha)

	metal := sat4(simd.f32x4(factors.metallic) * metal_rough.z)
	roughness := sat4(simd.f32x4(factors.perceptual_roughness) * metal_rough.y)
	dielectric := one - metal
	d0 := simd.f32x4(pbr.dielectric_f0(base^))
	// A zero specular factor or colour means unset.
	strength := one_if_zero4(sat4(simd.f32x4(base.specular_factor) * specular_factor.z))
	vertex_color := load3(vertex_colors)
	base_color: Vec4x3
	for c in 0 ..< 3 {
		base_color[c] = sat4(simd.f32x4(factors.base_color[c]) * albedo[c]) * vertex_color[c]
		emissive[c] *= simd.f32x4(base.emissive[c])
		tint :=
			strength *
			one_if_zero4(simd.f32x4(base.specular_color_factor[c]) * specular_color[c])
		lobe.diffuse[c] = base_color[c] * dielectric
		lobe.f0[c] = d0 * dielectric * tint + base_color[c] * metal
	}
	lobe.alpha2 = roughness_alpha2(roughness)

	coat_roughness: simd.f32x4
	lobe.has_coat = base.clearcoat != 0
	if lobe.has_coat {
		coat := sample_slot4(
			&textures,
			shader.clearcoat_texture,
			factors.clearcoat_texcoord,
			&factors.clearcoat_transform,
		)
		rough := sample_slot4(
			&textures,
			shader.clearcoat_roughness_texture,
			factors.coat_rough_texcoord,
			&factors.coat_rough_transform,
		)
		lobe.coat = sat4(simd.f32x4(base.clearcoat) * coat.z)
		coat_roughness = sat4(simd.f32x4(base.clearcoat_roughness) * rough.y)
		lobe.coat_alpha2 = roughness_alpha2(coat_roughness)
	}

	sheen: Vec4x3
	ambient_scaling: simd.f32x4
	lobe.has_sheen = base.sheen_color_factor != {}
	if lobe.has_sheen {
		sheen = sample_slot4(
			&textures,
			shader.sheen_color_texture,
			factors.sheen_color_texcoord,
			&factors.sheen_color_transform,
		)
		for c in 0 ..< 3 {
			sheen[c] *= simd.f32x4(base.sheen_color_factor[c])
		}
		rough := one
		if shader.sheen_roughness_texture != nil {
			rough = sample_alpha4(
				&textures,
				shader.sheen_roughness_texture,
				factors.sheen_roughness_texcoord,
				&factors.sheen_roughness_transform,
			)
		}
		rough = sat4(simd.f32x4(base.sheen_roughness_factor) * rough)
		lobe.sheen_rough = simd.to_array(rough)
		strongest := max3(sheen)
		lobe.sheened = simd.lanes_gt(strongest, zero)
		lobe.sheen = {sat4(sheen.x), sat4(sheen.y), sat4(sheen.z)}
		lobe.sheen_max = max3(lobe.sheen)
		lobe.sheen_energy_v = sheen_energy4(lobe.no_v, rough)
		ambient_scaling = simd.select(
			lobe.sheened,
			sat4(one - strongest * lobe.sheen_energy_v),
			one,
		)
	}

	direct: Vec4x3
	visibility, any_lit := sun_visibility4(
		shader,
		samples,
		geometric,
		mapped,
		lobe.normal,
		quad.visible_mask,
	)
	if any_lit {
		direct = direct4(
			&lobe,
			splat3(shader.sun_direction),
			splat3(shader.sun_radiance),
			simd.from_array(visibility),
		)
	}
	for i in 0 ..< shader.punctual_count {
		light := &shader.punctual[i]
		added: Vec4x3
		switch light.kind {
		case .Directional:
			added = direct4(&lobe, splat3(-light.direction), splat3(light.radiance), one)
		case .Point, .Spot:
			added = local_light4(&lobe, position, light)
		}
		for c in 0 ..< 3 {
			direct[c] += added[c]
		}
	}

	irradiance := splat3({shader.ambient, shader.ambient, shader.ambient})
	specular, coat_light: Vec4x3
	if ibl := shader.environment; ibl != nil {
		n, v := lobe.normal, lobe.view
		normal_u, normal_v := wide.octahedral_encode4(n.x, n.y, n.z)
		irradiance = sample_environment4(&ibl.irradiance, normal_u, normal_v, zero)
		if factors.env_specular_scale != 0 {
			scale := simd.f32x4(factors.env_specular_scale)
			top := simd.f32x4(f32(len(ibl.specular.levels) - 1))
			x, y, z := wide.reflection4(n.x, n.y, n.z, v.x, v.y, v.z, view_dot)
			mirror_u, mirror_v := wide.octahedral_encode4(x, y, z)
			environment := sample_environment4(
				&ibl.specular,
				mirror_u,
				mirror_v,
				roughness * top,
			)
			dfg_x, dfg_y := wide.brdf_dfg4(view_dot, roughness)
			ambient_scale := scale * ambient_scaling if lobe.has_sheen else scale
			specular = split_sum4(environment, lobe.f0, dfg_x, dfg_y, ambient_scale)
			if lobe.has_coat {
				environment = sample_environment4(
					&ibl.specular,
					mirror_u,
					mirror_v,
					coat_roughness * top,
				)
				dfg_x, dfg_y = wide.brdf_dfg4(view_dot, coat_roughness)
				coat_f0 := splat3({0.04, 0.04, 0.04})
				coat_light = split_sum4(environment, coat_f0, dfg_x, dfg_y, scale)
				for c in 0 ..< 3 {
					coat_light[c] *= lobe.coat
				}
			}
		}
	}

	ambient_occlusion := sat4(
		one + (occlusion.x - one) * simd.f32x4(base.occlusion_strength),
	)
	result: Vec4x3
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

	shaded, alphas := unload3(result), simd.to_array(alpha)
	for lane in 0 ..< 4 {
		if quad.visible_mask & (1 << uint(lane)) == 0 ||
		   base.alpha_mode == .Mask && alphas[lane] < base.alpha_cutoff {
			continue
		}

		pixel := (quad_y + (lane >> 1)) * width + quad_x + (lane & 1)
		store_pbr_pixel(color, hdr, pixel, base.alpha_mode, shaded[lane], alphas[lane])
	}
}

@(private = "file")
one_if_zero4 :: #force_inline proc(x: simd.f32x4) -> simd.f32x4 {
	return simd.select(simd.lanes_ne(x, simd.f32x4(0)), x, simd.f32x4(1))
}
