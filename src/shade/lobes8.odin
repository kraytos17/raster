package shade

import "core:math"
import "core:simd"
import "src:openness"
import "src:pbr"
import "src:vmath"
import "src:wide"

// clamp(x, 0, 1) as the scalar code compiles it: NaN maps to 0.
@(private)
sat8 :: #force_inline proc(x: simd.f32x8) -> simd.f32x8 {
	zero, one := simd.f32x8(0), simd.f32x8(1)
	return simd.select(simd.lanes_gt(x, zero), simd.select(simd.lanes_lt(x, one), x, one), zero)
}

@(private)
splat3 :: #force_inline proc(v: vmath.Vec3) -> Vec8x3 {
	return {simd.f32x8(v.x), simd.f32x8(v.y), simd.f32x8(v.z)}
}

@(private)
dot8 :: #force_inline proc(a, b: Vec8x3) -> simd.f32x8 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

@(private)
normalize3 :: #force_inline proc(v: Vec8x3) -> Vec8x3 {
	x, y, z := wide.normalize(v.x, v.y, v.z)
	return {x, y, z}
}

// Per-pixel BRDF inputs shared by every light.
@(private)
Lobe8 :: struct {
	normal, view, diffuse, f0: Vec8x3,
	no_v, alpha2:              simd.f32x8,
	has_retro:                 bool, // retroreflection
	retro:                     simd.f32x8, // its weight
	mirrored:                  Vec8x3, // the view about the normal
	has_brushed:               bool, // anisotropy
	brushed:                   Brushed8,
	has_film:                  bool, // iridescence
	film:                      Film8,
	has_coat:                  bool,
	coat, coat_alpha2:         simd.f32x8,
	has_sheen:                 bool,
	sheened:                   #simd[8]u32, // lanes with a nonzero sheen colour
	sheen:                     Vec8x3, // saturated
	sheen_max, sheen_energy_v: simd.f32x8,
	sheen_rough:               [8]f32,
}

@(private)
max3 :: #force_inline proc(v: Vec8x3) -> simd.f32x8 {
	yz := simd.select(simd.lanes_gt(v.y, v.z), v.y, v.z)
	return simd.select(simd.lanes_gt(v.x, yz), v.x, yz)
}

// pbr.sheen_energy.
@(private)
sheen_energy8 :: proc(cosine, roughness: simd.f32x8) -> simd.f32x8 {
	x, y := wide.brdf_dfg(cosine, roughness)
	return sat8(x + y)
}

// perceptual_roughness_to_alpha with the clamp the lobes apply, squared.
@(private)
roughness_alpha2 :: #force_inline proc(roughness: simd.f32x8) -> simd.f32x8 {
	rough := sat8(roughness)
	squared := rough * rough
	minimum := simd.f32x8(pbr.MINIMUM_ALPHA)
	alpha := simd.select(simd.lanes_gt(squared, minimum), squared, minimum)
	return alpha * alpha
}

@(private = "file")
ggx8 :: #force_inline proc(no_h, alpha2: simd.f32x8) -> simd.f32x8 {
	one := simd.f32x8(1)
	denominator_base := no_h * no_h * (alpha2 - one) + one
	return alpha2 / (simd.f32x8(f32(math.PI)) * denominator_base * denominator_base)
}

// smith_ggx_correlated_visibility for positive cosines.
@(private = "file")
smith8 :: #force_inline proc(no_v, no_l, alpha2: simd.f32x8) -> simd.f32x8 {
	zero, one := simd.f32x8(0), simd.f32x8(1)
	lambda_v := no_l * simd.sqrt(no_v * no_v * (one - alpha2) + alpha2)
	lambda_l := no_v * simd.sqrt(no_l * no_l * (one - alpha2) + alpha2)
	denominator := lambda_v + lambda_l
	return simd.select(simd.lanes_gt(denominator, zero), simd.f32x8(0.5) / denominator, zero)
}

// What a view and a light direction make between them.
@(private = "file")
Half8 :: struct {
	vector:         Vec8x3,
	no_h, vo_h, x5: simd.f32x8,
	length_squared: simd.f32x8, // of the sum, before it was normalized
}

@(private = "file")
half8 :: #force_inline proc(normal, view, light: Vec8x3) -> (half: Half8) {
	sum := Vec8x3{view.x + light.x, view.y + light.y, view.z + light.z}
	half.length_squared = dot8(sum, sum)
	half.vector = normalize3(sum)
	half.no_h = sat8(dot8(normal, half.vector))
	half.vo_h = sat8(dot8(view, half.vector))
	one_minus_cosine := simd.f32x8(1) - half.vo_h
	x2 := one_minus_cosine * one_minus_cosine
	x4 := x2 * x2
	half.x5 = x4 * one_minus_cosine
	return half
}

@(private = "file")
has_half8 :: #force_inline proc(half: ^Half8) -> Mask8 {
	return(
		simd.lanes_gt(half.length_squared, simd.f32x8(0)) &
		simd.lanes_le(half.length_squared, simd.f32x8(max(f32))) \
	)
}

// pbr.base_lobe.
@(private = "file")
base_lobe8 :: #force_inline proc(
	lobe: ^Lobe8,
	half: ^Half8,
	brushed: ^Brushed8,
	light: Vec8x3,
	no_l: simd.f32x8,
	gloss: f32,
) -> (
	brdf: Vec8x3,
) {
	zero, one := simd.f32x8(0), simd.f32x8(1)
	specular_scale := ggx8(half.no_h, lobe.alpha2) * smith8(lobe.no_v, no_l, lobe.alpha2)
	if lobe.has_brushed {
		stretched := brushed_specular8(brushed, half.vector, light, half.no_h, lobe.no_v, no_l)
		specular_scale = simd.select(brushed.on, stretched, specular_scale)
	}

	specular_scale *= simd.f32x8(gloss)
	diffuse_scale := simd.f32x8(1 / f32(math.PI))
	reflected: Vec8x3
	strongest: simd.f32x8
	if lobe.has_film {
		reflected = film_fresnel8(&lobe.film, lobe.f0, half.vo_h)
		for c in 0 ..< 3 {
			fresnel := lobe.f0[c] + (one - lobe.f0[c]) * half.x5
			reflected[c] = fresnel + (reflected[c] - fresnel) * lobe.film.strength
		}
		strongest = max3(reflected)
	}
	for c in 0 ..< 3 {
		fresnel := lobe.f0[c] + (one - lobe.f0[c]) * half.x5
		diffuse := lobe.diffuse[c] * (one - fresnel) * diffuse_scale
		brdf[c] = diffuse + fresnel * specular_scale
		if lobe.has_film {
			filmed := (one - strongest) * diffuse + reflected[c] * specular_scale
			brdf[c] = simd.select(simd.lanes_gt(lobe.film.strength, zero), filmed, brdf[c])
		}
	}
	return brdf
}

// evaluate_direct for one directional light.
@(private)
direct8 :: proc(
	lobe: ^Lobe8,
	light, radiance: Vec8x3,
	visibility: simd.f32x8,
	gloss: f32 = 1,
) -> (
	out: Vec8x3,
) {
	zero, one := simd.f32x8(0), simd.f32x8(1)
	no_l := sat8(dot8(lobe.normal, light))
	front := half8(lobe.normal, lobe.view, light)
	no_h := front.no_h
	base := base_lobe8(lobe, &front, &lobe.brushed, light, no_l, gloss)
	if lobe.has_retro {
		back := half8(lobe.normal, lobe.mirrored, light)
		brushed: Brushed8 = ---
		if lobe.has_brushed {
			brushed = lobe.brushed
			brushed.view_along = dot8(brushed.along, lobe.mirrored)
			brushed.view_across = dot8(brushed.across, lobe.mirrored)
		}

		returned := base_lobe8(lobe, &back, &brushed, light, no_l, gloss)
		exists := has_half8(&back)
		retroreflects := simd.lanes_gt(lobe.retro, zero)
		for c in 0 ..< 3 {
			seen := simd.select(exists, returned[c], zero)
			base[c] = simd.select(retroreflects, base[c] + (seen - base[c]) * lobe.retro, base[c])
		}
	}

	valid := simd.lanes_gt(no_l, zero) & simd.lanes_gt(lobe.no_v, zero) & has_half8(&front)
	lit := simd.lanes_gt(no_l, zero) & simd.lanes_gt(visibility, zero)
	sheen_scaling, sheen_lobe: simd.f32x8
	if lobe.has_sheen {
		by_view := one - lobe.sheen_max * lobe.sheen_energy_v
		by_light := one - lobe.sheen_max * sheen_energy8(no_l, simd.from_array(lobe.sheen_rough))
		sheen_scaling = sat8(simd.select(simd.lanes_lt(by_view, by_light), by_view, by_light))
		// pow and exp have no bit-identical vector form here.
		active := simd.to_array(valid & lit & lobe.sheened)
		h, v, l := simd.to_array(no_h), simd.to_array(lobe.no_v), simd.to_array(no_l)
		lobes: [8]f32
		middle: f32 // for the roughness `of`, mostly one for the whole draw
		of := f32(-1)
		for lane in 0 ..< 8 {
			if active[lane] != 0 {
				if lobe.sheen_rough[lane] != of {
					of = lobe.sheen_rough[lane]
					middle = pbr.sheen_middle(of)
				}
				lobes[lane] =
					pbr.charlie_distribution(h[lane], lobe.sheen_rough[lane]) *
					pbr.sheen_visibility(v[lane], l[lane], lobe.sheen_rough[lane], middle)
			}
		}
		sheen_lobe = simd.from_array(lobes)
	}

	coated: #simd[8]u32
	coat_attenuation, coat_scale: simd.f32x8
	if lobe.has_coat {
		coated = simd.lanes_ne(lobe.coat, zero)
		coat_fresnel := simd.f32x8(0.04) + (one - simd.f32x8(0.04)) * front.x5
		coat_attenuation = one - coat_fresnel * lobe.coat
		coat_scale =
			lobe.coat *
			ggx8(no_h, lobe.coat_alpha2) *
			smith8(lobe.no_v, no_l, lobe.coat_alpha2) *
			coat_fresnel *
			simd.f32x8(gloss)
	}

	scale := no_l * visibility
	for c in 0 ..< 3 {
		brdf := base[c]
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
@(private)
local_light8 :: proc(lobe: ^Lobe8, position: Vec8x3, light: ^Punctual_Light) -> (out: Vec8x3) {
	zero, one := simd.f32x8(0), simd.f32x8(1)
	to_light := splat3(light.position)
	for c in 0 ..< 3 {
		to_light[c] -= position[c]
	}

	dist := simd.sqrt(dot8(to_light, to_light))
	direction := Vec8x3{to_light.x / dist, to_light.y / dist, to_light.z / dist}
	valid := simd.lanes_gt(dist, zero)
	attenuation := one / (dist * dist)
	if light.range > 0 {
		x := dist / simd.f32x8(light.range)
		cutoff := sat8(one - x * x * x * x)
		attenuation = cutoff * cutoff * attenuation
	}
	if light.kind == .Spot {
		away := Vec8x3{-direction.x, -direction.y, -direction.z}
		cos_view := dot8(away, splat3(light.direction))
		inner, outer := simd.f32x8(light.inner_cosine), simd.f32x8(light.outer_cosine)
		cone: simd.f32x8
		if light.inner_cosine == light.outer_cosine {
			cone = simd.select(simd.lanes_ge(cos_view, inner), one, zero)
		} else {
			t := sat8((cos_view - outer) / (inner - outer))
			cone = t * t * (simd.f32x8(3) - simd.f32x8(2) * t)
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

// The part of the light around them that walls give back where they hide the rest.
@(private = "file")
WALL_LIGHT :: 0.5

// How much of the environment a reflection sees past the model, from 0 to 1.
// `geometric` is the normal before normal mapping, `reflection` a unit vector.
@(private)
open_share8 :: proc(
	volume: ^openness.Volume,
	position, geometric, reflection: Vec8x3,
) -> simd.f32x8 {
	normal := normalize3(geometric)
	// A cell off the surface, or half of what blends there lies behind it.
	away := simd.f32x8(volume.cell)
	open := openness.sample8(
		volume,
		{position.x + normal.x * away, position.y + normal.y * away, position.z + normal.z * away},
	)

	// A flat surface in the open sees half of all directions, and more of them the
	// closer to its normal. That has to come out as 1.
	facing := simd.max(dot8(reflection, normal), simd.f32x8(0))
	whole := simd.f32x8(0.5) + simd.f32x8(0.75) * facing
	toward := Vec8x3{open[1], open[2], open[3]}
	return sat8((open[0] + dot8(toward, reflection)) / whole)
}

// Reflected light of which only `share` gets past the model. The rest comes from its
// walls, lit about as much as this place.
@(private)
blocked :: #force_inline proc(light, irradiance, share: $T) -> T {
	return light * share + irradiance * (T(WALL_LIGHT) * (T(1) - share))
}
