package floor

import "core:math"
import simd "core:simd"
import "src:pbr"
import "src:vmath"
import "src:wide"

// Four-lane transcription of shade_pbr for materials using only the isotropic
// metallic-roughness model, optionally under sheen and clearcoat. Every
// operation keeps the scalar order, so each lane is bit-identical to shade_pbr.
// Unlit, anisotropic, iridescent and transmissive draws stay on shade_pbr.

@(private = "file")
Vec4x3 :: [3]simd.f32x4

// Whether shade_pbr4 covers every term shade_pbr would evaluate for this draw.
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

shade_pbr4 :: proc(
	shader: ^Shader,
	base: ^pbr.Material,
	surfaces: ^[4]Surface,
	samples: ^[4]Pbr_Sample,
	surf_normals: [4]vmath.Vec3,
	lit: [4]bool,
	irradiance, env_specular: [4]vmath.Vec3,
	dfg: [4]vmath.Vec2,
	coat_light: [4]vmath.Vec3,
	occlusion: [4]f32,
) -> (
	shaded: [4]vmath.Vec3,
) {
	one := simd.f32x4(1)
	base_color, emissive, tint: Vec4x3
	metallic, roughness, visibility: simd.f32x4
	{
		colors, emissions, tints: [4]vmath.Vec3
		metals, roughs, visible: [4]f32
		for lane in 0 ..< 4 {
			surface := &surfaces[lane]
			colors[lane] = surface.base_color
			emissions[lane] = surface.emissive
			factor := surface.specular_factor if surface.specular_factor != 0 else f32(1)
			cf := surface.specular_color
			tints[lane] = {
				factor * (cf.x if cf.x != 0 else f32(1)),
				factor * (cf.y if cf.y != 0 else f32(1)),
				factor * (cf.z if cf.z != 0 else f32(1)),
			}
			metals[lane] = surface.metallic
			roughs[lane] = surface.roughness
			visible[lane] = 1 if lit[lane] else 0
		}
		base_color, emissive, tint = load3(colors), load3(emissions), load3(tints)
		metallic = simd.from_array(metals)
		roughness = simd.from_array(roughs)
		visibility = simd.from_array(visible)
	}

	positions, to_eye: [4]vmath.Vec3
	for lane in 0 ..< 4 {
		positions[lane] = samples[lane].position
		to_eye[lane] = shader.eye_position - samples[lane].position
	}
	lobe: Lobe4
	lobe.normal = normalize3(load3(surf_normals))
	lobe.view = normalize3(load3(to_eye))
	lobe.no_v = sat4(dot4(lobe.normal, lobe.view))

	metal := sat4(metallic)
	dielectric := one - metal
	d0 := simd.f32x4(pbr.dielectric_f0(base^))
	for c in 0 ..< 3 {
		lobe.diffuse[c] = base_color[c] * dielectric
		lobe.f0[c] = d0 * dielectric * tint[c] + base_color[c] * metal
	}
	lobe.alpha2 = roughness_alpha2(roughness)
	lobe.has_coat = base.clearcoat != 0
	if lobe.has_coat {
		coats, coat_roughs: [4]f32
		for lane in 0 ..< 4 {
			coats[lane] = surfaces[lane].clearcoat
			coat_roughs[lane] = surfaces[lane].clearcoat_roughness
		}
		lobe.coat = sat4(simd.from_array(coats))
		lobe.coat_alpha2 = roughness_alpha2(simd.from_array(coat_roughs))
	}
	lobe.has_sheen = base.sheen_color_factor != {}
	sheen: Vec4x3
	ambient_scaling: simd.f32x4
	if lobe.has_sheen {
		sheens: [4]vmath.Vec3
		for lane in 0 ..< 4 {
			sheens[lane] = surfaces[lane].sheen_color
			lobe.sheen_rough[lane] = surfaces[lane].sheen_roughness
		}
		sheen = load3(sheens)
		strongest := max3(sheen)
		lobe.sheened = simd.lanes_gt(strongest, simd.f32x4(0))
		lobe.sheen = {sat4(sheen.x), sat4(sheen.y), sat4(sheen.z)}
		lobe.sheen_max = max3(lobe.sheen)
		lobe.sheen_energy_v = sheen_energy4(lobe.no_v, simd.from_array(lobe.sheen_rough))
		ambient_scaling = simd.select(
			lobe.sheened,
			sat4(one - strongest * lobe.sheen_energy_v),
			one,
		)
	}

	direct := direct4(
		&lobe,
		splat3(shader.sun_direction),
		splat3(shader.sun_radiance),
		visibility,
	)
	for i in 0 ..< shader.punctual_count {
		light := &shader.punctual[i]
		added: Vec4x3
		switch light.kind {
		case .Directional:
			added = direct4(&lobe, splat3(-light.direction), splat3(light.radiance), one)
		case .Point, .Spot:
			added = local_light4(&lobe, load3(positions), light)
		}
		for c in 0 ..< 3 {
			direct[c] += added[c]
		}
	}

	irradiance4 := load3(irradiance)
	environment := load3(env_specular)
	coat := load3(coat_light)
	dfg_x := simd.f32x4{dfg[0].x, dfg[1].x, dfg[2].x, dfg[3].x}
	dfg_y := simd.f32x4{dfg[0].y, dfg[1].y, dfg[2].y, dfg[3].y}
	ao := simd.from_array(occlusion)
	env_scale := simd.f32x4(base.env_specular_scale)
	if lobe.has_sheen {
		env_scale *= ambient_scaling
	}
	result: [3][4]f32
	for c in 0 ..< 3 {
		diffuse := base_color[c] * (irradiance4[c] * dielectric) * ao
		if lobe.has_sheen {
			layered :=
				(base_color[c] * dielectric * ambient_scaling + sheen[c] * lobe.sheen_energy_v) *
				irradiance4[c] *
				ao
			diffuse = simd.select(lobe.sheened, layered, diffuse)
		}
		specular := environment[c] * (lobe.f0[c] * dfg_x + dfg_y) * env_scale
		specular *= ao
		result[c] = simd.to_array(direct[c] + diffuse + specular + coat[c] + emissive[c])
	}
	for lane in 0 ..< 4 {
		shaded[lane] = {result.x[lane], result.y[lane], result.z[lane]}
	}
	return shaded
}
