package shade

// Setup for fuzzing the SIMD store against its scalar reference: the scene is
// drawn from the input bytes instead of from a fixed seed.

import "core:slice"
import environments "src:environment"
import "src:openness"
import "src:pbr"
import "src:shadow"
import "src:texture"
import "src:vmath"

@(private = "file")
Fuzz_Random :: struct {
	data: []byte,
	pos:  int,
}

@(private = "file")
fr_unit :: proc(r: ^Fuzz_Random) -> f32 {
	value: u32
	for i in 0 ..< 3 {
		b: byte
		if len(r.data) > 0 {
			b = r.data[r.pos % len(r.data)]
		}

		r.pos += 1
		value |= u32(b) << uint(8 * i)
	}
	return f32(value) / (1 << 24)
}

@(private = "file")
fr_factor :: proc(r: ^Fuzz_Random) -> f32 {
	pick := fr_unit(r)
	if pick < 0.1 {
		return 0
	}
	if pick < 0.2 {
		return 1
	}
	return fr_unit(r)
}

@(private = "file")
fr_direction :: proc(r: ^Fuzz_Random) -> vmath.Vec3 {
	if fr_unit(r) < 0.05 {
		return {}
	}
	return {fr_unit(r) * 2 - 1, fr_unit(r) * 2 - 1, fr_unit(r) * 2 - 1}
}

@(private = "file")
fr_color :: proc(r: ^Fuzz_Random) -> vmath.Vec3 {
	return {fr_factor(r), fr_factor(r), fr_factor(r)}
}

@(private = "file")
fr_fill :: proc(r: ^Fuzz_Random, texels: []u32) {
	for &pixel in texels {
		pixel = u32(fr_unit(r) * 65536) << 16 | u32(fr_unit(r) * 65536)
	}
}

// Kept between inputs: allocating fresh textures and letting ASan poison them
// costs more than the shading under test.
@(private = "file")
fr_cached: [8]texture.Texture

@(private = "file")
fr_noise :: proc(r: ^Fuzz_Random, size: int, space: texture.Color_Space) -> texture.Texture {
	for cached in fr_cached {
		if len(cached.levels) > 0 &&
		   cached.levels[0].width == size &&
		   cached.color_space == space {
			tex := cached
			for &level in tex.levels {
				fr_fill(r, level.texels)
			}
			return tex
		}
	}

	pixels := make([]u32, size * size)
	defer delete(pixels)

	fr_fill(r, pixels)
	tex, _ := texture.init(size, size, pixels, .Tiled_4x4, space)
	for &cached in fr_cached {
		if len(cached.levels) == 0 {
			cached = tex
			break
		}
	}
	return tex
}

@(private = "file")
fr_transform :: proc(r: ^Fuzz_Random) -> pbr.Uv_Transform {
	if fr_unit(r) < 0.7 {
		return {}
	}
	return {
		offset = {fr_unit(r), fr_unit(r)},
		rotation = fr_unit(r) * 3,
		scale = {fr_unit(r) + 0.5, 1},
	}
}

fuzz_store_pbr :: proc(data: []byte) -> (equal: bool) {
	fr: Fuzz_Random
	fr.data = data
	r := &fr
	// Two sizes, a single texel and an anisotropic texture per colour space.
	colors, bytes: [4]texture.Texture
	for size, i in ([4]int{16, 8, 1, 16}) {
		colors[i], bytes[i] = fr_noise(r, size, .Srgb), fr_noise(r, size, .Encoded_Bytes)
	}

	colors[3].anisotropy, bytes[3].anisotropy = 4, 4
	environment: environments.Ibl
	@(static) cached_irradiance, cached_specular: environments.Map
	if len(cached_irradiance.texels) == 0 {
		cached_irradiance, _ = environments.init(&bytes[1])
		cached_specular, _ = environments.init(&bytes[0])
	} else {
		for &texel in cached_irradiance.texels {
			texel = {fr_unit(r), fr_unit(r), fr_unit(r), 0}
		}
		for &texel in cached_specular.texels {
			texel = {fr_unit(r), fr_unit(r), fr_unit(r), 0}
		}
	}

	environment.irradiance = cached_irradiance
	environment.specular = cached_specular
	volume := openness.Volume {
		cells  = make([][4]f32, 4 * 5 * 6),
		size   = {4, 5, 6},
		origin = {-1, -1, -1},
		cell   = 0.4,
	}

	defer openness.destroy(&volume)
	for &cell in volume.cells {
		cell = {fr_unit(r), fr_unit(r) - 0.5, fr_unit(r) - 0.5, fr_unit(r) - 0.5}
	}
	soft := shadow.Soft {
		view  = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 0.5, 0}, {0, 0, 0.5, 1}},
		texel = 2.0 / shadow.SOFT_SIZE,
	}

	// Kept between inputs: allocating and poisoning them is most of the cost.
	@(static) soft_depth: []f32
	@(static) hard: shadow.Map
	if soft_depth == nil {
		soft_depth = make([]f32, shadow.SOFT_SIZE * shadow.SOFT_SIZE)
		hard = shadow.init()
	}
	soft.depth = soft_depth
	// One random run repeated: drawing every texel of both maps would be most
	// of the time spent on an input.
	tile: [1031]f32
	for &depth in tile {
		depth = fr_unit(r)
	}
	for depth in ([2][]f32{soft.depth, hard.depth}) {
		for start := 0; start < len(depth); start += len(tile) {
			copy(depth[start:], tile[:])
		}
	}

	fr_pick :: proc(r: ^Fuzz_Random, set: ^[4]texture.Texture, chance: f32) -> ^texture.Texture {
		return &set[int(fr_unit(r) * 4)] if fr_unit(r) < chance else nil
	}

	differing := 0
	// Few draws for each input: the fuzzer gets its variety from many inputs.
	for draw in 0 ..< 8 {
		shader := Shader {
			eye_position = fr_direction(r) * 3,
			sun_direction = vmath.normalize(fr_direction(r)),
			sun_radiance = fr_color(r) * 3,
			sun_gloss = 0 if fr_unit(r) < 0.3 else 1,
			ambient = fr_unit(r),
			shadow_bias = shadow.BIAS,
			shadow_slope = shadow.SLOPE,
			shading = .Pbr,
			textures = #partial{
				.Base_Color = fr_pick(r, &colors, 1),
				.Metallic_Roughness = fr_pick(r, &bytes, 0.5),
				.Normal = fr_pick(r, &bytes, 0.5),
				.Emissive = fr_pick(r, &colors, 0.3),
				.Occlusion = fr_pick(r, &bytes, 0.3),
				.Specular = fr_pick(r, &bytes, 0.2),
				.Specular_Color = fr_pick(r, &colors, 0.2),
				.Retroreflection = fr_pick(r, &bytes, 0.4),
				.Clearcoat = fr_pick(r, &bytes, 0.4),
				.Clearcoat_Roughness = fr_pick(r, &bytes, 0.4),
				.Sheen_Color = fr_pick(r, &colors, 0.4),
				.Sheen_Roughness = fr_pick(r, &bytes, 0.4),
				.Anisotropy = fr_pick(r, &bytes, 0.4),
				.Iridescence = fr_pick(r, &bytes, 0.4),
				.Iridescence_Thickness = fr_pick(r, &bytes, 0.4),
				.Transmission = fr_pick(r, &bytes, 0.4),
				.Thickness = fr_pick(r, &bytes, 0.4),
			},
			background = fr_pick(r, &bytes, 0.8),
			environment = &environment if fr_unit(r) < 0.8 else nil,
			openness = &volume if fr_unit(r) < 0.5 else nil,
		}
		for &column in shader.model_view_projection {
			for &element in column {
				element = fr_unit(r) * 2 - 1
			}
		}
		if fr_unit(r) < 0.7 {
			shader.shadow = &hard
		}
		if fr_unit(r) < 0.5 {
			shader.shadow = &soft
		}

		material := pbr.material_default()
		material.base_color = fr_color(r) * 1.5
		material.metallic = fr_factor(r)
		material.perceptual_roughness = fr_factor(r)
		material.emissive = fr_color(r)
		material.occlusion_strength = fr_factor(r)
		material.specular_factor = fr_factor(r)
		// Above 1 too, up to where the reflectance stops.
		material.specular_color_factor = fr_color(r) * (30 if fr_unit(r) < 0.2 else 1)
		material.retroreflection = fr_factor(r) if fr_unit(r) < 0.5 else 0
		material.env_specular_scale = fr_factor(r)
		material.ior = 1.5 if fr_unit(r) < 0.5 else 0
		material.alpha = fr_factor(r)
		material.alpha_cutoff = fr_unit(r)
		material.alpha_mode = pbr.Alpha_Mode(int(fr_unit(r) * 3))
		if fr_unit(r) < 0.4 {
			material.clearcoat = fr_factor(r)
			material.clearcoat_roughness = fr_factor(r)
		}
		if fr_unit(r) < 0.4 {
			material.sheen_color_factor = fr_color(r)
			material.sheen_roughness_factor = fr_factor(r)
		}

		material.unlit = fr_unit(r) < 0.05
		if fr_unit(r) < 0.4 {
			material.anisotropy = fr_factor(r)
			material.anisotropy_rotation = fr_unit(r) * 6
		}
		if fr_unit(r) < 0.4 {
			// Films so thick that no colour is left, too.
			material.iridescence = fr_factor(r)
			material.iridescence_ior = 0 if fr_unit(r) < 0.2 else 1 + fr_unit(r)
			material.iridescence_thickness_minimum = fr_factor(r) * 300
			material.iridescence_thickness_maximum =
				fr_factor(r) * (900 if fr_unit(r) < 0.8 else 9000)
		}
		if fr_unit(r) < 0.4 {
			material.transmission = fr_factor(r)
			material.thickness = fr_factor(r)
			material.attenuation_color = fr_color(r)
			material.attenuation_distance = fr_factor(r)
		}
		texcoords := [?]^int {
			&material.texcoords[.Base_Color],
			&material.texcoords[.Metallic_Roughness],
			&material.texcoords[.Normal],
			&material.texcoords[.Emissive],
			&material.texcoords[.Occlusion],
			&material.texcoords[.Specular],
			&material.texcoords[.Specular_Color],
			&material.texcoords[.Retroreflection],
			&material.texcoords[.Clearcoat],
			&material.texcoords[.Clearcoat_Roughness],
			&material.texcoords[.Sheen_Color],
			&material.texcoords[.Sheen_Roughness],
			&material.texcoords[.Anisotropy],
			&material.texcoords[.Iridescence],
			&material.texcoords[.Iridescence_Thickness],
			&material.texcoords[.Transmission],
			&material.texcoords[.Thickness],
		}
		for texcoord in texcoords {
			texcoord^ = int(fr_unit(r) * 2)
		}
		transforms := [?]^pbr.Uv_Transform {
			&material.transforms[.Base_Color],
			&material.transforms[.Metallic_Roughness],
			&material.transforms[.Normal],
			&material.transforms[.Emissive],
			&material.transforms[.Occlusion],
			&material.transforms[.Specular],
			&material.transforms[.Specular_Color],
			&material.transforms[.Retroreflection],
			&material.transforms[.Clearcoat],
			&material.transforms[.Clearcoat_Roughness],
			&material.transforms[.Sheen_Color],
			&material.transforms[.Sheen_Roughness],
			&material.transforms[.Anisotropy],
			&material.transforms[.Iridescence],
			&material.transforms[.Iridescence_Thickness],
			&material.transforms[.Transmission],
			&material.transforms[.Thickness],
		}
		for slot in transforms {
			slot^ = fr_transform(r)
		}
		// One image for both maps, read alike or not.
		if fr_unit(r) < 0.3 {
			shader.textures[.Occlusion] = shader.textures[.Metallic_Roughness]
			if fr_unit(r) < 0.7 {
				material.texcoords[.Occlusion] = material.texcoords[.Metallic_Roughness]
				material.transforms[.Occlusion] = material.transforms[.Metallic_Roughness]
			}
		}

		shader.material = material
		// Random kinds; the first light may sit exactly on a sample below.
		n_lights := int(fr_unit(r) * 3)
		for _ in 0 ..< n_lights {
			outer := fr_unit(r)
			append(
				&shader.punctual,
				Punctual_Light {
					kind = pbr.Light_Kind(int(fr_unit(r) * 3)),
					position = fr_direction(r) * 2,
					direction = vmath.normalize(fr_direction(r)),
					radiance = fr_color(r) * 4,
					range = 0 if fr_unit(r) < 0.25 else fr_unit(r) * 5,
					inner_cosine = outer if fr_unit(r) < 0.25 else outer + (1 - outer) * fr_unit(r),
					outer_cosine = outer,
				},
			)
		}

		all_samples: [2]Quad_Samples
		quads: [2]Shading_Quad
		for &quad, i in quads {
			pixels: [4]Pbr_Sample
			corner := vmath.Vec2{fr_unit(r), fr_unit(r)}
			for lane in 0 ..< 4 {
				position := fr_direction(r)
				vertex := fr_color(r)
				pixels[lane] = {
					uv       = corner + {f32(lane & 1), f32(lane >> 1)} * fr_unit(r) * 0.3,
					uv1      = {fr_unit(r), fr_unit(r)},
					normal   = fr_direction(r),
					position = position,
					light    = {position.x * 1.1, position.y, position.z * 0.5 + 0.5, 1},
					tangent  = {
						fr_unit(r) - 0.5,
						fr_unit(r) - 0.5,
						fr_unit(r) - 0.5,
						-1 if fr_unit(r) < 0.5 else 1,
					},
					color    = {vertex.x, vertex.y, vertex.z, 1},
				}
				// Grazing and head-on cases.
				if draw % 7 == 0 {
					pixels[lane].normal = shader.sun_direction
					pixels[lane].position = shader.eye_position - shader.sun_direction
				}
				if draw % 5 == 0 && lane == 0 && len(shader.punctual) > 0 {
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
				visible     = 15 if fr_unit(r) < 0.3 else u32(fr_unit(r) * 16),
				x           = 2 * i,
			}
		}

		count := 1 if fr_unit(r) < 0.3 else 2
		base := pbr_draw_material(&shader)
		before: [8]u32
		hdr_before: [8][3]f32
		for &pixel in before {
			pixel = 0xFF000000 | u32(fr_unit(r) * (1 << 24))
		}
		for &pixel in hdr_before {
			pixel = {fr_unit(r), fr_unit(r), fr_unit(r)}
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
		}
	}
	return differing == 0
}
