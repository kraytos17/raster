package texture

import "core:testing"
import "src:color"
import "src:vmath"

@(test)
test_morton_and_tiled_layouts_are_unique_and_exhaustive :: proc(t: ^testing.T) {
	for layout in ([]Layout{.Morton, .Tiled_4x4}) {
		span := layout_span(layout, 8, 8)
		seen := make([]u8, span)
		defer delete(seen)
		for y in 0 ..< 8 {
			for x in 0 ..< 8 {
				idx := layout_index(layout, 8, 8, y, x)
				testing.expectf(t, idx >= 0 && idx < span, "%v index in span", layout)
				testing.expectf(t, seen[idx] == 0, "%v index unique", layout)
				seen[idx] = 1
			}
		}
		for value in seen {
			testing.expectf(t, value == 1, "%v exhaustive", layout)
		}
	}
}

@(test)
test_swizzled_layouts_bijective_for_padded_dimensions :: proc(t: ^testing.T) {
	// 5x7 pads to 8x8 (Morton) or 2x2 tiles (4x4): 35 texels, not exhaustive.
	for layout in ([]Layout{.Morton, .Tiled_4x4}) {
		span := layout_span(layout, 7, 5)
		seen := make([]u8, span)
		defer delete(seen)
		for y in 0 ..< 5 {
			for x in 0 ..< 7 {
				idx := layout_index(layout, 7, 5, y, x)
				testing.expectf(t, seen[idx] == 0, "%v index unique", layout)
				seen[idx] = 1
			}
		}
		count := 0
		for value in seen {
			count += int(value)
		}
		testing.expectf(t, count == 35, "%v covers 35 texels, got %d", layout, count)
	}
}

@(test)
test_mip_lod_of_unit_derivatives_matches_size :: proc(t: ^testing.T) {
	d := Quad_Derivatives {
		duv_dx = {1, 0},
		duv_dy = {0, 1},
	}
	testing.expect_value(t, mip_lod(d, 256, 256), f32(8))
	testing.expect_value(t, mip_lod(d, 64, 64), f32(6))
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

// Verbatim copy of the deleted texture_sample_nearest body, kept as a
// test oracle for wrap/filter expectations.
nearest_texel :: proc(tex: ^Texture, u, v: f32, mip_level := 0) -> u32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	x := int(wrap_unit(u, tex.wrap_s) * mip.width_f)
	y := int(wrap_unit(v, tex.wrap_t) * mip.height_f)
	return mip.texels[layout_index(mip.layout, mip.width, mip.height, y, x)]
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
	testing.expect_value(t, nearest_texel(&tex, 1.1, 0.1), u32(0xFFFFFFFF))
	testing.expect_value(t, nearest_texel(&tex, -0.9, 0.1), u32(0xFF000000))

	tex.wrap_s = .Mirrored_Repeat
	testing.expect_value(t, sample_trilinear(&tex, 1.125, 0.5, 0), u32(0xFFFFFFFF))
	testing.expect_value(t, sample_trilinear(&tex, -0.125, 0.5, 0), u32(0xFF000000))
	testing.expect_value(t, nearest_texel(&tex, -0.9, 0.1), u32(0xFFFFFFFF))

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
test_wrap_modes_quad4_matches_scalar :: proc(t: ^testing.T) {
	pixels: [16]u32
	for i in 0 ..< 16 {
		pixels[i] = 0xFF000000 | u32(i) * 0x00101113
	}
	modes := [2][2]Wrap{{.Mirrored_Repeat, .Clamp_To_Edge}, {.Repeat, .Clamp_To_Edge}}
	u := [4]f32{-0.3, 0.4, 1.2, 2.6}
	v := [4]f32{-0.2, 0.5, 1.3, 0.9}
	for space in ([2]Color_Space{.Encoded_Bytes, .Srgb}) {
		tex, err := init(4, 4, pixels[:], .Tiled_4x4, space)
		testing.expect_value(t, err, Error.None)
		defer destroy(&tex)

		for mode in modes {
			tex.wrap_s = mode[0]
			tex.wrap_t = mode[1]
			quad := sample_trilinear_quad4_lod(&tex, u, v, 0)
			rgb := sample_trilinear_rgb_quad4_lod(&tex, u, v, 0)
			for lane in 0 ..< 4 {
				testing.expect_value(t, quad[lane], sample_trilinear(&tex, u[lane], v[lane], 0))
				ref := sample_trilinear_linear(&tex, u[lane], v[lane], 0)
				testing.expectf(
					t,
					rgb[lane] == vmath.Vec3{ref.x, ref.y, ref.z},
					"lane %d space %v modes %v: got %v want %v",
					lane,
					space,
					mode,
					rgb[lane],
					ref,
				)
			}
		}
	}
}

@(test)
test_mag_nearest_overrides_bilinear :: proc(t: ^testing.T) {
	pixels := []u32{0xFF000000, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF}
	tex, err := init(2, 2, pixels)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)

	tex.mag_filter = .Nearest
	testing.expect_value(t, sample_trilinear(&tex, 0.5, 0.5, 0), nearest_texel(&tex, 0.5, 0.5, 0))

	tex.mag_filter = .Linear
	testing.expect_value(t, sample_trilinear(&tex, 0.5, 0.5, 0), u32(0xFF808080))
}

@(test)
test_min_linear_ignores_mips :: proc(t: ^testing.T) {
	pixels := []u32{0xFF000000, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF}
	tex, err := init(2, 2, pixels)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)

	tex.min_filter = .Linear
	testing.expect_value(t, sample_trilinear(&tex, 0.375, 0.5, 3), u32(0xFF404040))
	testing.expect_value(
		t,
		sample_trilinear(&tex, 0.375, 0.5, 3),
		sample_trilinear(&tex, 0.375, 0.5, 0),
	)
}

@(test)
test_min_nearest_mipmap_nearest_rounds :: proc(t: ^testing.T) {
	pixels := []u32{0xFF000000, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF}
	tex, err := init(2, 2, pixels)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)

	tex.min_filter = .Nearest_Mipmap_Nearest
	testing.expect_value(
		t,
		sample_trilinear(&tex, 0.375, 0.5, 0.6),
		nearest_texel(&tex, 0.375, 0.5, 1),
	)
	testing.expect_value(
		t,
		sample_trilinear(&tex, 0.375, 0.5, 0.4),
		nearest_texel(&tex, 0.375, 0.5, 0),
	)
}

@(test)
test_filter_modes_quad4_matches_scalar :: proc(t: ^testing.T) {
	pixels: [16]u32
	for i in 0 ..< 16 {
		pixels[i] = 0xFF000000 | u32(i) * 0x00101113
	}
	u := [4]f32{-0.3, 0.4, 1.2, 2.6}
	v := [4]f32{-0.2, 0.5, 1.3, 0.9}
	for space in ([2]Color_Space{.Encoded_Bytes, .Srgb}) {
		tex, err := init(4, 4, pixels[:], .Tiled_4x4, space)
		testing.expect_value(t, err, Error.None)
		defer destroy(&tex)

		tex.mag_filter = .Nearest
		quad := sample_trilinear_quad4_lod(&tex, u, v, 0)
		rgb := sample_trilinear_rgb_quad4_lod(&tex, u, v, 0)
		for lane in 0 ..< 4 {
			testing.expect_value(t, quad[lane], sample_trilinear(&tex, u[lane], v[lane], 0))
			testing.expect_value(t, rgb[lane], sample_trilinear_rgb(&tex, u[lane], v[lane], 0))
		}
	}
}

@(test)
test_anisotropy_one_matches_isotropic :: proc(t: ^testing.T) {
	pixels: [16]u32
	for i in 0 ..< 16 {
		pixels[i] = 0xFF000000 | u32(i) * 0x00101113
	}
	u := [4]f32{-0.3, 0.4, 1.2, 2.6}
	v := [4]f32{-0.2, 0.5, 1.3, 0.9}
	derivs := Quad_Derivatives {
		duv_dx = {0.3, 0.1},
		duv_dy = {0.05, 0.4},
	}
	for space in ([2]Color_Space{.Encoded_Bytes, .Srgb}) {
		tex, err := init(4, 4, pixels[:], .Tiled_4x4, space)
		testing.expect_value(t, err, Error.None)
		defer destroy(&tex)

		lod := mip_lod(derivs, 4, 4)
		for value in ([2]f32{1, 0}) {
			tex.anisotropy = value
			rgb := sample_trilinear_rgb_quad4(&tex, u, v, derivs)
			ref_rgb := sample_trilinear_rgb_quad4_lod(&tex, u, v, lod)
			packed := sample_trilinear_quad4(&tex, u, v, derivs)
			ref_packed := sample_trilinear_quad4_lod(&tex, u, v, lod)
			for lane in 0 ..< 4 {
				testing.expect_value(t, rgb[lane], ref_rgb[lane])
				testing.expect_value(t, packed[lane], ref_packed[lane])
			}
		}
	}
}

@(test)
test_anisotropy_taps_along_major_axis :: proc(t: ^testing.T) {
	pixels: [16]u32
	for i in 0 ..< 16 {
		pixels[i] = 0xFF000000 | u32(i) * 0x00101113
	}
	tex, err := init(4, 4, pixels[:], .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)
	tex.anisotropy = 16

	u := [4]f32{-0.3, 0.4, 1.2, 2.6}
	v := [4]f32{-0.2, 0.5, 1.3, 0.9}
	derivs := Quad_Derivatives {
		duv_dx = {0.25, 0},
		duv_dy = {0, 0.001},
	}
	got := sample_trilinear_rgb_quad4(&tex, u, v, derivs)

	expected: [4]vmath.Vec3
	for i in 0 ..< 16 {
		off_x := ((f32(i) + 0.5) / 16 - 0.5) * 0.25
		u_off: [4]f32
		for lane in 0 ..< 4 {
			u_off[lane] = u[lane] + off_x
		}
		s := sample_trilinear_rgb_quad4_lod(&tex, u_off, v, 0)
		for lane in 0 ..< 4 {
			expected[lane] += s[lane]
		}
	}
	for lane in 0 ..< 4 {
		expected[lane] *= 1.0 / 16
		testing.expect_value(t, got[lane], expected[lane])
	}

	iso := sample_trilinear_rgb_quad4_lod(&tex, u, v, mip_lod(derivs, 4, 4))
	differs := false
	for lane in 0 ..< 4 {
		if got[lane] != iso[lane] {
			differs = true
		}
	}
	testing.expect(t, differs, "anisotropic taps differ from isotropic sample")
}

@(test)
test_anisotropy_ineligible_filters_fall_back :: proc(t: ^testing.T) {
	pixels: [16]u32
	for i in 0 ..< 16 {
		pixels[i] = 0xFF000000 | u32(i) * 0x00101113
	}
	tex, err := init(4, 4, pixels[:], .Tiled_4x4, .Encoded_Bytes)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)
	tex.anisotropy = 16
	tex.mag_filter = .Nearest

	u := [4]f32{-0.3, 0.4, 1.2, 2.6}
	v := [4]f32{-0.2, 0.5, 1.3, 0.9}
	derivs := Quad_Derivatives {
		duv_dx = {0.3, 0.1},
		duv_dy = {0.05, 0.4},
	}
	got := sample_trilinear_rgb_quad4(&tex, u, v, derivs)
	ref := sample_trilinear_rgb_quad4_lod(&tex, u, v, mip_lod(derivs, 4, 4))
	for lane in 0 ..< 4 {
		testing.expect_value(t, got[lane], ref[lane])
	}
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
	legacy, legacy_err := init(2, 2, pixels)
	testing.expect_value(t, legacy_err, Error.None)
	defer destroy(&legacy)
	srgb, srgb_err := init(2, 2, pixels, .Row_Major, .Srgb)
	testing.expect_value(t, srgb_err, Error.None)
	defer destroy(&srgb)

	// Compatibility mode keeps the byte-space midpoint (128).
	testing.expect_value(t, sample_trilinear(&legacy, 0.5, 0.5, 0), u32(0xFF808080))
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
	testing.expect_value(t, level_count(&srgb), 2)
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
test_mip_chain_reaches_1x1_and_nearest_wraps :: proc(t: ^testing.T) {
	pixels := make([]u32, 16)
	defer delete(pixels)
	for index in 0 ..< 16 {
		pixels[index] = index < 8 ? 0xFF000000 : 0xFFFFFFFF
	}
	tex, err := init(4, 4, pixels)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)

	testing.expect_value(t, level_count(&tex), 3)
	testing.expect_value(t, tex.levels[0].width, 4)
	testing.expect_value(t, tex.levels[1].width, 2)
	testing.expect_value(t, tex.levels[2].width, 1)
	testing.expect_value(t, tex.levels[2].height, 1)
	testing.expect_value(t, nearest_texel(&tex, 0.1, 0.1), u32(0xFF000000))
	testing.expect_value(t, nearest_texel(&tex, 1.1, -0.9), u32(0xFF000000))
}

@(test)
test_quad_uv_derivatives_are_exact_for_axis_aligned_quad :: proc(t: ^testing.T) {
	uv := [2]#simd[4]f32{{0, 0.25, 0, 0.25}, {0, 0, 0.5, 0.5}}
	d := quad_derivatives(uv)
	testing.expect_value(t, d.duv_dx, vmath.Vec2{0.25, 0})
	testing.expect_value(t, d.duv_dy, vmath.Vec2{0, 0.5})
}

@(test)
test_invalid_inputs_are_rejected :: proc(t: ^testing.T) {
	_, err := init(0, 2, []u32{})
	testing.expect_value(t, err, Error.Invalid_Dimensions)
	_, err = init(2, 2, []u32{0, 0, 0})
	testing.expect_value(t, err, Error.Pixel_Count_Mismatch)
}

@(test)
test_quad_trilinear_matches_four_scalar_samples :: proc(t: ^testing.T) {
	pixels := []u32{0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF, 0xFF000000}
	tex, err := init(2, 2, pixels, .Row_Major, .Srgb)
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)

	qu := [4]f32{0.125, 0.375, 0.625, 0.875}
	qv := [4]f32{0.25, 0.5, 0.75, 1.25}
	quad := sample_trilinear_quad4_lod(&tex, qu, qv, 0.5)
	for lane in 0 ..< 4 {
		testing.expect_value(t, quad[lane], sample_trilinear(&tex, qu[lane], qv[lane], 0.5))
	}

	// Uniform quad matches one scalar sample at the same point.
	scalar := sample_trilinear(&tex, 0.37, 0.82, 0.35)
	uniform := sample_trilinear_quad4_lod(
		&tex,
		{0.37, 0.37, 0.37, 0.37},
		{0.82, 0.82, 0.82, 0.82},
		0.35,
	)
	testing.expect_value(t, uniform[0], scalar)
}

@(test)
test_rgb_quad4_matches_rgba_linear_sampler :: proc(t: ^testing.T) {
	// RGB quad must equal the RGBA linear sampler's color channels exactly,
	// in both color spaces and across a fractional LOD (two mip levels).
	pixels := []u32 {
		0xFF808080,
		0xFF102030,
		0x80FFFFFF,
		0xFF000000,
		0xFF40C0A0,
		0xFF0A0B0C,
		0x00123456,
		0xFFFFFFFF,
		0xFF7F7F7F,
		0xFF101010,
		0xFFE0E0E0,
		0xFF203040,
		0xFF506070,
		0xFF8090A0,
		0xFFB0C0D0,
		0xFFD0E0F0,
	}
	for space in ([2]Color_Space{.Encoded_Bytes, .Srgb}) {
		tex, err := init(4, 4, pixels, .Tiled_4x4, space)
		testing.expect_value(t, err, Error.None)
		defer destroy(&tex)

		u := [4]f32{0.05, 0.31, 0.77, -0.6}
		v := [4]f32{0.12, 0.5, 0.93, 1.4}
		for lod in ([3]f32{0, 0.4, 1.5}) {
			rgb := sample_trilinear_rgb_quad4_lod(&tex, u, v, lod)
			for lane in 0 ..< 4 {
				ref := sample_trilinear_linear(&tex, u[lane], v[lane], lod)
				testing.expectf(
					t,
					rgb[lane] == vmath.Vec3{ref.x, ref.y, ref.z},
					"lane %d lod %v space %v: got %v want %v",
					lane,
					lod,
					space,
					rgb[lane],
					ref,
				)
			}
		}
	}
}

// Every filter, wrap mode, layout and colour space samples a quad exactly like
// the scalar path, inside a texture, across its edges and between its levels.
@(test)
test_quad_samplers_match_the_scalar_ones_in_every_mode :: proc(t: ^testing.T) {
	SIZES :: [?][2]int{{16, 16}, {5, 3}, {8, 32}, {1, 4}}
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
				for wrap in Wrap {
					// A different mode on the other axis.
					tex.wrap_s, tex.wrap_t = wrap, Wrap((int(wrap) + 1) % len(Wrap))
					if wrap == .Mirrored_Repeat {
						tex.wrap_s, tex.wrap_t = .Repeat, .Repeat
					}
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
