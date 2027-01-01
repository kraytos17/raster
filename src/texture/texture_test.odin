package texture

import "core:math"
import "core:testing"
import "src:color"
import "src:vmath"

@(private = "file")
SAMPLE_U :: [4]f32{-0.3, 0.4, 1.2, 2.6}

@(private = "file")
SAMPLE_V :: [4]f32{-0.2, 0.5, 1.3, 0.9}

// A 4x4 ramp: every texel differs from its neighbours.
@(private = "file")
ramp_texture :: proc(t: ^testing.T, space: Color_Space) -> Texture {
	pixels: [16]u32
	for &pixel, i in pixels {
		pixel = 0xFF000000 | u32(i) * 0x00101113
	}
	tex, err := init(4, 4, pixels[:], .Tiled_4x4, space)
	testing.expect_value(t, err, Error.None)
	return tex
}

@(test)
test_layouts_give_every_texel_its_own_slot_in_the_span :: proc(t: ^testing.T) {
	// 7x5 pads Morton to 8x8 and tiles to 2x2 blocks; 1x1 and 1x9 are the edges.
	for size in ([][2]int{{8, 8}, {7, 5}, {1, 1}, {1, 9}}) {
		for layout in Layout {
			span := layout_span(layout, size.x, size.y)
			testing.expectf(t, span >= size.x * size.y, "%v %v span %d", layout, size, span)
			seen := make([]bool, span)
			defer delete(seen)
			for y in 0 ..< size.y {
				for x in 0 ..< size.x {
					index := layout_index(layout, size.x, size.y, y, x)
					ok := index >= 0 && index < span && !seen[index]
					testing.expectf(t, ok, "%v %v (%d, %d) index %d", layout, size, x, y, index)
					if ok {
						seen[index] = true
					}
				}
			}
		}
	}
}

@(test)
test_mip_lod_follows_the_longer_derivative_and_stops_at_zero :: proc(t: ^testing.T) {
	cases := []struct {
		dx, dy: vmath.Vec2,
		size:   [2]int,
		lod:    f32,
	} {
		{{1, 0}, {0, 1}, {256, 256}, 8},
		{{1, 0}, {0, 1}, {64, 64}, 6},
		{{2.0 / 64, 0}, {0, 1.0 / 64}, {64, 64}, 1},
		{{1.0 / 64, 0}, {0, 4.0 / 64}, {64, 64}, 2},
		{{0, 2.0 / 16}, {0, 0}, {64, 16}, 1},
		{{0.5 / 64, 0}, {0, 0.5 / 64}, {64, 64}, 0},
		{{}, {}, {64, 64}, 0},
	}
	for c in cases {
		lod := mip_lod({duv_dx = c.dx, duv_dy = c.dy}, c.size.x, c.size.y)
		testing.expectf(t, lod == c.lod, "%v %v at %v: %v, not %v", c.dx, c.dy, c.size, lod, c.lod)
	}
}

// Authored levels are used as given, and blend by the fractional LOD except
// within 1/32 of a level.
@(test)
test_authored_levels_are_sampled_as_given_and_blended_by_lod :: proc(t: ^testing.T) {
	base := []u32{0xFF000000, 0xFF000000, 0xFF000000, 0xFF000000}
	tail := []u32{0xFFFFFFFF}
	chain := []Authored_Image{{2, 2, base}, {1, 1, tail}}
	cases := []struct {
		lod:           f32,
		encoded, srgb: u32,
	} {
		{-1, 0xFF000000, 0xFF000000},
		{0.02, 0xFF000000, 0xFF000000},
		{0.0625, 0xFF101010, 0xFF474747},
		{0.25, 0xFF404040, 0xFF898989},
		{0.5, 0xFF808080, 0xFFBCBCBC},
		{0.98, 0xFFFFFFFF, 0xFFFFFFFF},
		{7, 0xFFFFFFFF, 0xFFFFFFFF},
	}
	for space in Color_Space {
		tex, err := init_authored(chain, .Tiled_4x4, space)
		testing.expect_value(t, err, Error.None)
		defer destroy(&tex)
		for c in cases {
			want := c.srgb if space == .Srgb else c.encoded
			got := sample_trilinear(&tex, 0.5, 0.5, c.lod)
			testing.expectf(t, got == want, "%v lod %v: %08x, not %08x", space, c.lod, got, want)
		}
	}

	// Each texel of a level comes back from its own row and column.
	texels := []u32{0xFF000001, 0xFF000002, 0xFF000003, 0xFF000004}
	tex, err := init_authored({{2, 2, texels}, {1, 1, tail}})
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)
	tex.mag_filter = .Nearest
	for want, i in texels {
		u, v := 0.25 + 0.5 * f32(i % 2), 0.25 + 0.5 * f32(i / 2)
		testing.expect_value(t, sample_trilinear(&tex, u, v, 0), want)
	}
}

@(test)
test_filters_select_the_texels_and_levels :: proc(t: ^testing.T) {
	pixels := []u32{0xFF000000, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF}
	tex, err := init(2, 2, pixels)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)
	// Level 1 is the gray average 0x7F.
	cases := []struct {
		mag:    Filter,
		min:    Min_Filter,
		lod:    f32,
		result: u32,
	} {
		{.Linear, .Linear_Mipmap_Linear, 0, 0xFF404040},
		{.Nearest, .Linear_Mipmap_Linear, 0, 0xFF000000},
		{.Linear, .Linear, 3, 0xFF404040},
		{.Linear, .Nearest, 3, 0xFF000000},
		{.Linear, .Nearest_Mipmap_Nearest, 0.4, 0xFF000000},
		{.Linear, .Nearest_Mipmap_Nearest, 0.6, 0xFF7F7F7F},
		{.Linear, .Linear_Mipmap_Nearest, 0.4, 0xFF404040},
		{.Linear, .Linear_Mipmap_Nearest, 0.6, 0xFF7F7F7F},
		{.Linear, .Nearest_Mipmap_Linear, 0.5, 0xFF404040},
		{.Linear, .Nearest, -2, 0xFF404040},
		{.Nearest, .Linear, -2, 0xFF000000},
		{.Linear, .Nearest_Mipmap_Nearest, -1, 0xFF404040},
		{.Nearest, .Nearest_Mipmap_Linear, -1, 0xFF000000},
	}
	for c in cases {
		tex.mag_filter, tex.min_filter = c.mag, c.min
		got := sample_trilinear(&tex, 0.375, 0.5, c.lod)
		testing.expectf(
			t,
			got == c.result,
			"%v %v lod %v: %08x, not %08x",
			c.mag,
			c.min,
			c.lod,
			got,
			c.result,
		)
	}
}

// Isotropic limits and filters that cannot take taps sample at the plain LOD.
@(test)
test_anisotropy_falls_back_to_isotropic :: proc(t: ^testing.T) {
	derivatives := Quad_Derivatives {
		duv_dx = {0.3, 0.1},
		duv_dy = {0.05, 0.4},
	}
	cases := []struct {
		anisotropy: f32,
		mag:        Filter,
		min:        Min_Filter,
	} {
		{0, .Linear, .Linear_Mipmap_Linear},
		{1, .Linear, .Linear_Mipmap_Linear},
		{16, .Nearest, .Linear_Mipmap_Linear},
		{16, .Linear, .Linear_Mipmap_Nearest},
	}
	for space in Color_Space {
		tex := ramp_texture(t, space)
		defer destroy(&tex)
		lod := mip_lod(derivatives, 4, 4)
		for c in cases {
			tex.anisotropy, tex.mag_filter, tex.min_filter = c.anisotropy, c.mag, c.min
			u, v := SAMPLE_U, SAMPLE_V
			testing.expectf(
				t,
				sample_trilinear_rgb_quad4(&tex, u, v, derivatives) ==
				sample_trilinear_rgb_quad4_lod(&tex, u, v, lod),
				"rgb %v %v",
				space,
				c,
			)
			testing.expectf(
				t,
				sample_trilinear_quad4(&tex, u, v, derivatives) ==
				sample_trilinear_quad4_lod(&tex, u, v, lod),
				"packed %v %v",
				space,
				c,
			)
		}
	}
}

// The footprint is split into taps along its longer side, at the LOD of the
// footprint divided by the capped axis ratio.
@(test)
test_anisotropy_averages_taps_along_the_major_axis :: proc(t: ^testing.T) {
	cases := []struct {
		dx, dy, major: vmath.Vec2,
		anisotropy:    f32,
		taps:          int,
		lod:           f32,
	} {
		{{0.25, 0}, {0, 0.001}, {0.25, 0}, 16, 16, 0},
		{{0.25, 0}, {0, 0.1}, {0.25, 0}, 16, 3, 0},
		{{0, 0.1}, {0.25, 0}, {0.25, 0}, 16, 3, 0},
		{{0.1, 0}, {0, 0.25}, {0, 0.25}, 16, 3, 0},
		{{2, 0}, {0, 0.5}, {2, 0}, 2, 2, 2},
	}
	for space in Color_Space {
		tex := ramp_texture(t, space)
		defer destroy(&tex)
		for c in cases {
			tex.anisotropy = c.anisotropy
			derivatives := Quad_Derivatives {
				duv_dx = c.dx,
				duv_dy = c.dy,
			}
			rgb: [4]vmath.Vec3
			sums: [4][4]u32
			for i in 0 ..< c.taps {
				offset := c.major * ((f32(i) + 0.5) / f32(c.taps) - 0.5)
				u, v := SAMPLE_U, SAMPLE_V
				for lane in 0 ..< 4 {
					u[lane] += offset.x
					v[lane] += offset.y
				}
				for color, lane in sample_trilinear_rgb_quad4_lod(&tex, u, v, c.lod) {
					rgb[lane] += color
				}
				for texel, lane in sample_trilinear_quad4_lod(&tex, u, v, c.lod) {
					for channel in 0 ..< 4 {
						sums[lane][channel] += (texel >> u32(8 * channel)) & 0xFF
					}
				}
			}
			scale := 1 / f32(c.taps)
			got := sample_trilinear_rgb_quad4(&tex, SAMPLE_U, SAMPLE_V, derivatives)
			for lane in 0 ..< 4 {
				testing.expectf(
					t,
					got[lane] == rgb[lane] * scale,
					"%v %v lane %d: %v, not %v",
					space,
					c,
					lane,
					got[lane],
					rgb[lane] * scale,
				)
			}

			// Packed results average the bytes; sRGB bytes cannot be averaged, so
			// those sample once.
			want: [4]u32
			n := u32(c.taps)
			for lane in 0 ..< 4 {
				for channel in 0 ..< 4 {
					want[lane] |= (sums[lane][channel] + n / 2) / n << u32(8 * channel)
				}
			}
			if space == .Srgb {
				lod := mip_lod(derivatives, 4, 4)
				want = sample_trilinear_quad4_lod(&tex, SAMPLE_U, SAMPLE_V, lod)
			}
			packed := sample_trilinear_quad4(&tex, SAMPLE_U, SAMPLE_V, derivatives)
			testing.expectf(t, packed == want, "%v %v: %08x, not %08x", space, c, packed, want)
		}
	}
}

@(test)
test_init_rejects_bad_dimensions_and_pixel_counts :: proc(t: ^testing.T) {
	cases := []struct {
		width, height, pixels: int,
		err:                   Error,
	} {
		{0, 2, 0, .Invalid_Dimensions},
		{2, 0, 0, .Invalid_Dimensions},
		{-1, -1, 1, .Invalid_Dimensions},
		{2, 2, 3, .Pixel_Count_Mismatch},
		{2, 2, 5, .Pixel_Count_Mismatch},
	}
	pixels: [8]u32
	for c in cases {
		tex, err := init(c.width, c.height, pixels[:c.pixels])
		defer destroy(&tex)
		testing.expectf(t, err == c.err, "%v: got %v", c, err)
	}
}

@(test)
test_bilinear_blending_rounds_half_up_and_wraps :: proc(t: ^testing.T) {
	pixels := []u32{0xFF000000, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF}
	tex, err := init(2, 2, pixels)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)

	// blend(0, 255, 0.5) = 127.5 rounds to 128; blend at 0.25 gives 64.
	testing.expect_value(t, sample_trilinear(&tex, 0.5, 0.5, 0), u32(0xFF808080))
	testing.expect_value(t, sample_trilinear(&tex, 0.375, 0.5, 0), u32(0xFF404040))
	// U wraps: 0.125 -> texel -0.25 (base -1 wraps to last column);
	// 0.875 -> texel 1.25 (base + 1 wraps to column 0).
	testing.expect_value(t, sample_trilinear(&tex, 0.125, 0.5, 0), u32(0xFF404040))
	testing.expect_value(t, sample_trilinear(&tex, 0.875, 0.5, 0), u32(0xFFBFBFBF))
}

@(test)
test_wrap_modes_clamp_and_mirror :: proc(t: ^testing.T) {
	cols := []u32{0xFF000000, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF}
	tex, err := init(2, 2, cols)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)

	tex.wrap_s = .Clamp_To_Edge
	testing.expect_value(t, sample_trilinear(&tex, 0.125, 0.5, 0), u32(0xFF000000))
	testing.expect_value(t, sample_trilinear(&tex, 0.875, 0.5, 0), u32(0xFFFFFFFF))
	testing.expect_value(t, sample_trilinear(&tex, 1.5, 0.5, 0), u32(0xFFFFFFFF))
	testing.expect_value(t, sample_trilinear(&tex, -3, 0.5, 0), u32(0xFF000000))
	tex.mag_filter = .Nearest
	testing.expect_value(t, sample_trilinear(&tex, 1.1, 0.1, 0), u32(0xFFFFFFFF))
	testing.expect_value(t, sample_trilinear(&tex, -0.9, 0.1, 0), u32(0xFF000000))
	tex.mag_filter = .Linear

	tex.wrap_s = .Mirrored_Repeat
	testing.expect_value(t, sample_trilinear(&tex, 1.125, 0.5, 0), u32(0xFFFFFFFF))
	testing.expect_value(t, sample_trilinear(&tex, -0.125, 0.5, 0), u32(0xFF000000))
	tex.mag_filter = .Nearest
	testing.expect_value(t, sample_trilinear(&tex, -0.9, 0.1, 0), u32(0xFFFFFFFF))
	tex.mag_filter = .Linear

	tex.wrap_s = .Repeat
	testing.expect_value(t, sample_trilinear(&tex, -0.125, 0.5, 0), u32(0xFFBFBFBF))

	rows := []u32{0xFF000000, 0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF}
	tex_t, err_t := init(2, 2, rows)
	testing.expect_value(t, err_t, Error.None)
	defer destroy(&tex_t)

	tex_t.wrap_t = .Clamp_To_Edge
	testing.expect_value(t, sample_trilinear(&tex_t, 0.5, 0.125, 0), u32(0xFF000000))
	testing.expect_value(t, sample_trilinear(&tex_t, 0.5, 0.875, 0), u32(0xFFFFFFFF))
	tex_t.wrap_t = .Repeat
	testing.expect_value(t, sample_trilinear(&tex_t, 0.5, 0.125, 0), u32(0xFF404040))
}

@(test)
test_srgb_transfer_functions_pin_reference_values :: proc(t: ^testing.T) {
	testing.expect_value(t, color.to_linear(0), f32(0))
	testing.expect(
		t,
		color.to_linear(0.04045) > 0.0031307 && color.to_linear(0.04045) < 0.0031309,
		"toe",
	)
	testing.expect(
		t,
		color.to_linear(0.5) > 0.214040 && color.to_linear(0.5) < 0.214042,
		"mid decode",
	)
	testing.expect_value(t, color.to_linear(1), f32(1))

	testing.expect_value(t, color.from_linear(0), f32(0))
	testing.expect(
		t,
		color.from_linear(0.0031308) > 0.04044 && color.from_linear(0.0031308) < 0.04046,
		"toe encode",
	)
	mid := color.from_linear(0.5)
	testing.expect(t, mid > 0.73535 && mid < 0.73537, "mid encode")
	testing.expect_value(t, color.from_linear(1), f32(1))
	testing.expect_value(t, color.to_linear(-1), f32(0))
	testing.expect_value(t, color.to_linear(2), f32(1))
	testing.expect_value(t, color.from_linear(-1), f32(0))
	testing.expect_value(t, color.from_linear(2), f32(1))
}

// Reference mip chain: layout_index addressing and the pow-based encode.
// init + build_mips must reproduce it byte for byte on odd sizes.
@(private = "file")
reference_mip_level :: proc(
	texels: []u32,
	width, height: int,
	layout: Layout,
	srgb: bool,
) -> []u32 {
	next_w := max((width + 1) / 2, 1)
	next_h := max((height + 1) / 2, 1)
	out := make([]u32, layout_span(layout, next_w, next_h))
	for y in 0 ..< next_h {
		for x in 0 ..< next_w {
			sums: [4]u32
			linear_sums: [4]f32
			count: u32 = 0
			for dy in 0 ..< 2 {
				for dx in 0 ..< 2 {
					sx := min(x * 2 + dx, width - 1)
					sy := min(y * 2 + dy, height - 1)
					texel := texels[layout_index(layout, width, height, sy, sx)]
					for channel in 0 ..< 4 {
						shift := u32(channel * 8)
						byte := (texel >> shift) & 0xFF
						sums[channel] += byte
						value := f32(byte)
						if srgb && channel < 3 {
							value = color.byte_to_linear(byte)
						}
						linear_sums[channel] += value
					}
					count += 1
				}
			}
			result: u32
			if srgb {
				averaged: [4]f32
				for channel in 0 ..< 4 {
					if channel < 3 {
						averaged[channel] = linear_sums[channel] / f32(count)
					} else {
						averaged[channel] = f32(sums[channel]) / f32(count) / 255
					}
				}
				for channel in 0 ..< 3 {
					averaged[channel] = color.from_linear(averaged[channel]) * 255
				}
				averaged[3] *= 255
				result = color.pack(averaged)
			} else {
				for channel in 0 ..< 4 {
					result |= ((sums[channel] / count) & 0xFF) << u32(channel * 8)
				}
			}
			out[layout_index(layout, next_w, next_h, y, x)] = result
		}
	}
	return out
}

@(test)
test_init_mip_levels_match_reference :: proc(t: ^testing.T) {
	for size in ([][2]int{{1, 1}, {1, 7}, {5, 3}, {16, 16}, {17, 9}}) {
		width, height := size[0], size[1]
		pixels := make([]u32, width * height)
		defer delete(pixels)
		for &pixel, i in pixels {
			pixel =
				u32(i * 2654435761 >> 24) << 24 |
				u32(i * 40503 + 11 & 0xFF) << 16 |
				u32(i * 97 + 5 & 0xFF) << 8 |
				u32(i * 13 + 3 & 0xFF)
		}
		for layout in ([]Layout{.Row_Major, .Tiled_4x4, .Morton}) {
			for srgb in ([2]bool{false, true}) {
				space: Color_Space = .Srgb if srgb else .Encoded_Bytes
				tex, err := init(width, height, pixels, layout, space)
				testing.expect_value(t, err, Error.None)
				if err != .None {
					continue
				}
				defer destroy(&tex)

				base := make([]u32, layout_span(layout, width, height))
				defer delete(base)
				for row in 0 ..< height {
					for col in 0 ..< width {
						base[layout_index(layout, width, height, row, col)] =
							pixels[row * width + col]
					}
				}
				differing := 0
				for got, i in tex.levels[0].texels {
					differing += 1 if got != base[i] else 0
				}
				testing.expect_value(t, differing, 0)

				source := base
				source_w, source_h := width, height
				for level in 1 ..< len(tex.levels) {
					expected := reference_mip_level(source, source_w, source_h, layout, srgb)
					differing = 0
					for got, i in tex.levels[level].texels {
						differing += 1 if got != expected[i] else 0
					}
					testing.expectf(
						t,
						differing == 0,
						"%dx%d %v srgb=%v level %d differing %d",
						width,
						height,
						layout,
						srgb,
						level,
						differing,
					)
					if level > 1 {
						delete(source)
					}
					source = expected
					source_w = tex.levels[level].width
					source_h = tex.levels[level].height
				}
				last := tex.levels[len(tex.levels) - 1]
				testing.expectf(
					t,
					last.width == 1 && last.height == 1,
					"%dx%d chain ends at %dx%d",
					width,
					height,
					last.width,
					last.height,
				)
				if len(tex.levels) > 1 {
					delete(source)
				}
			}
		}
	}
}

@(test)
test_srgb_byte_lookup_matches_transfer_function :: proc(t: ^testing.T) {
	for byte in u32(0) ..< 256 {
		encoded := f32(byte) / 255
		testing.expectf(t, color.byte_to_linear(byte) == color.to_linear(encoded), "byte %d", byte)
	}
}

@(test)
test_srgb_texture_filters_and_builds_mips_in_linear_light :: proc(t: ^testing.T) {
	pixels := []u32{0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF, 0xFF000000}
	unwrapped, unwrapped_err := init(2, 2, pixels)
	testing.expect_value(t, unwrapped_err, Error.None)
	defer destroy(&unwrapped)
	srgb, srgb_err := init(2, 2, pixels, .Row_Major, .Srgb)
	testing.expect_value(t, srgb_err, Error.None)
	defer destroy(&srgb)

	// Compatibility mode keeps the byte-space midpoint (128).
	testing.expect_value(t, sample_trilinear(&unwrapped, 0.5, 0.5, 0), u32(0xFF808080))
	// sRGB averages in linear light: 0.5 linear -> ~0.7354 encoded -> 188.
	testing.expect_value(t, sample_trilinear(&srgb, 0.5, 0.5, 0), u32(0xFFBCBCBC))
	lin := sample_trilinear_linear(&srgb, 0.5, 0.5, 0)
	testing.expect_value(t, lin.x, f32(0.5))
	testing.expect_value(t, lin.y, f32(0.5))
	testing.expect_value(t, lin.z, f32(0.5))

	// Channel order: packed 0xAARRGGBB must come back as R,G,B,A.
	color_order, co_err := init(1, 1, []u32{0xFF204080}, .Row_Major, .Srgb)
	testing.expect_value(t, co_err, Error.None)
	defer destroy(&color_order)
	co := sample_trilinear_linear(&color_order, 0.5, 0.5, 0)
	testing.expect(t, co.z > co.y && co.y > co.x, "B > G > R ordering in linear R,G,B")
	testing.expect_value(t, sample_trilinear(&color_order, 0.5, 0.5, 0), u32(0xFF204080))

	// Generated 1x1 mip averages in linear light and is stored as sRGB bytes.
	testing.expect_value(t, srgb.levels[1].texels[0], u32(0xFFBCBCBC))
	testing.expect_value(t, sample_trilinear(&srgb, 0.5, 0.5, 1), u32(0xFFBCBCBC))
	mip_lin := sample_trilinear_linear(&srgb, 0.5, 0.5, 1)
	testing.expect(t, mip_lin.x > 0.5 && mip_lin.x < 0.504, "mip red near 0.5 linear")
	testing.expect(t, mip_lin.y > 0.5 && mip_lin.y < 0.504, "mip green near 0.5 linear")
	testing.expect(t, mip_lin.z > 0.5 && mip_lin.z < 0.504, "mip blue near 0.5 linear")

	// Alpha is linear data: 0/255 midpoint is 127.5 -> 128.
	alpha, alpha_err := init(2, 1, []u32{0x00000000, 0xFFFFFFFF}, .Row_Major, .Srgb)
	testing.expect_value(t, alpha_err, Error.None)
	defer destroy(&alpha)
	testing.expect_value(t, sample_trilinear(&alpha, 0.5, 0.5, 0), u32(0x80BCBCBC))
	testing.expect_value(t, sample_trilinear_linear(&alpha, 0.5, 0.5, 0).w, f32(0.5))
}

@(test)
test_quad_uv_derivatives_are_exact_for_axis_aligned_quad :: proc(t: ^testing.T) {
	uv := [2]#simd[4]f32{{0, 0.25, 0, 0.25}, {0, 0, 0.5, 0.5}}
	d := quad_derivatives(uv)
	testing.expect_value(t, d.duv_dx, vmath.Vec2{0.25, 0})
	testing.expect_value(t, d.duv_dy, vmath.Vec2{0, 0.5})
}

// Every filter, wrap mode, layout and colour space samples a quad exactly like
// the scalar path, inside a texture, across its edges and between its levels.
@(test)
test_quad_samplers_match_the_scalar_ones_in_every_mode :: proc(t: ^testing.T) {
	SIZES :: [?][2]int{{16, 16}, {5, 3}, {8, 32}, {1, 4}}
	WRAP_PAIRS :: [?][2]Wrap {
		{.Repeat, .Repeat},
		{.Repeat, .Clamp_To_Edge},
		{.Clamp_To_Edge, .Mirrored_Repeat},
		{.Mirrored_Repeat, .Repeat},
	}
	pixels: [16 * 16]u32
	state := u32(1)
	for &pixel in pixels {
		state = state * 1664525 + 1013904223
		pixel = state
	}
	us := [?][4]f32{{0.4, 0.45, 0.4, 0.45}, {0.01, 0.99, -0.3, 1.7}, {-2.5, 1, 0, 3.2}}
	vs := [?][4]f32{{0.5, 0.5, 0.55, 0.55}, {0.98, 0.02, 1.2, -0.7}, {1, 0, -1.01, 0.3}}
	for size in SIZES {
		for layout in Layout {
			for space in Color_Space {
				tex, err := init(size.x, size.y, pixels[:size.x * size.y], layout, space)
				testing.expect_value(t, err, Error.None)
				defer destroy(&tex)
				// Both on repeat, then every mode on either axis beside another.
				for wraps in WRAP_PAIRS {
					tex.wrap_s, tex.wrap_t = wraps[0], wraps[1]
					for min_filter in Min_Filter {
						for mag_filter in Filter {
							tex.min_filter, tex.mag_filter = min_filter, mag_filter
							for lod in ([]f32{0, 0.6, 1.01, 9}) {
								for u, i in us {
									expect_quad_matches_scalar(t, &tex, u, vs[i], lod)
								}
							}
						}
					}
				}
			}
		}
	}
}

@(private = "file")
expect_quad_matches_scalar :: proc(t: ^testing.T, tex: ^Texture, u, v: [4]f32, lod: f32) {
	rgb := sample_trilinear_rgb_quad4_lod(tex, u, v, lod)
	packed := sample_trilinear_quad4_lod(tex, u, v, lod)
	for lane in 0 ..< 4 {
		expected_rgb := sample_trilinear_rgb(tex, u[lane], v[lane], lod)
		expected_packed := sample_trilinear(tex, u[lane], v[lane], lod)
		testing.expectf(
			t,
			rgb[lane] == expected_rgb && packed[lane] == expected_packed,
			"%v %v %v/%v %v/%v lod %v at (%v, %v): %v %08x, not %v %08x",
			tex.levels[0].layout,
			tex.color_space,
			tex.wrap_s,
			tex.wrap_t,
			tex.mag_filter,
			tex.min_filter,
			lod,
			u[lane],
			v[lane],
			rgb[lane],
			packed[lane],
			expected_rgb,
			expected_packed,
		)
	}
}

// Sizes whose last texels end anywhere in a word, sampled over the whole surface.
@(test)
test_opaque_textures_sample_the_same_when_packed :: proc(t: ^testing.T) {
	for size in ([][2]int{{1, 1}, {4, 4}, {7, 5}, {32, 16}, {33, 18}}) {
		pixels := make([]u32, size.x * size.y)
		defer delete(pixels)
		seed := u32(size.x * 31 + 7)
		for &pixel in pixels {
			seed = seed * 1664525 + 1013904223
			pixel = seed >> 4 | 0xFF00_0000
		}
		for space in Color_Space {
			for filter in ([]Min_Filter{.Linear_Mipmap_Linear, .Nearest_Mipmap_Nearest}) {
				plain, _ := init(size.x, size.y, pixels, .Tiled_4x4, space)
				defer destroy(&plain)
				packed, _ := init(size.x, size.y, pixels, .Tiled_4x4, space)
				defer destroy(&packed)
				testing.expect_value(t, pack_opaque(&packed), Error.None)
				for &level in packed.levels {
					testing.expect_value(t, level.stride, 3)
				}

				plain.min_filter, packed.min_filter = filter, filter
				for step in 0 ..< 200 {
					at := f32(step) / 100 - 0.5
					u := [4]f32{at, at + 0.01, at + 0.3, 0.999}
					v := [4]f32{1 - at, 0.5, at * 3, 0.999}
					lods := ([4]f32)(f32(step % 9) * 0.7)
					testing.expect_value(
						t,
						sample_trilinear_quad4_lod(&packed, u, v, lods[0]),
						sample_trilinear_quad4_lod(&plain, u, v, lods[0]),
					)
					testing.expect(
						t,
						sample_trilinear_rgb4_lods(&packed, u, v, lods) ==
						sample_trilinear_rgb4_lods(&plain, u, v, lods),
						"linear colours",
					)
				}
			}
		}

		// One texel that is not opaque keeps them all.
		pixels[len(pixels) / 2] &= 0x7FFF_FFFF
		holed, _ := init(size.x, size.y, pixels, .Tiled_4x4)
		defer destroy(&holed)
		testing.expect_value(t, pack_opaque(&holed), Error.None)
		testing.expect_value(t, holed.levels[0].stride, 4)
	}
}

@(test)
test_non_finite_coordinates_and_lods_sample_inside_the_texture :: proc(t: ^testing.T) {
	// A file can carry NaN or infinite UVs; every path has to stay in bounds.
	pixels: [6 * 5]u32
	for &pixel, i in pixels {
		pixel = u32(i) * 0x01030507
	}
	odd := [4]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1), 0.25}
	for layout in Layout {
		tex, err := init(6, 5, pixels[:], layout)
		testing.expect_value(t, err, Error.None)
		defer destroy(&tex)
		for wrap in Wrap {
			tex.wrap_s, tex.wrap_t = wrap, wrap
			for filter in ([2]Filter{.Nearest, .Linear}) {
				tex.mag_filter = filter
				for lod in ([4]f32{math.nan_f32(), math.inf_f32(1), 0, 1.5}) {
					quad := sample_trilinear_quad4_lod(&tex, odd, odd.wzyx, lod)
					rgb := sample_trilinear_rgb_quad4_lod(&tex, odd, odd.wzyx, lod)
					for lane in 0 ..< 4 {
						u, v := odd[lane], odd[3 - lane]
						testing.expect_value(t, quad[lane], sample_trilinear(&tex, u, v, lod))
						testing.expect_value(t, rgb[lane], sample_trilinear_rgb(&tex, u, v, lod))
					}
				}
			}
		}
	}
}
