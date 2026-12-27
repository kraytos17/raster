package texture

import "core:math"
import "core:simd"
import "core:testing"

@(private = "file")
noise_texture :: proc(t: ^testing.T, size: int, seed: u32) -> Texture {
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
			for tex in ([]^Texture{&first, &second, &smaller, &clamped, &first}) {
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
	for tex in ([]^Texture{&large, &small, &large, &large}) {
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

// Textures that differ in one property only must not take each other's lookup.
@(test)
test_footprint_cache_tells_every_shape_apart :: proc(t: ^testing.T) {
	pixels: [32 * 32]u32
	state := u32(7)
	for &pixel in pixels {
		state = state * 1664525 + 1013904223
		pixel = state
	}
	make_texture :: proc(
		t: ^testing.T,
		width, height: int,
		pixels: []u32,
		layout: Layout,
	) -> Texture {
		tex, err := init(width, height, pixels[:width * height], layout, .Srgb)
		testing.expect_value(t, err, Error.None)
		tex.mag_filter, tex.min_filter = .Linear, .Linear_Mipmap_Linear
		return tex
	}
	textures: [10]Texture
	for &tex, i in textures {
		width, height := 8 if i == 1 else 32, 16 if i == 2 else 32
		tex = make_texture(t, width, height, pixels[:], .Row_Major if i == 3 else .Tiled_4x4)
	}
	defer for &tex in textures {
		destroy(&tex)
	}
	textures[4].wrap_s = .Clamp_To_Edge
	textures[5].wrap_t = .Mirrored_Repeat
	textures[6].min_filter = .Linear_Mipmap_Nearest
	textures[7].min_filter = .Nearest_Mipmap_Linear
	textures[8].mag_filter = .Nearest
	textures[9].min_filter = .Nearest

	cache: Footprint_Cache
	coordinates := [3][4]f32 {
		{0.01, 0.99, -0.3, 1.7},
		{0.4, 0.45, 0.4, 0.45},
		{0.4, 0.45, 0.6, 0.65},
	}
	for lod in ([]f32{0, 0.4, 1.7}) {
		for &tex in textures {
			// One coordinate changes at a time.
			for pick in ([][2]int{{0, 0}, {1, 0}, {1, 1}, {2, 1}, {2, 2}, {0, 2}}) {
				u, v := coordinates[pick.x], coordinates[pick.y]
				for other in ([]^Texture{&textures[0], &tex}) {
					testing.expect_value(
						t,
						sample_trilinear_rgb_quad4_lod(other, u, v, lod, &cache),
						sample_trilinear_rgb_quad4_lod(other, u, v, lod),
					)
					testing.expect_value(
						t,
						sample_trilinear_quad4_lod(other, u, v, lod, &cache),
						sample_trilinear_quad4_lod(other, u, v, lod),
					)
				}
			}
		}
	}
}

@(test)
test_quad_lookup_divides_every_byte_by_255_exactly :: proc(t: ^testing.T) {
	pixels: [256]u32
	for &pixel, i in pixels {
		pixel = u32(i) * 0x01010101
	}
	tex, err := init(16, 16, pixels[:], .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)
	for byte in 0 ..< 256 {
		// At the centre of a texel only that texel counts.
		u, v := (f32(byte % 16) + 0.5) / 16, (f32(byte / 16) + 0.5) / 16
		for color in sample_trilinear_rgb_quad4_lod(&tex, u, v, 0) {
			testing.expect_value(t, color, f32(byte) / 255)
		}
	}
}

// Slots with different UV transforms give one cache different derivatives.
@(test)
test_footprint_cache_keeps_the_lod_of_each_derivative :: proc(t: ^testing.T) {
	tex := noise_texture(t, 32, 1)
	defer destroy(&tex)
	u, v := [4]f32{0.1, 0.2, 0.1, 0.2}, [4]f32{0.4, 0.4, 0.55, 0.55}
	fine := Quad_Derivatives {
		duv_dx = {0.01, 0},
		duv_dy = {0, 0.01},
	}
	coarse := Quad_Derivatives {
		duv_dx = {0.5, 0},
		duv_dy = {0, 0.5},
	}
	cache: Footprint_Cache
	for derivatives in ([]Quad_Derivatives{fine, coarse, fine}) {
		testing.expect_value(
			t,
			sample_trilinear_rgb_quad4(&tex, u, v, derivatives, &cache),
			sample_trilinear_rgb_quad4(&tex, u, v, derivatives),
		)
	}
}

@(test)
test_log2_lanes_match_the_scalar_logarithm :: proc(t: ^testing.T) {
	differing := 0
	check :: proc(x: simd.f32x4, differing: ^int) {
		got, values := simd.to_array(log2_lanes(x)), simd.to_array(x)
		for value, lane in values {
			differing^ += int(got[lane] != math.log2(value))
		}
	}
	// Coarsely over all of 1 to 2^32, then every value around the powers of two and
	// where the reduction changes sides.
	for bits := u32(0x3F800000); bits < 0x4F800000; bits += 4 * 997 {
		check(transmute(simd.f32x4)(simd.u32x4(bits) + simd.u32x4{0, 997, 1994, 2991}), &differing)
	}
	for exponent in u32(0) ..< 32 {
		for middle in ([]u32{0x3F800200, 0x3FB504F3}) {
			for offset in u32(0) ..< 256 {
				first := middle + exponent << 23 - 512 + 4 * offset
				lanes := simd.u32x4(first) + simd.u32x4{0, 1, 2, 3}
				check(transmute(simd.f32x4)lanes, &differing)
			}
		}
	}
	testing.expect_value(t, differing, 0)
}
