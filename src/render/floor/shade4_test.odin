package floor

import "core:testing"
import "src:pbr"
import "src:vmath"

@(private = "file")
Random :: struct {
	state: u64,
}

// xorshift64: uniform in [0, 1).
@(private = "file")
unit :: proc(r: ^Random) -> f32 {
	r.state ~= r.state << 13
	r.state ~= r.state >> 7
	r.state ~= r.state << 17
	return f32(r.state >> 40) / (1 << 24)
}

// Unit interval with the end points over-represented.
@(private = "file")
factor :: proc(r: ^Random) -> f32 {
	pick := unit(r)
	if pick < 0.1 {
		return 0
	}
	if pick < 0.2 {
		return 1
	}
	return unit(r)
}

@(private = "file")
direction :: proc(r: ^Random) -> vmath.Vec3 {
	if unit(r) < 0.05 {
		return {}
	}
	return {unit(r) * 2 - 1, unit(r) * 2 - 1, unit(r) * 2 - 1}
}

@(private = "file")
color :: proc(r: ^Random) -> vmath.Vec3 {
	return {factor(r), factor(r), factor(r)}
}

@(test)
test_shade_pbr4_matches_scalar_shading :: proc(t: ^testing.T) {
	random := Random{0x9E3779B97F4A7C15}
	r := &random
	differing := 0
	nonzero := 0
	for quad in 0 ..< 2000 {
		shader := Shader {
			eye_position  = direction(r) * 3,
			sun_direction = vmath.normalize(direction(r)),
			sun_radiance  = color(r) * 3,
		}
		if quad % 2 == 0 {
			shader.punctual_count = 2
			for i in 0 ..< 2 {
				shader.punctual[i] = {
					kind      = .Directional,
					direction = vmath.normalize(direction(r)),
					radiance  = color(r),
				}
			}
		}
		// Random kinds; the first light may sit exactly on a sample below.
		if quad % 3 == 1 {
			shader.punctual_count = 2
			for i in 0 ..< 2 {
				outer := unit(r)
				shader.punctual[i] = {
					kind         = Punctual_Kind(int(unit(r) * 3)),
					position     = direction(r) * 2,
					direction    = vmath.normalize(direction(r)),
					radiance     = color(r) * 4,
					range        = 0 if unit(r) < 0.25 else unit(r) * 5,
					inner_cosine = outer if unit(r) < 0.25 else outer + (1 - outer) * unit(r),
					outer_cosine = outer,
				}
			}
		}
		base := pbr.material_default()
		base.ior = 1.5 if quad % 3 == 0 else 0
		base.env_specular_scale = factor(r)
		if quad % 4 == 1 {
			base.clearcoat = 1
		}
		if quad % 5 < 2 {
			base.sheen_color_factor = {1, 1, 1}
		}

		surfaces: [4]Surface
		samples: [4]Pbr_Sample
		normals, irradiance, environment, coat_light: [4]vmath.Vec3
		dfg: [4]vmath.Vec2
		occlusion: [4]f32
		visibility: [4]f32
		for lane in 0 ..< 4 {
			surfaces[lane] = {
				base_color      = color(r),
				emissive        = color(r),
				specular_color  = color(r),
				metallic        = factor(r),
				roughness       = factor(r),
				specular_factor = factor(r),
				alpha           = factor(r),
			}
			if base.sheen_color_factor != {} {
				surfaces[lane].sheen_color = color(r) if unit(r) < 0.8 else {}
				surfaces[lane].sheen_roughness = factor(r)
			}
			if base.clearcoat != 0 {
				surfaces[lane].clearcoat = factor(r)
				surfaces[lane].clearcoat_roughness = factor(r)
				coat_light[lane] = color(r)
			}
			samples[lane].position = direction(r)
			normals[lane] = direction(r)
			// Grazing and head-on cases.
			if quad % 7 == 0 {
				normals[lane] = shader.sun_direction
				samples[lane].position = shader.eye_position - shader.sun_direction
			}
			if quad % 5 == 0 && lane == 0 && shader.punctual_count > 0 {
				samples[lane].position = shader.punctual[0].position
			}
			irradiance[lane] = color(r)
			environment[lane] = color(r)
			dfg[lane] = {factor(r), factor(r)}
			occlusion[lane] = factor(r)
			visibility[lane] = factor(r)
		}

		testing.expect(t, pbr_core_eligible(&shader, &base), "material is eligible")
		wide_shaded := shade_pbr4(
			&shader,
			&base,
			&surfaces,
			&samples,
			normals,
			visibility,
			irradiance,
			environment,
			dfg,
			coat_light,
			occlusion,
		)
		for lane in 0 ..< 4 {
			material := base
			apply_surface(&material, &surfaces[lane])
			scalar := shade_pbr(
				&shader,
				material,
				samples[lane].position,
				normals[lane],
				samples[lane].tangent,
				visibility[lane],
				irradiance[lane],
				environment[lane],
				dfg[lane],
				coat_light[lane],
				occlusion[lane],
			)
			if scalar != wide_shaded[lane] {
				differing += 1
			}
			if scalar != {} {
				nonzero += 1
			}
		}
	}
	testing.expect_value(t, differing, 0)
	testing.expect(t, nonzero > 4000, "cases shade to visible values")
}
