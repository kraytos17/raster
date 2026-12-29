package shade

// Anisotropic highlights, thin-film iridescence and transmission for
// store_pbr_quads, eight lanes at a time.

import "core:math"
import "core:simd"
import "src:pbr"
import "src:texture"
import "src:wide"

@(private)
Mask8 :: #simd[8]u32

@(private = "file")
cross8 :: #force_inline proc(a, b: Vec8x3) -> Vec8x3 {
	return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

@(private = "file")
length8 :: #force_inline proc(x, y, z: simd.f32x8) -> simd.f32x8 {
	return simd.sqrt(x * x + y * y + z * z)
}

// The stretched highlight of an anisotropic surface: what of it does not depend
// on the light.
@(private)
Brushed8 :: struct {
	on:                      Mask8,
	along, across:           Vec8x3, // unit directions in the surface
	alpha_t, alpha_b:        simd.f32x8,
	view_along, view_across: simd.f32x8,
}

// `direction` is the unit direction of the brushing within the tangent frame.
@(private)
brushed_init8 :: proc(
	brushed: ^Brushed8,
	lobe: ^Lobe8,
	tangent: [4]simd.f32x8,
	direction: [2]simd.f32x8,
	strength, roughness: simd.f32x8,
) {
	zero, one := simd.f32x8(0), simd.f32x8(1)
	normal := lobe.normal
	raw := Vec8x3{tangent.x, tangent.y, tangent.z}
	brushed.on = simd.lanes_gt(strength, zero) & simd.lanes_gt(dot8(raw, raw), zero)
	axis := normalize3(raw)
	raw = cross8(normal, axis)
	for c in 0 ..< 3 {
		raw[c] *= tangent.w
	}

	brushed.on &= simd.lanes_gt(dot8(raw, raw), zero)
	bitangent := normalize3(raw)
	for c in 0 ..< 3 {
		raw[c] = axis[c] * direction.x + bitangent[c] * direction.y
	}

	brushed.along = normalize3(raw)
	raw = cross8(normal, brushed.along)
	brushed.on &= simd.lanes_gt(dot8(raw, raw), zero)
	brushed.across = normalize3(raw)

	alpha := simd.max(roughness * roughness, simd.f32x8(pbr.MINIMUM_ALPHA))
	brushed.alpha_t = alpha + (one - alpha) * (strength * strength)
	brushed.alpha_b = alpha
	brushed.view_along = dot8(brushed.along, lobe.view)
	brushed.view_across = dot8(brushed.across, lobe.view)
}

// pbr.ggx_distribution_anisotropic times pbr.ggx_visibility_anisotropic.
@(private)
brushed_specular8 :: proc(
	b: ^Brushed8,
	half, light: Vec8x3,
	no_h, no_v, no_l: simd.f32x8,
) -> simd.f32x8 {
	zero := simd.f32x8(0)
	at, ab := b.alpha_t, b.alpha_b
	a2 := at * ab
	stretched := Vec8x3{ab * dot8(b.along, half), at * dot8(b.across, half), a2 * no_h}
	squared := dot8(stretched, stretched)
	w2 := a2 / squared
	distribution := a2 * w2 * w2 / simd.f32x8(f32(math.PI))
	distribution = simd.select(simd.lanes_le(squared, zero), zero, distribution)

	by_view := no_l * length8(at * b.view_along, ab * b.view_across, no_v)
	by_light := no_v * length8(at * dot8(b.along, light), ab * dot8(b.across, light), no_l)
	sum := by_view + by_light
	visibility := simd.select(simd.lanes_gt(sum, zero), sat8(simd.f32x8(0.5) / sum), zero)
	return distribution * visibility
}

// A thin film over the surface.
@(private)
Film8 :: struct {
	strength, thickness: simd.f32x8, // thickness in nanometres, not zero
	ior:                 f32, // at least 1
}

@(private = "file")
cos8 :: #force_inline proc(x: simd.f32x8) -> simd.f32x8 {
	lanes := simd.to_array(x)
	for &lane in lanes {
		lane = math.cos(lane)
	}
	return simd.from_array(lanes)
}

// pbr.eval_sensitivity: the colour of an optical path difference.
@(private = "file")
sensitivity8 :: proc(path: simd.f32x8, shift: Vec8x3) -> Vec8x3 {
	TWO_PI :: 2 * f32(math.PI)
	WEIGHT :: [4]f32{5.4856e-13, 4.4201e-13, 5.2481e-13, 9.7470e-14}
	POSITION :: [4]f32{1.6810e6, 1.7953e6, 2.2084e6, 2.2399e6}
	VARIANCE :: [4]f32{4.3278e9, 9.3046e9, 6.6121e9, 4.5282e9}

	weights, positions, variances := WEIGHT, POSITION, VARIANCE
	phase := simd.f32x8(TWO_PI) * path * simd.f32x8(1.0e-9)
	// Far enough below zero every exponential is 0.
	LOWEST :: simd.f32x8(-200)
	xyz: Vec8x3
	for i in 0 ..< 4 {
		variance := simd.f32x8(variances[i])
		exponent := -phase * phase * variance
		if i == 3 {
			exponent = -variance * phase * phase
		}

		c := i % 3
		wave := cos8(simd.f32x8(positions[i]) * phase + shift[c])
		height := simd.f32x8(weights[i] * math.sqrt(TWO_PI * variances[i]))
		term := height * wave * wide.exp(simd.max(exponent, LOWEST))
		xyz[c] = xyz[c] + term if i == 3 else term
	}

	x, y, z :=
		xyz.x / simd.f32x8(1.0685e-7), xyz.y / simd.f32x8(1.0685e-7), xyz.z / simd.f32x8(1.0685e-7)
	return {
		simd.f32x8(3.2404542) * x - simd.f32x8(0.9692660) * y + simd.f32x8(0.0556434) * z,
		simd.f32x8(-1.5371385) * x + simd.f32x8(1.8760108) * y - simd.f32x8(0.2040259) * z,
		simd.f32x8(-0.4985314) * x + simd.f32x8(0.0415560) * y + simd.f32x8(1.0572252) * z,
	}
}

// pbr.iridescent_fresnel under air. The film is at least as dense as air, so
// light always enters it.
@(private)
film_fresnel8 :: proc(film: ^Film8, f0: Vec8x3, cosine: simd.f32x8) -> (reflected: Vec8x3) {
	schlick :: #force_inline proc(f0, cosine: simd.f32x8) -> simd.f32x8 {
		rest := simd.f32x8(1) - sat8(cosine)
		x2 := rest * rest
		x5 := x2 * x2 * rest
		return f0 + (simd.f32x8(1) - f0) * x5
	}

	zero, one, pi := simd.f32x8(0), simd.f32x8(1), simd.f32x8(f32(math.PI))
	ior := simd.f32x8(film.ior)
	cos1 := sat8(cosine)
	r12 := schlick(simd.f32x8(pbr.ior_to_fresnel0(film.ior, 1)), cos1)
	t121 := one - r12
	ratio := 1 / film.ior
	cos2 := simd.sqrt(one - simd.f32x8(ratio * ratio) * (one - cos1 * cos1))
	path := simd.f32x8(2 * film.ior) * film.thickness * cos2
	amplitude, step, shift: Vec8x3
	for c in 0 ..< 3 {
		root := simd.sqrt(simd.clamp(f0[c] + simd.f32x8(0.0001), zero, simd.f32x8(0.9999)))
		base_ior := (one + root) / (one - root)
		bend := (base_ior - ior) / (base_ior + ior)
		r23 := schlick(bend * bend, cos2)
		shift[c] = pi + simd.select(simd.lanes_lt(base_ior, ior), pi, zero)
		r123 := simd.clamp(r12 * r23, simd.f32x8(1e-5), simd.f32x8(0.9999))
		step[c] = simd.sqrt(r123)
		bounced := t121 * t121 * r23 / (one - r123)
		reflected[c] = r12 + bounced
		amplitude[c] = bounced - t121
	}
	for order in 1 ..= 2 {
		times := simd.f32x8(f32(order))
		phases := Vec8x3{times * shift.x, times * shift.y, times * shift.z}
		color := sensitivity8(times * path, phases)
		for c in 0 ..< 3 {
			amplitude[c] *= step[c]
			reflected[c] += amplitude[c] * (color[c] * simd.f32x8(2))
		}
	}
	for c in 0 ..< 3 {
		reflected[c] = simd.max(reflected[c], zero)
	}
	return reflected
}

// What shows through a transmissive surface: the copy of the frame, looked up
// where the refracted ray leaves the volume behind it. `through` holds the
// lanes with `amount` above 0 whose ray ends in front of the eye; the light of
// the others is 0. `lanes` are the ones that matter.
@(private)
transmitted8 :: proc(
	shader: ^Shader,
	base: ^pbr.Material,
	lobe: ^Lobe8,
	position, base_color: Vec8x3,
	amount, thickness, roughness: simd.f32x8,
	lanes: u32,
) -> (
	light: Vec8x3,
	through: Mask8,
) {
	zero, one := simd.f32x8(0), simd.f32x8(1)
	eta := 1 / (base.ior if base.ior >= 1 else 1.5)
	k := one - simd.f32x8(eta * eta) * (one - lobe.no_v * lobe.no_v)
	along_normal := simd.f32x8(eta) * lobe.no_v - simd.sqrt(k)

	// Through a volume the ray runs its thickness. A thin wall absorbs nothing,
	// and shifts what is behind it only slightly.
	eye := splat3(shader.eye_position)
	volume := simd.lanes_gt(thickness, zero)
	distance := length8(eye.x - position.x, eye.y - position.y, eye.z - position.z)
	run := simd.select(volume, thickness, distance * simd.f32x8(0.02))
	probe: Vec8x3
	for c in 0 ..< 3 {
		bent := simd.f32x8(eta) * -lobe.view[c] + lobe.normal[c] * along_normal
		probe[c] = position[c] + bent * run
	}

	m := &shader.model_view_projection
	clip: [4]simd.f32x8
	for c in 0 ..< 4 {
		clip[c] =
			simd.f32x8(m[0][c]) * probe.x +
			simd.f32x8(m[1][c]) * probe.y +
			simd.f32x8(m[2][c]) * probe.z +
			simd.f32x8(m[3][c])
	}

	through = simd.lanes_gt(amount, zero) & simd.lanes_gt(run, zero) & simd.lanes_gt(clip.w, zero)
	wanted := lanes & u32(transmute(u8)simd.extract_msbs(through))
	if wanted == 0 {
		return {}, through
	}

	u := clip.x / clip.w * simd.f32x8(0.5) + simd.f32x8(0.5)
	v := simd.f32x8(0.5) - clip.y / clip.w * simd.f32x8(0.5)
	// Lanes that do not matter may hold anything.
	u = simd.select(through & simd.lanes_le(simd.abs(u), simd.f32x8(max(f32))), u, zero)
	v = simd.select(through & simd.lanes_le(simd.abs(v), simd.f32x8(max(f32))), v, zero)
	copy := shader.transmission_texture
	lod := roughness * roughness * simd.f32x8(f32(len(copy.levels) - 1))
	us := transmute([2][4]f32)simd.to_array(u)
	vs := transmute([2][4]f32)simd.to_array(v)
	lods := transmute([2][4]f32)simd.to_array(lod)
	seen: [2]texture.Rgb4
	for quad in 0 ..< 2 {
		if wanted >> uint(4 * quad) & 15 != 0 {
			seen[quad] = texture.sample_trilinear_rgb4_lods(copy, us[quad], vs[quad], lods[quad])
		}
	}

	light = join3(seen[0], seen[1])
	tint := base.attenuation_color
	if base.attenuation_distance > 0 && tint != {} && tint != {1, 1, 1} {
		// Usually one thickness for the whole draw, hence one power.
		ratios := simd.to_array(thickness / simd.f32x8(base.attenuation_distance))
		for c in 0 ..< 3 {
			kept: [8]f32
			for lane in 0 ..< 8 {
				if lane > 0 && ratios[lane] == ratios[lane - 1] {
					kept[lane] = kept[lane - 1]
				} else {
					kept[lane] = math.pow(tint[c], ratios[lane])
				}
			}
			light[c] = simd.select(volume, light[c] * simd.from_array(kept), light[c])
		}
	}
	for c in 0 ..< 3 {
		light[c] = simd.select(through, light[c] * base_color[c] * amount, zero)
	}
	return light, through
}
