package memory

import cm "core:math"
import simd "core:simd"
import "src:vmath"
import "src:wide"

@(private = "file")
aniso_plan :: proc(
	tex: ^Texture2D,
	derivatives: Quad_Derivatives,
) -> (
	eligible: bool,
	taps: int,
	lod_tap: f32,
	major_duv: vmath.Vec2,
) {
	if tex.anisotropy <= 1 ||
	   tex.mag_filter == .Nearest ||
	   tex.min_filter != .Linear_Mipmap_Linear {
		return false, 1, 0, {}
	}
	if len(tex.levels) == 0 {
		return false, 1, 0, {}
	}

	w := f32(tex.levels[0].width)
	h := f32(tex.levels[0].height)
	ddx_x := derivatives.duv_dx.x * w
	ddx_y := derivatives.duv_dx.y * h
	ddy_x := derivatives.duv_dy.x * w
	ddy_y := derivatives.duv_dy.y * h
	len_x := cm.sqrt(ddx_x * ddx_x + ddx_y * ddx_y)
	len_y := cm.sqrt(ddy_x * ddy_x + ddy_y * ddy_y)
	major := max(len_x, len_y)
	minor := min(len_x, len_y)
	ratio := minor > 0 ? major / minor : tex.anisotropy
	taps_f := clamp(ratio, 1, tex.anisotropy)
	taps = clamp(int(cm.ceil(taps_f)), 1, 16)
	lod_tap = clamp(cm.log2(max(major / taps_f, 1)), 0, f32(len(tex.levels) - 1))
	major_duv = len_x >= len_y ? derivatives.duv_dx : derivatives.duv_dy
	return true, taps, lod_tap, major_duv
}

// Four-lane packed trilinear. Blends run wide in the texture's filter domain
// (bytes for EncodedBytes, linear light for sRGB); sRGB levels are encoded
// per lane, matching the scalar path exactly.
// Explicit-LOD form of the packed quad entry (legacy lod callers: env/IBL
// sampling where LOD is chosen, not derived from derivatives).
texture_sample_trilinear_quad4_lod :: proc(tex: ^Texture2D, u, v: [4]f32, lod: f32) -> [4]u32 {
	if tex.mag_filter == .Nearest || tex.min_filter != .Linear_Mipmap_Linear {
		out: [4]u32
		for lane in 0 ..< 4 {
			out[lane] = texture_sample_trilinear(tex, u[lane], v[lane], lod)
		}
		return out
	}

	top := f32(len(tex.levels) - 1)
	clamped_lod := clamp(lod, 0, top)
	low_level := int(cm.floor(clamped_lod))
	high_level := min(low_level + 1, len(tex.levels) - 1)
	fraction := clamped_lod - f32(low_level)
	srgb := tex.color_space == .Srgb
	low := sample_bilinear_quad4(tex, low_level, u, v)
	if low_level == high_level {
		return quad4_pack(tex, low, srgb)
	}

	high := sample_bilinear_quad4(tex, high_level, u, v)
	mixed: [4]simd.f32x4
	for channel in 0 ..< 4 {
		mixed[channel] = wide.trilinear_mix4(low[channel], high[channel], fraction)
	}
	return quad4_pack(tex, mixed, srgb)
}

// Four-lane RGBA bilinear at one mip level in the texture's filter domain:
// raw bytes for EncodedBytes, linear light (RGB decoded, alpha linear) for
// sRGB. Channel-major SoA, same order as the scalar lane loop.
sample_bilinear_quad4 :: proc(tex: ^Texture2D, mip_index: int, u, v: [4]f32) -> [4]simd.f32x4 {
	mip := tex.levels[mip_index]
	corners, fx, fy := quad4_gather(mip, u, v, tex.wrap_s, tex.wrap_t)
	fxv := simd.from_array(fx)
	fyv := simd.from_array(fy)

	// Color space hoisted out of the texel loop: the sRGB loop decodes
	// RGB through the LUT (alpha stays linear), the byte loop blends raw
	// texels. Identical values, no per-texel branch.
	blended: [4]simd.f32x4
	if tex.color_space == .Srgb {
		for channel in 0 ..< 3 {
			shift := u32(channel * 8)
			d00, d10, d01, d11: [4]f32
			for lane in 0 ..< 4 {
				d00[lane] = srgb_byte_to_linear((corners[lane][0] >> shift) & 0xFF)
				d10[lane] = srgb_byte_to_linear((corners[lane][1] >> shift) & 0xFF)
				d01[lane] = srgb_byte_to_linear((corners[lane][2] >> shift) & 0xFF)
				d11[lane] = srgb_byte_to_linear((corners[lane][3] >> shift) & 0xFF)
			}
			blended[channel] = wide.bilinear_blend4(
				simd.from_array(d00),
				simd.from_array(d10),
				simd.from_array(d01),
				simd.from_array(d11),
				fxv,
				fyv,
			)
		}

		shift := u32(3 * 8)
		a00, a10, a01, a11: [4]f32
		for lane in 0 ..< 4 {
			a00[lane] = f32((corners[lane][0] >> shift) & 0xFF) / 255
			a10[lane] = f32((corners[lane][1] >> shift) & 0xFF) / 255
			a01[lane] = f32((corners[lane][2] >> shift) & 0xFF) / 255
			a11[lane] = f32((corners[lane][3] >> shift) & 0xFF) / 255
		}
		blended[3] = wide.bilinear_blend4(
			simd.from_array(a00),
			simd.from_array(a10),
			simd.from_array(a01),
			simd.from_array(a11),
			fxv,
			fyv,
		)
	} else {
		for channel in 0 ..< 4 {
			shift := u32(channel * 8)
			d00, d10, d01, d11: [4]f32
			for lane in 0 ..< 4 {
				d00[lane] = f32((corners[lane][0] >> shift) & 0xFF)
				d10[lane] = f32((corners[lane][1] >> shift) & 0xFF)
				d01[lane] = f32((corners[lane][2] >> shift) & 0xFF)
				d11[lane] = f32((corners[lane][3] >> shift) & 0xFF)
			}
			blended[channel] = wide.bilinear_blend4(
				simd.from_array(d00),
				simd.from_array(d10),
				simd.from_array(d01),
				simd.from_array(d11),
				fxv,
				fyv,
			)
		}
	}
	return blended
}

// Encodes one SoA level to packed texels: sRGB levels go through the
// linear-to-sRGB curve per lane, EncodedBytes levels pack directly. Channel
// order is packed order (B, G, R, A), matching sample_bilinear_channels.
@(private = "file")
quad4_pack :: proc(tex: ^Texture2D, levels: [4]simd.f32x4, srgb: bool) -> [4]u32 {
	blue := simd.to_array(levels[0])
	green := simd.to_array(levels[1])
	red := simd.to_array(levels[2])
	alpha := simd.to_array(levels[3])
	out: [4]u32
	for lane in 0 ..< 4 {
		encoded: [4]f32
		if srgb {
			encoded = {
				linear_to_srgb(blue[lane]) * 255,
				linear_to_srgb(green[lane]) * 255,
				linear_to_srgb(red[lane]) * 255,
				alpha[lane] * 255,
			}
		} else {
			encoded = {blue[lane], green[lane], red[lane], alpha[lane]}
		}
		out[lane] = pack_channels(encoded)
	}
	return out
}

// One authored mip image (row-major, native 0xAARRGGBB).
Authored_Image :: struct {
	width, height: int,
	pixels:        []u32,
}

// Builds a texture from an authored mip chain (offline convolved irradiance,
// prefiltered environment). Levels are taken as-is, never regenerated. The
// chain must start at the given size, halve down to 1x1, and end there.
// Mirrors the C++ span constructor's checks and their order.
texture_init_authored :: proc(
	images: []Authored_Image,
	layout: Texture_Layout = .Tiled_4x4,
	color_space: Texture_Color_Space = .Encoded_Bytes,
	allocator := context.allocator,
) -> (
	tex: Texture2D,
	err: Texture_Error,
) {
	if len(images) == 0 {
		return {}, .Authored_Chain_Empty
	}

	tex.color_space = color_space
	tex.allocator = allocator
	tex.levels = make([dynamic]Texture_Level, 0, len(images), allocator)
	expected_width := images[0].width
	expected_height := images[0].height
	for index in 0 ..< len(images) {
		image := images[index]
		if index != 0 && images[index - 1].width == 1 && images[index - 1].height == 1 {
			texture_destroy(&tex)
			return {}, .Authored_Trailing_Levels
		}
		if image.width <= 0 ||
		   image.height <= 0 ||
		   image.width != expected_width ||
		   image.height != expected_height ||
		   len(image.pixels) != image.width * image.height {
			texture_destroy(&tex)
			return {}, .Authored_Dimensions
		}

		level, level_err := make_level(image.width, image.height, layout, allocator)
		if level_err != .None {
			texture_destroy(&tex)
			return {}, level_err
		}
		for row in 0 ..< image.height {
			for col in 0 ..< image.width {
				level.texels[layout_index(layout, image.width, image.height, row, col)] =
					image.pixels[row * image.width + col]
			}
		}

		append(&tex.levels, level)
		expected_width = max((expected_width + 1) / 2, 1)
		expected_height = max((expected_height + 1) / 2, 1)
	}
	if expected_width != 1 || expected_height != 1 {
		texture_destroy(&tex)
		return {}, .Authored_Chain_Incomplete
	}
	return tex, .None
}

// RGB-only bilinear for one lane, linear light, in channel order (0 = blue,
// matching the packed layout). Alpha is never decoded.
@(private)
sample_bilinear_rgb :: proc(tex: ^Texture2D, mip_index: int, u, v: f32) -> [3]f32 {
	mip := tex.levels[mip_index]
	corners, fx, fy := bilinear_corners(mip, u, v, tex.wrap_s, tex.wrap_t)
	wx0 := 1 - fx
	wy0 := 1 - fy
	srgb := tex.color_space == .Srgb

	decode :: proc(texel: u32, channel: int, srgb: bool) -> f32 {
		shift := u32(channel * 8)
		if srgb {
			return srgb_byte_to_linear((texel >> shift) & 0xFF)
		}
		return f32((texel >> shift) & 0xFF) / 255
	}

	result: [3]f32
	for channel in 0 ..< 3 {
		v00 := decode(corners[0], channel, srgb)
		v10 := decode(corners[1], channel, srgb)
		v01 := decode(corners[2], channel, srgb)
		v11 := decode(corners[3], channel, srgb)
		result[channel] = (v00 * wx0 + v10 * fx) * wy0 + (v01 * wx0 + v11 * fx) * fy
	}
	return result
}

// Per-lane bilinear corners and fractions for one mip level of a quad.
// Corner order per lane: (x0,y0), (x1,y0), (x0,y1), (x1,y1).
quad4_gather :: proc(
	mip: Texture_Level,
	u, v: [4]f32,
	wrap_s, wrap_t: Texture_Wrap,
) -> (
	corners: [4][4]u32,
	fx, fy: [4]f32,
) {
	both_repeat := wrap_s == .Repeat && wrap_t == .Repeat
	base_x, base_y: [4]i32
	if both_repeat {
		uv := simd.from_array(u)
		vv := simd.from_array(v)
		frac_x, frac_y: simd.f32x4
		base_x, base_y, frac_x, frac_y = wide.bilinear_coordinates4(
			uv,
			vv,
			mip.width_f,
			mip.height_f,
		)

		fx = simd.to_array(frac_x)
		fy = simd.to_array(frac_y)
	}

	tiled := mip.layout == .Tiled_4x4
	tile_span := ((mip.width + 3) / 4) * 16
	for lane in 0 ..< 4 {
		x0, x1, y0, y1: int
		if both_repeat {
			// base is in [-1, extent - 1], so each wrap needs one side only.
			x0 = int(base_x[lane] < 0 ? base_x[lane] + i32(mip.width) : base_x[lane])
			y0 = int(base_y[lane] < 0 ? base_y[lane] + i32(mip.height) : base_y[lane])
			next_x := base_x[lane] + 1
			next_y := base_y[lane] + 1
			x1 = int(next_x >= i32(mip.width) ? next_x - i32(mip.width) : next_x)
			y1 = int(next_y >= i32(mip.height) ? next_y - i32(mip.height) : next_y)
		} else {
			x0, x1, fx[lane] = wrap_axis(u[lane], wrap_s, mip.width, mip.width_f)
			y0, y1, fy[lane] = wrap_axis(v[lane], wrap_t, mip.height, mip.height_f)
		}
		if tiled {
			// Factored tiled offsets: per-axis tile math shared across
			// the corners sharing that row or column. Identical sums to
			// layout_index, without its per-texel tile multiply.
			x_o0 := (x0 / 4) * 16 + x0 % 4
			x_o1 := (x1 / 4) * 16 + x1 % 4
			y_o0 := (y0 / 4) * tile_span + (y0 % 4) * 4
			y_o1 := (y1 / 4) * tile_span + (y1 % 4) * 4
			corners[lane][0] = mip.texels[y_o0 + x_o0]
			corners[lane][1] = mip.texels[y_o0 + x_o1]
			corners[lane][2] = mip.texels[y_o1 + x_o0]
			corners[lane][3] = mip.texels[y_o1 + x_o1]
		} else {
			corners[lane][0] = mip.texels[layout_index(mip.layout, mip.width, mip.height, y0, x0)]
			corners[lane][1] = mip.texels[layout_index(mip.layout, mip.width, mip.height, y0, x1)]
			corners[lane][2] = mip.texels[layout_index(mip.layout, mip.width, mip.height, y1, x0)]
			corners[lane][3] = mip.texels[layout_index(mip.layout, mip.width, mip.height, y1, x1)]
		}
	}
	return corners, fx, fy
}

// Four-lane RGB bilinear, linear light, one mip level. Channel-major SoA
// output blends the four lanes with the same order as the scalar lane loop.

sample_bilinear_rgb_quad4 :: proc(tex: ^Texture2D, mip_index: int, u, v: [4]f32) -> [3]simd.f32x4 {
	mip := tex.levels[mip_index]
	corners, fx, fy := quad4_gather(mip, u, v, tex.wrap_s, tex.wrap_t)
	fxv := simd.from_array(fx)
	fyv := simd.from_array(fy)

	// Color space hoisted out of the texel loop, mirroring the C++
	// if-constexpr decode_and_blend: identical values, no per-texel branch.
	blended: [3]simd.f32x4
	if tex.color_space == .Srgb {
		for channel in 0 ..< 3 {
			shift := u32(channel * 8)
			d00, d10, d01, d11: [4]f32
			for lane in 0 ..< 4 {
				d00[lane] = srgb_byte_to_linear((corners[lane][0] >> shift) & 0xFF)
				d10[lane] = srgb_byte_to_linear((corners[lane][1] >> shift) & 0xFF)
				d01[lane] = srgb_byte_to_linear((corners[lane][2] >> shift) & 0xFF)
				d11[lane] = srgb_byte_to_linear((corners[lane][3] >> shift) & 0xFF)
			}
			blended[channel] = wide.bilinear_blend4(
				simd.from_array(d00),
				simd.from_array(d10),
				simd.from_array(d01),
				simd.from_array(d11),
				fxv,
				fyv,
			)
		}
	} else {
		for channel in 0 ..< 3 {
			shift := u32(channel * 8)
			d00, d10, d01, d11: [4]f32
			for lane in 0 ..< 4 {
				d00[lane] = f32((corners[lane][0] >> shift) & 0xFF) / 255
				d10[lane] = f32((corners[lane][1] >> shift) & 0xFF) / 255
				d01[lane] = f32((corners[lane][2] >> shift) & 0xFF) / 255
				d11[lane] = f32((corners[lane][3] >> shift) & 0xFF) / 255
			}
			blended[channel] = wide.bilinear_blend4(
				simd.from_array(d00),
				simd.from_array(d10),
				simd.from_array(d01),
				simd.from_array(d11),
				fxv,
				fyv,
			)
		}
	}
	return blended
}

// Four-lane RGB trilinear, linear light, uniform LOD. Lanes are independent,
// so the per-lane arithmetic is the SIMD arithmetic in the same order. Output
// is R,G,B per lane. Alpha is never sampled.
// Explicit-LOD form of the RGB quad entry (legacy lod callers: env/IBL
// sampling where LOD is chosen, not derived from derivatives).
texture_sample_trilinear_rgb_quad4_lod :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	lod: f32,
) -> [4]vmath.Vec3 {
	if tex.mag_filter == .Nearest || tex.min_filter != .Linear_Mipmap_Linear {
		out: [4]vmath.Vec3
		for lane in 0 ..< 4 {
			out[lane] = texture_sample_trilinear_rgb(tex, u[lane], v[lane], lod)
		}
		return out
	}

	top := f32(len(tex.levels) - 1)
	clamped_lod := clamp(lod, 0, top)
	low_level := int(cm.floor(clamped_lod))
	high_level := min(low_level + 1, len(tex.levels) - 1)
	fraction := clamped_lod - f32(low_level)
	low := sample_bilinear_rgb_quad4(tex, low_level, u, v)
	if low_level == high_level {
		return quad4_swizzle(low)
	}

	high := sample_bilinear_rgb_quad4(tex, high_level, u, v)
	mixed: [3]simd.f32x4
	for channel in 0 ..< 3 {
		mixed[channel] = wide.trilinear_mix4(low[channel], high[channel], fraction)
	}
	return quad4_swizzle(mixed)
}

// Four-lane RGB trilinear with anisotropic multi-tap sampling along the
// footprint major axis. Ineligible textures take the plain entry at the
// derivative LOD, bit-identical to the historical path.
texture_sample_trilinear_rgb_quad4 :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
) -> [4]vmath.Vec3 {
	eligible, taps, lod_tap, major_duv := aniso_plan(tex, derivatives)
	if !eligible {
		return texture_sample_trilinear_rgb_quad4_lod(
			tex,
			u,
			v,
			mip_lod(derivatives, tex.levels[0].width, tex.levels[0].height),
		)
	}

	acc: [4]vmath.Vec3
	for i in 0 ..< taps {
		t := (f32(i) + 0.5) / f32(taps) - 0.5
		off := major_duv * t
		u_off: [4]f32
		v_off: [4]f32
		for lane in 0 ..< 4 {
			u_off[lane] = u[lane] + off.x
			v_off[lane] = v[lane] + off.y
		}

		s := texture_sample_trilinear_rgb_quad4_lod(tex, u_off, v_off, lod_tap)
		for lane in 0 ..< 4 {
			acc[lane] += s[lane]
		}
	}

	scale := 1 / f32(taps)
	for lane in 0 ..< 4 {
		acc[lane] *= scale
	}
	return acc
}

// Packed four-lane anisotropic variant. Byte-domain averaging is exact only
// for Encoded_Bytes textures; others fall back to the plain packed entry.
texture_sample_trilinear_quad4 :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
) -> [4]u32 {
	eligible, taps, lod_tap, major_duv := aniso_plan(tex, derivatives)
	if !eligible || tex.color_space != .Encoded_Bytes {
		return texture_sample_trilinear_quad4_lod(
			tex,
			u,
			v,
			mip_lod(derivatives, tex.levels[0].width, tex.levels[0].height),
		)
	}

	sums: [4][4]u32
	for i in 0 ..< taps {
		t := (f32(i) + 0.5) / f32(taps) - 0.5
		off := major_duv * t
		u_off: [4]f32
		v_off: [4]f32
		for lane in 0 ..< 4 {
			u_off[lane] = u[lane] + off.x
			v_off[lane] = v[lane] + off.y
		}

		s := texture_sample_trilinear_quad4_lod(tex, u_off, v_off, lod_tap)
		for lane in 0 ..< 4 {
			for shift in ([4]u32{24, 16, 8, 0}) {
				sums[lane][shift / 8] += (s[lane] >> shift) & 0xFF
			}
		}
	}

	out: [4]u32
	taps_u := u32(taps)
	for lane in 0 ..< 4 {
		for channel in 0 ..< 4 {
			byte_value := (sums[lane][channel] + taps_u / 2) / taps_u
			out[lane] |= byte_value << u32(channel * 8)
		}
	}
	return out
}

// SoA channels (B, G, R) to per-lane R,G,B vectors.
@(private = "file")
quad4_swizzle :: proc(levels: [3]simd.f32x4) -> [4]vmath.Vec3 {
	red := simd.to_array(levels[2])
	green := simd.to_array(levels[1])
	blue := simd.to_array(levels[0])
	out: [4]vmath.Vec3
	for lane in 0 ..< 4 {
		out[lane] = {red[lane], green[lane], blue[lane]}
	}
	return out
}
// Four-lane RGB trilinear with independently selected LODs, for
// roughness-prefiltered specular IBL where each fragment's roughness picks
// its own mip pair. Uniform LODs share one gather via the uniform path.
texture_sample_trilinear_rgb_quad4_per_lane_lod :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	lods: [4]f32,
) -> [4]vmath.Vec3 {
	if lods[0] == lods[1] && lods[0] == lods[2] && lods[0] == lods[3] {
		return texture_sample_trilinear_rgb_quad4_lod(tex, u, v, lods[0])
	}
	if tex.mag_filter == .Nearest || tex.min_filter != .Linear_Mipmap_Linear {
		out: [4]vmath.Vec3
		for lane in 0 ..< 4 {
			out[lane] = texture_sample_trilinear_rgb(tex, u[lane], v[lane], lods[lane])
		}
		return out
	}

	out: [4]vmath.Vec3
	for lane in 0 ..< 4 {
		clamped := clamp(lods[lane], 0, f32(len(tex.levels) - 1))
		low_level := int(cm.floor(clamped))
		high_level := min(low_level + 1, len(tex.levels) - 1)
		fraction := clamped - f32(low_level)
		low := sample_bilinear_rgb(tex, low_level, u[lane], v[lane])
		if low_level == high_level {
			out[lane] = {low[2], low[1], low[0]}
			continue
		}

		high := sample_bilinear_rgb(tex, high_level, u[lane], v[lane])
		mixed: [3]f32
		for channel in 0 ..< 3 {
			mixed[channel] = low[channel] + (high[channel] - low[channel]) * fraction
		}
		out[lane] = {mixed[2], mixed[1], mixed[0]}
	}
	return out
}
