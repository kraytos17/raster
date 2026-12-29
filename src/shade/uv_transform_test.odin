package shade

import "core:testing"
import "src:pbr"
import "src:texture"
import "src:vmath"

@(private = "file")
SCALE :: 16

// One quad whose coordinates are divided by `shrink`, shaded every way a
// material texture is sampled.
@(private = "file")
shade_scaled :: proc(
	tex: ^texture.Texture,
	shrink: f32,
	transform: pbr.Uv_Transform,
	alpha_mode: pbr.Alpha_Mode,
	set := 0,
) -> (
	colors: [3][8]u32,
) {
	pixels: [4]Pbr_Sample
	for &pixel, lane in pixels {
		uv := vmath.Vec2{0.25 + 0.125 * f32(lane & 1), 0.5 + f32(lane >> 1) / 32} / shrink
		pixel = {
			uv     = uv if set == 0 else {0.5, 0.5},
			uv1    = uv if set == 1 else {},
			normal = {0, 0, 1},
			light  = {0, 0, 0.5, 1},
			color  = {1, 1, 1, 1},
		}
	}
	lanes: [QUAD_SAMPLE_COUNT][4]f32
	for pixel, lane in transmute([4][QUAD_SAMPLE_COUNT]f32)pixels {
		for value, attribute in pixel {
			lanes[attribute][lane] = value
		}
	}
	samples := transmute(Quad_Samples)lanes
	quads := []Shading_Quad {
		{
			samples = &samples,
			derivatives = {
				texture.quad_derivatives(samples.uv),
				texture.quad_derivatives(samples.uv1),
			},
			visible = 15,
		},
	}
	material := pbr.material_default()
	material.transforms[.Base_Color] = transform
	material.texcoords[.Base_Color] = set
	material.alpha_mode = alpha_mode
	shader := Shader {
		textures = #partial{.Base_Color = tex},
		material = material,
		shading = .Pbr,
		eye_position = {0, 0, 3},
		sun_direction = {0, 0, 1},
		sun_radiance = {1, 1, 1},
		sun_gloss = 1,
		ambient = 1,
	}
	base := pbr_draw_material(&shader)
	store_diffuse_quads(colors[0][:], nil, 4, &shader, quads)
	store_pbr_quads(colors[1][:], nil, 4, &shader, &base, quads)
	store_pbr_quad_scalar(colors[2][:], nil, 4, &shader, &base, &quads[0])
	return
}

// Coordinates on the second set must pick mip levels and anisotropic taps from
// their own derivatives, not the first set's.
@(test)
test_second_uv_set_samples_like_the_first :: proc(t: ^testing.T) {
	texels: [64 * 64]u32
	state := u32(7)
	for &texel in texels {
		state = state * 1664525 + 1013904223
		texel = state
	}
	tex, err := texture.init(64, 64, texels[:], .Tiled_4x4, .Srgb)
	testing.expect_value(t, err, texture.Error.None)
	defer texture.destroy(&tex)
	for anisotropy in ([2]f32{1, 8}) {
		tex.anisotropy = anisotropy
		for mode in ([2]pbr.Alpha_Mode{.Opaque, .Blend}) {
			testing.expect_value(
				t,
				shade_scaled(&tex, 1, {}, mode, 1),
				shade_scaled(&tex, 1, {}, mode, 0),
			)
		}
	}
}

// A KHR_texture_transform scale must pick the mip levels and anisotropic taps
// that the same coordinates would pick without it.
@(test)
test_uv_scale_samples_like_scaled_uvs :: proc(t: ^testing.T) {
	texels: [64 * 64]u32
	state := u32(7)
	for &texel in texels {
		state = state * 1664525 + 1013904223
		texel = state
	}
	for space in ([2]texture.Color_Space{.Srgb, .Encoded_Bytes}) {
		tex, err := texture.init(64, 64, texels[:], .Tiled_4x4, space)
		testing.expect_value(t, err, texture.Error.None)
		defer texture.destroy(&tex)
		for anisotropy in ([2]f32{1, 8}) {
			tex.anisotropy = anisotropy
			for mode in ([2]pbr.Alpha_Mode{.Opaque, .Blend}) {
				scale := pbr.Uv_Transform {
					scale = {SCALE, SCALE},
				}
				testing.expect_value(
					t,
					shade_scaled(&tex, SCALE, scale, mode),
					shade_scaled(&tex, 1, {}, mode),
				)
			}
		}
	}
}
