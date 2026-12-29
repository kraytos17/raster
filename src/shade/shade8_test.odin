package shade

import "core:fmt"
import "core:hash/xxhash"
import "core:slice"
import "core:testing"
import environments "src:environment"
import "src:openness"
import "src:pbr"
import "src:shadow"
import "src:texture"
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

@(private = "file")
noise :: proc(
	t: ^testing.T,
	r: ^Random,
	size: int,
	space: texture.Color_Space,
) -> texture.Texture {
	pixels := make([]u32, size * size)
	defer delete(pixels)
	for &pixel in pixels {
		pixel = u32(unit(r) * 65536) << 16 | u32(unit(r) * 65536)
	}
	tex, err := texture.init(size, size, pixels, .Tiled_4x4, space)
	testing.expect_value(t, err, texture.Error.None)
	return tex
}

@(private = "file")
transform :: proc(r: ^Random) -> pbr.Uv_Transform {
	if unit(r) < 0.7 {
		return {}
	}
	return {offset = {unit(r), unit(r)}, rotation = unit(r) * 3, scale = {unit(r) + 0.5, 1}}
}

// Random draws of one or two quads over every feature the SIMD path supports
// must store exactly what the scalar path stores.
@(test)
test_store_pbr_quads_matches_the_scalar_path :: proc(t: ^testing.T) {
	random := Random{0x9E3779B97F4A7C15}
	r := &random
	// Two sizes, a single texel and an anisotropic texture per colour space.
	colors, bytes: [4]texture.Texture
	for size, i in ([4]int{16, 8, 1, 16}) {
		colors[i], bytes[i] = noise(t, r, size, .Srgb), noise(t, r, size, .Encoded_Bytes)
	}
	colors[3].anisotropy, bytes[3].anisotropy = 4, 4
	defer for i in 0 ..< 4 {
		texture.destroy(&colors[i])
		texture.destroy(&bytes[i])
	}
	environment: environments.Ibl
	errs: [2]texture.Error
	environment.irradiance, errs[0] = environments.init(&bytes[1])
	environment.specular, errs[1] = environments.init(&bytes[0])
	testing.expect_value(t, errs, [2]texture.Error{})
	defer environments.destroy(&environment.irradiance)
	defer environments.destroy(&environment.specular)
	volume := openness.Volume {
		cells  = make([][4]f32, 4 * 5 * 6),
		size   = {4, 5, 6},
		origin = {-1, -1, -1},
		cell   = 0.4,
	}
	defer openness.destroy(&volume)
	for &cell in volume.cells {
		cell = {unit(r), unit(r) - 0.5, unit(r) - 0.5, unit(r) - 0.5}
	}
	soft := shadow.Soft {
		depth = make([]f32, shadow.SOFT_SIZE * shadow.SOFT_SIZE),
		view  = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 0.5, 0}, {0, 0, 0.5, 1}},
		texel = 2.0 / shadow.SOFT_SIZE,
	}
	defer delete(soft.depth)
	hard := shadow.init()
	defer shadow.destroy(&hard)
	for &depth in soft.depth {
		depth = unit(r)
	}
	for &depth in hard.depth {
		depth = unit(r)
	}

	pick :: proc(r: ^Random, set: ^[4]texture.Texture, chance: f32) -> ^texture.Texture {
		return &set[int(unit(r) * 4)] if unit(r) < chance else nil
	}
	differing, changed := 0, 0
	// Temporary refactor fingerprint: folds both results of every draw.
	shade_hash: u64
	for draw in 0 ..< 6000 {
		shader := Shader {
			eye_position                  = direction(r) * 3,
			sun_direction                 = vmath.normalize(direction(r)),
			sun_radiance                  = color(r) * 3,
			sun_gloss                     = 0 if unit(r) < 0.3 else 1,
			ambient                       = unit(r),
			shadow_bias                   = shadow.BIAS,
			shadow_slope                  = shadow.SLOPE,
			shading                       = .Pbr,
			texture                       = pick(r, &colors, 1),
			metallic_roughness_texture    = pick(r, &bytes, 0.5),
			normal_map                    = pick(r, &bytes, 0.5),
			emissive_texture              = pick(r, &colors, 0.3),
			occlusion_texture             = pick(r, &bytes, 0.3),
			specular_texture              = pick(r, &bytes, 0.2),
			specular_color_texture        = pick(r, &colors, 0.2),
			retroreflection_texture       = pick(r, &bytes, 0.4),
			clearcoat_texture             = pick(r, &bytes, 0.4),
			clearcoat_roughness_texture   = pick(r, &bytes, 0.4),
			sheen_color_texture           = pick(r, &colors, 0.4),
			sheen_roughness_texture       = pick(r, &bytes, 0.4),
			anisotropy_texture            = pick(r, &bytes, 0.4),
			iridescence_texture           = pick(r, &bytes, 0.4),
			iridescence_thickness_texture = pick(r, &bytes, 0.4),
			transmission_factor_texture   = pick(r, &bytes, 0.4),
			thickness_texture             = pick(r, &bytes, 0.4),
			transmission_texture          = pick(r, &bytes, 0.8),
			environment                   = &environment if unit(r) < 0.8 else nil,
			openness                      = &volume if unit(r) < 0.5 else nil,
		}
		for &column in shader.model_view_projection {
			for &element in column {
				element = unit(r) * 2 - 1
			}
		}
		if unit(r) < 0.7 {
			shader.shadow_map = &hard
		}
		if unit(r) < 0.5 {
			shader.soft_shadow = &soft
		}

		material := pbr.material_default()
		material.base_color = color(r) * 1.5
		material.metallic = factor(r)
		material.perceptual_roughness = factor(r)
		material.emissive = color(r)
		material.occlusion_strength = factor(r)
		material.specular_factor = factor(r)
		// Above 1 too, up to where the reflectance stops.
		material.specular_color_factor = color(r) * (30 if unit(r) < 0.2 else 1)
		material.retroreflection = factor(r) if unit(r) < 0.5 else 0
		material.env_specular_scale = factor(r)
		material.ior = 1.5 if unit(r) < 0.5 else 0
		material.alpha = factor(r)
		material.alpha_cutoff = unit(r)
		material.alpha_mode = pbr.Alpha_Mode(int(unit(r) * 3))
		if unit(r) < 0.4 {
			material.clearcoat = factor(r)
			material.clearcoat_roughness = factor(r)
		}
		if unit(r) < 0.4 {
			material.sheen_color_factor = color(r)
			material.sheen_roughness_factor = factor(r)
		}
		material.unlit = unit(r) < 0.05
		if unit(r) < 0.4 {
			material.anisotropy = factor(r)
			material.anisotropy_rotation = unit(r) * 6
		}
		if unit(r) < 0.4 {
			// Films so thick that no colour is left, too.
			material.iridescence = factor(r)
			material.iridescence_ior = 0 if unit(r) < 0.2 else 1 + unit(r)
			material.iridescence_thickness_minimum = factor(r) * 300
			material.iridescence_thickness_maximum = factor(r) * (900 if unit(r) < 0.8 else 9000)
		}
		if unit(r) < 0.4 {
			material.transmission = factor(r)
			material.thickness = factor(r)
			material.attenuation_color = color(r)
			material.attenuation_distance = factor(r)
		}
		texcoords := [?]^int {
			&material.base_texcoord,
			&material.mr_texcoord,
			&material.normal_texcoord,
			&material.emissive_texcoord,
			&material.occlusion_texcoord,
			&material.specular_texcoord,
			&material.specular_color_texcoord,
			&material.retroreflection_texcoord,
			&material.clearcoat_texcoord,
			&material.coat_rough_texcoord,
			&material.sheen_color_texcoord,
			&material.sheen_roughness_texcoord,
			&material.anisotropy_texcoord,
			&material.iridescence_texcoord,
			&material.iridescence_thickness_texcoord,
			&material.transmission_texcoord,
			&material.thickness_texcoord,
		}
		for texcoord in texcoords {
			texcoord^ = int(unit(r) * 2)
		}
		transforms := [?]^pbr.Uv_Transform {
			&material.base_transform,
			&material.mr_transform,
			&material.normal_transform,
			&material.emissive_transform,
			&material.occlusion_transform,
			&material.specular_transform,
			&material.specular_color_transform,
			&material.retroreflection_transform,
			&material.clearcoat_transform,
			&material.coat_rough_transform,
			&material.sheen_color_transform,
			&material.sheen_roughness_transform,
			&material.anisotropy_transform,
			&material.iridescence_transform,
			&material.iridescence_thickness_transform,
			&material.transmission_transform,
			&material.thickness_transform,
		}
		for slot in transforms {
			slot^ = transform(r)
		}
		// One image for both maps, read alike or not.
		if unit(r) < 0.3 {
			shader.occlusion_texture = shader.metallic_roughness_texture
			if unit(r) < 0.7 {
				material.occlusion_texcoord = material.mr_texcoord
				material.occlusion_transform = material.mr_transform
			}
		}
		shader.material = material

		// Random kinds; the first light may sit exactly on a sample below.
		shader.punctual_count = int(unit(r) * 3)
		for i in 0 ..< shader.punctual_count {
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

		all_samples: [2]Quad_Samples
		quads: [2]Shading_Quad
		for &quad, i in quads {
			pixels: [4]Pbr_Sample
			corner := vmath.Vec2{unit(r), unit(r)}
			for lane in 0 ..< 4 {
				position := direction(r)
				vertex := color(r)
				pixels[lane] = {
					uv       = corner + {f32(lane & 1), f32(lane >> 1)} * unit(r) * 0.3,
					uv1      = {unit(r), unit(r)},
					normal   = direction(r),
					position = position,
					light    = {position.x * 1.1, position.y, position.z * 0.5 + 0.5, 1},
					tangent  = {
						unit(r) - 0.5,
						unit(r) - 0.5,
						unit(r) - 0.5,
						-1 if unit(r) < 0.5 else 1,
					},
					color    = {vertex.x, vertex.y, vertex.z, 1},
				}
				// Grazing and head-on cases.
				if draw % 7 == 0 {
					pixels[lane].normal = shader.sun_direction
					pixels[lane].position = shader.eye_position - shader.sun_direction
				}
				if draw % 5 == 0 && lane == 0 && shader.punctual_count > 0 {
					pixels[lane].position = shader.punctual[0].position
				}
			}
			lanes: [QUAD_SAMPLE_COUNT][4]f32
			for pixel, lane in transmute([4][QUAD_SAMPLE_COUNT]f32)pixels {
				for value, attribute in pixel {
					lanes[attribute][lane] = value
				}
			}
			all_samples[i] = transmute(Quad_Samples)lanes
			quad = {
				samples     = &all_samples[i],
				derivatives = {
					texture.quad_derivatives(all_samples[i].uv),
					texture.quad_derivatives(all_samples[i].uv1),
				},
				visible     = 15 if unit(r) < 0.3 else u32(unit(r) * 16),
				x           = 2 * i,
			}
		}
		count := 1 if unit(r) < 0.3 else 2
		base := pbr_draw_material(&shader)

		before: [8]u32
		hdr_before: [8][3]f32
		for &pixel in before {
			pixel = 0xFF000000 | u32(unit(r) * (1 << 24))
		}
		for &pixel in hdr_before {
			pixel = {unit(r), unit(r), unit(r)}
		}
		for use_hdr in ([]bool{false, true}) {
			color, hdr := [2][8]u32{before, before}, [2][8][3]f32{hdr_before, hdr_before}
			planes := [2][][3]f32{hdr[0][:], hdr[1][:]} if use_hdr else {}
			store_pbr_quads(color[0][:], planes[0], 4, &shader, &base, quads[:count])
			for &quad in quads[:count] {
				store_pbr_quad_scalar(color[1][:], planes[1], 4, &shader, &base, &quad)
			}
			if color[0] != color[1] || !slice.equal(hdr[0][:], hdr[1][:]) {
				differing += 1
			}
			if color[1] != before || hdr[1] != hdr_before {
				changed += 1
			}
			shade_hash = xxhash.XXH3_64_with_seed(slice.to_bytes(color[0][:]), shade_hash)
			shade_hash = xxhash.XXH3_64_with_seed(slice.to_bytes(hdr[0][:]), shade_hash)
		}
	}
	testing.expect_value(t, differing, 0)
	testing.expect(t, changed > 6000, "most draws store something")
	fmt.printfln("SHADE %016x", shade_hash)
}
