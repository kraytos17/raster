package shade

import cm "core:math"
import "core:math/rand"
import "core:simd"
import "core:slice"
import "core:testing"
import colors "src:color"
import "src:pbr"
import "src:shadow"
import "src:texture"
import "src:vmath"

@(private = "file")
Pixel :: struct {
	color: u32,
	hdr:   [3]f32,
}

// One lane of a diffuse quad drawn over `under`, a pixel at a time.
@(private = "file")
reference_pixel :: proc(
	shader: ^Shader,
	sample: ^Pbr_Sample,
	u, v, lod: f32,
	under: Pixel,
) -> Pixel {
	material := &shader.material
	texel := texture.sample_trilinear(shader.textures[.Base_Color], u, v, lod)
	normal := vmath.normalize(sample.normal)
	visibility: f32
	if soft, ok := shader.shadow.(^shadow.Soft); ok {
		visibility = shadow.soft_visibility(
			soft,
			sample.light,
			normal,
			shader.sun_direction,
		)
	} else if shadow_lit(shader, sample.light, sample.normal) {
		visibility = 1
	}
	sun := max(vmath.dot(normal, shader.sun_direction), 0) * (shader.sun_scale * visibility)
	gain := shader.ambient + sun
	shaded, stored, before: [3]f32
	for shift, c in ([3]u32{16, 8, 0}) {
		shaded[c] = f32((texel >> shift) & 0xFF) / 255 * gain * sample.color[c]
		stored[c] = cm.floor(clamp(shaded[c], 0, 1) * 255 + 0.5)
		before[c] = f32((under.color >> shift) & 0xFF)
	}
	alpha := f32(texel >> 24) / 255 * material.alpha
	switch material.alpha_mode {
	case .Opaque:
	case .Mask:
		if alpha < material.alpha_cutoff {
			return under
		}
	case .Blend:
		shaded = shaded * alpha + under.hdr * (1 - alpha)
		stored = stored * alpha + before * (1 - alpha)
	}
	return {colors.pack({stored.b, stored.g, stored.r, 255}), shaded}
}

// Random draws of one or two quads store exactly what the pixels would alone.
@(test)
test_store_diffuse_quads_matches_one_pixel_at_a_time :: proc(t: ^testing.T) {
	state := rand.create(11)
	context.random_generator = rand.default_random_generator(&state)
	unit :: proc() -> f32 {
		pick := rand.float32()
		return 0 if pick < 0.1 else 1 if pick > 0.9 else rand.float32()
	}
	texels: [16 * 16]u32
	for &texel in texels {
		texel = rand.uint32()
	}
	textures: [2]texture.Texture
	for &tex, i in textures {
		err: texture.Error
		tex, err = texture.init(16, 16, texels[:], .Tiled_4x4, texture.Color_Space(i))
		testing.expect_value(t, err, texture.Error.None)
	}
	defer for &tex in textures {
		texture.destroy(&tex)
	}
	hard := shadow.init()
	defer shadow.destroy(&hard)
	soft := shadow.Soft {
		depth = make([]f32, shadow.SOFT_SIZE * shadow.SOFT_SIZE),
		view  = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 0.5, 0}, {0, 0, 0.5, 1}},
		texel = 2.0 / shadow.SOFT_SIZE,
	}
	defer delete(soft.depth)
	for depths in ([][]f32{hard.depth, soft.depth}) {
		for &depth in depths {
			depth = rand.float32()
		}
	}

	differing, changed := 0, 0
	for _ in 0 ..< 4000 {
		material := pbr.material_default()
		material.texcoords[.Base_Color] = rand.int_max(2)
		if rand.float32() < 0.3 {
			material.transforms[.Base_Color] = {{unit(), unit()}, unit(), {unit() + 0.5, 1}}
		}
		material.alpha, material.alpha_cutoff = unit(), rand.float32()
		material.alpha_mode = rand.choice_enum(pbr.Alpha_Mode)
		shader := Shader {
			textures = #partial{.Base_Color = &textures[rand.int_max(2)]},
			sun_direction = vmath.normalize({unit() - 0.5, unit() - 0.5, 1}),
			ambient = unit(),
			sun_scale = unit(),
			shadow_bias = shadow.BIAS,
			shadow_slope = shadow.SLOPE,
			material = material,
		}
		if rand.float32() < 0.8 {
			shader.shadow = &hard
		}
		if rand.float32() < 0.4 {
			shader.shadow = &soft
		}

		all_samples: [2]Quad_Samples
		pixels: [2][4]Pbr_Sample
		quads: [2]Shading_Quad
		for &quad, i in quads {
			lanes: [QUAD_SAMPLE_COUNT][4]f32
			for &attribute in lanes {
				for &value in attribute {
					value = unit() * 2 - 1
				}
			}
			samples := transmute(Quad_Samples)lanes
			// Points beside the shadow map, behind the light and nowhere.
			w := [4]f32{1, 1, 1, 1}
			if rand.float32() < 0.2 {
				w = {0.7, 0, -1, cm.nan_f32()}
			}
			samples.light.w = simd.from_array(w)
			if rand.float32() < 0.2 {
				samples.normal = {}
			}
			all_samples[i] = samples
			pixels[i] = unload_samples(&all_samples[i])
			quad = {
				samples     = &all_samples[i],
				derivatives = {
					texture.quad_derivatives(samples.uv),
					texture.quad_derivatives(samples.uv1),
				},
				visible     = 15 if rand.float32() < 0.4 else u32(rand.int_max(16)),
				x           = 2 * i,
			}
		}
		count := 1 + rand.int_max(2)

		color: [8]u32
		hdr: [8][3]f32
		for &pixel in color {
			pixel = 0xFF000000 | rand.uint32()
		}
		for &pixel in hdr {
			pixel = {rand.float32(), rand.float32(), rand.float32()}
		}
		want_color, want_hdr := color, hdr
		for quad, i in quads[:count] {
			uv := quad.samples.uv1 if material.texcoords[.Base_Color] == 1 else quad.samples.uv
			u, v := simd.to_array(uv.x), simd.to_array(uv.y)
			apply_uv_transform(&u, &v, material.transforms[.Base_Color])
			set := 1 if material.texcoords[.Base_Color] == 1 else 0
			derivatives := transform_derivatives(
				quad.derivatives[set],
				material.transforms[.Base_Color],
			)
			lod := texture.mip_lod(derivatives, 16, 16)
			for &sample, lane in pixels[i] {
				if quad.visible & (1 << uint(lane)) == 0 {
					continue
				}
				at := (lane >> 1) * 4 + quad.x + lane & 1
				under := &want_hdr[at]
				pixel := reference_pixel(
					&shader,
					&sample,
					u[lane],
					v[lane],
					lod,
					{want_color[at], under^},
				)
				want_color[at], under^ = pixel.color, pixel.hdr
			}
		}
		before := color
		untouched: [8]u32
		store_diffuse_quads(color[:], nil, 4, &shader, quads[:count])
		store_diffuse_quads(untouched[:], hdr[:], 4, &shader, quads[:count])
		if color != want_color || !slice.equal(hdr[:], want_hdr[:]) || untouched != {} {
			differing += 1
		}
		changed += 1 if color != before else 0
	}
	testing.expect_value(t, differing, 0)
	testing.expect(t, changed > 2000, "most draws store something")
}
