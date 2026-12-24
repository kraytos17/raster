package texture

import "core:testing"

@(private = "file")
noise_texture :: proc(t: ^testing.T, size: int, seed: u32) -> Texture2D {
	pixels := make([]u32, size * size)
	defer delete(pixels)
	state := seed
	for &pixel in pixels {
		state = state * 1664525 + 1013904223
		pixel = state
	}
	tex, err := init(size, size, pixels, .Tiled_4x4, .Srgb)
	testing.expect_value(t, err, Error.None)
	return tex
}

// A cache shared between textures must not change any sample, across equal
// sizes, a different size in between, new coordinates and another wrap mode.
@(test)
test_footprint_cache_does_not_change_samples :: proc(t: ^testing.T) {
	first := noise_texture(t, 32, 1)
	second := noise_texture(t, 32, 2)
	smaller := noise_texture(t, 16, 3)
	defer destroy(&first)
	defer destroy(&second)
	defer destroy(&smaller)
	clamped := noise_texture(t, 32, 4)
	defer destroy(&clamped)
	clamped.wrap_s, clamped.wrap_t = .Clamp_To_Edge, .Clamp_To_Edge

	cache: Footprint_Cache
	coordinates := [2][4]f32{{0.01, 0.99, -0.3, 1.7}, {0.5, 0.52, 0.5, 0.52}}
	for u in coordinates {
		for lod in ([]f32{0, 1.5, 3}) {
			for tex in ([]^Texture2D{&first, &second, &smaller, &clamped, &first}) {
				shared := sample_trilinear_rgb_quad4_lod(tex, u, u, lod, &cache)
				testing.expect_value(t, shared, sample_trilinear_rgb_quad4_lod(tex, u, u, lod))
				packed := sample_trilinear_quad4_lod(tex, u, u, lod, &cache)
				testing.expect_value(t, packed, sample_trilinear_quad4_lod(tex, u, u, lod))
			}
		}
	}
}

// The mip level is shared through the cache too; it must follow the size.
@(test)
test_footprint_cache_keeps_the_lod_of_each_size :: proc(t: ^testing.T) {
	large := noise_texture(t, 32, 1)
	small := noise_texture(t, 16, 2)
	defer destroy(&large)
	defer destroy(&small)
	u, v := [4]f32{0.1, 0.2, 0.1, 0.2}, [4]f32{0.4, 0.4, 0.55, 0.55}
	derivatives := Quad_Derivatives {
		duv_dx = {0.1, 0},
		duv_dy = {0, 0.15},
	}
	cache: Footprint_Cache
	for tex in ([]^Texture2D{&large, &small, &large, &large}) {
		testing.expect_value(
			t,
			sample_trilinear_rgb_quad4(tex, u, v, derivatives, &cache),
			sample_trilinear_rgb_quad4(tex, u, v, derivatives),
		)
		testing.expect_value(
			t,
			sample_trilinear_quad4(tex, u, v, derivatives, &cache),
			sample_trilinear_quad4(tex, u, v, derivatives),
		)
	}
}

@(test)
test_single_texel_texture_is_its_colour_everywhere :: proc(t: ^testing.T) {
	for space in ([2]Color_Space{.Srgb, .Encoded_Bytes}) {
		for pixel in ([]u32{0xFFFFFFFF, 0x80336699}) {
			tex, err := init(1, 1, []u32{pixel}, .Tiled_4x4, space)
			testing.expect_value(t, err, Error.None)
			defer destroy(&tex)
			want := sample_trilinear_rgb(&tex, 0.5, 0.5, 0)
			got := sample_trilinear_rgb_quad4(&tex, {0, 0.3, -2.7, 9}, {0.5, 1, 0.2, -4}, {})
			for color in got {
				testing.expect_value(t, color, want)
			}
		}
	}
}
