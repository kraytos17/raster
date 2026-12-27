package texture

import "base:intrinsics"
import cm "core:math"
import "core:simd"
import clr "src:color"
import "src:vmath"

@(private = "file")
aniso_plan :: proc(
	tex: ^Texture,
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

// Four-lane trilinear at explicit LODs, one per lane. Blends run wide in the texture's
// filter domain (bytes for Encoded_Bytes, linear light for sRGB). Returns what
// sample_trilinear packs, one vector per byte in texel order (B, G, R, A).
sample_trilinear_bytes4_lods :: proc(
	tex: ^Texture,
	u, v, lods: [4]f32,
	cache: ^Footprint_Cache = nil,
) -> [4]simd.f32x4 {
	scratch: Lookup = ---
	lookup := quad4_lookup(tex, u, v, lods, cache, &scratch)
	if lookup.use_nearest || lookup.split {
		packed: [4]u32
		for lane in 0 ..< 4 {
			packed[lane] = sample_trilinear(tex, u[lane], v[lane], lods[lane])
		}

		texels := simd.from_array(packed)
		bytes: [4]simd.f32x4
		#unroll for channel in 0 ..< 4 {
			byte := simd.shr(texels, simd.u32x4(u32(channel * 8))) & simd.u32x4(0xFF)
			bytes[channel] = simd.f32x4(simd.i32x4(byte))
		}
		return bytes
	}

	srgb := tex.color_space == .Srgb
	mixed := sample_bilinear4(&tex.levels[lookup.low_level], &lookup.footprints[0], srgb, 4)
	if lookup.low_level != lookup.high_level {
		high := sample_bilinear4(&tex.levels[lookup.high_level], &lookup.footprints[1], srgb, 4)
		#unroll for channel in 0 ..< 4 {
			mixed[channel] = mix_levels(mixed[channel], high[channel], lookup.fraction)
		}
	}
	return quantize4(mixed, srgb)
}

// The blend of two levels. A fraction of 1 is the high level exactly, which the
// sum may miss by a rounding.
@(private = "file")
mix_levels :: #force_inline proc(low, high, fraction: simd.f32x4) -> simd.f32x4 {
	mixed := low + (high - low) * fraction
	return simd.select(simd.lanes_eq(fraction, simd.f32x4(1)), high, mixed)
}

// sample_trilinear_bytes4_lods, packed to 0xAARRGGBB, at one LOD.
sample_trilinear_quad4_lod :: proc(
	tex: ^Texture,
	u, v: [4]f32,
	lod: f32,
	cache: ^Footprint_Cache = nil,
) -> [4]u32 {
	return sample_trilinear_quad4_lods(tex, u, v, lod, cache)
}

@(private = "file")
sample_trilinear_quad4_lods :: proc(
	tex: ^Texture,
	u, v, lods: [4]f32,
	cache: ^Footprint_Cache,
) -> [4]u32 {
	bytes := sample_trilinear_bytes4_lods(tex, u, v, lods, cache)
	packed: simd.i32x4
	#unroll for channel in 0 ..< 4 {
		packed |= simd.shl(simd.i32x4(bytes[channel]), simd.u32x4(u32(channel * 8)))
	}
	return transmute([4]u32)packed
}

@(private)
U32x8 :: #simd[8]u32

@(private)
I32x8 :: #simd[8]i32

@(private = "file")
F32x8 :: #simd[8]f32

// Four-lane bilinear at one mip level, one vector per channel in texel order
// (B, G, R, A). Three channels are in linear light. Four, for packed results,
// are in the texture's filter domain: raw bytes for Encoded_Bytes, linear light
// with alpha 0 to 1 for sRGB. Operations keep the order of the scalar path.
@(private = "file")
sample_bilinear4 :: #force_inline proc(
	mip: ^Level,
	footprint: ^Footprint,
	srgb: bool,
	$CHANNELS: int,
) -> (
	blended: [CHANNELS]simd.f32x4,
) {
	load :: #force_inline proc(texels: [^]u32, offsets: I32x8) -> U32x8 {
		o := simd.to_array(offsets)
		return {
			texels[o[0]],
			texels[o[1]],
			texels[o[2]],
			texels[o[3]],
			texels[o[4]],
			texels[o[5]],
			texels[o[6]],
			texels[o[7]],
		}
	}

	// From three bytes to a texel. What a load has too much is the next texel's blue.
	load_packed :: #force_inline proc(texels: [^]u32, offsets: I32x8) -> U32x8 {
		at :: #force_inline proc(texels: [^]u32, offset: i32) -> u32 {
			return intrinsics.unaligned_load((^u32)(([^]u8)(texels)[offset:]))
		}

		o := simd.to_array(offsets + offsets + offsets)
		loaded := U32x8 {
			at(texels, o[0]),
			at(texels, o[1]),
			at(texels, o[2]),
			at(texels, o[3]),
			at(texels, o[4]),
			at(texels, o[5]),
			at(texels, o[6]),
			at(texels, o[7]),
		}
		return loaded | U32x8(0xFF00_0000)
	}

	decode_srgb :: #force_inline proc(bytes: U32x8) -> F32x8 {
		b := simd.to_array(bytes)
		return {
			clr.byte_to_linear(b[0]),
			clr.byte_to_linear(b[1]),
			clr.byte_to_linear(b[2]),
			clr.byte_to_linear(b[3]),
			clr.byte_to_linear(b[4]),
			clr.byte_to_linear(b[5]),
			clr.byte_to_linear(b[6]),
			clr.byte_to_linear(b[7]),
		}
	}

	// byte / 255, bit for bit: the first product is exact and the second adds
	// what is missing, so only the sum rounds.
	unit :: #force_inline proc(byte: F32x8) -> F32x8 {
		return byte * F32x8(257.0 / 65536) + byte * F32x8(1.0 / (255.0 * 65536))
	}

	// One bounds check for all corners.
	texels := raw_data(mip.texels[:(int(footprint.last) * int(mip.stride) + 7) / 4])
	left, right: U32x8 = ---, ---
	if mip.stride == 4 {
		left, right = load(texels, footprint.left), load(texels, footprint.right)
	} else {
		left, right = load_packed(texels, footprint.left), load_packed(texels, footprint.right)
	}

	right_weight := simd.shuffle(footprint.fx, footprint.fx, 0, 1, 2, 3, 0, 1, 2, 3)
	left_weight := 1 - right_weight
	upper_weight := 1 - footprint.fy
	#unroll for channel in 0 ..< CHANNELS {
		shift := U32x8(u32(channel * 8))
		left_bytes := simd.shr(left, shift) & U32x8(0xFF)
		right_bytes := simd.shr(right, shift) & U32x8(0xFF)
		left_value, right_value: F32x8
		if srgb && channel < 3 {
			left_value, right_value = decode_srgb(left_bytes), decode_srgb(right_bytes)
		} else {
			left_value, right_value = F32x8(I32x8(left_bytes)), F32x8(I32x8(right_bytes))
			if srgb || CHANNELS == 3 {
				left_value, right_value = unit(left_value), unit(right_value)
			}
		}

		rows := left_value * left_weight + right_value * right_weight
		upper := simd.shuffle(rows, rows, 0, 1, 2, 3)
		lower := simd.shuffle(rows, rows, 4, 5, 6, 7)
		blended[channel] = upper * upper_weight + lower * footprint.fy
	}
	return blended
}

// Nearest texels of a quad at one mip level: B, G and R in linear light.
@(private = "file")
sample_nearest4 :: proc(tex: ^Texture, level: int, u, v: [4]f32) -> [3]simd.f32x4 {
	mip := &tex.levels[level]
	LAST :: simd.f32x4(0.99999994) // the highest coordinate inside the level

	column := simd.clamp(fold(simd.from_array(u), tex.wrap_s), simd.f32x4(0), LAST)
	row := simd.clamp(fold(simd.from_array(v), tex.wrap_t), simd.f32x4(0), LAST)
	x := simd.i32x4(column * simd.f32x4(mip.width_f))
	y := simd.i32x4(row * simd.f32x4(mip.height_f))
	offsets: [4]i32 = ---
	if mip.layout == .Tiled_4x4 {
		span := simd.i32x4(i32((mip.width + 3) / 4 * 16))
		offsets = simd.to_array(tiled_row(y, span) + tiled_column(x))
	} else {
		xs, ys := simd.to_array(x), simd.to_array(y)
		for &offset, lane in offsets {
			offset = i32(
				layout_index(mip.layout, mip.width, mip.height, int(ys[lane]), int(xs[lane])),
			)
		}
	}

	texels := simd.u32x4 {
		texel(mip, int(offsets[0])),
		texel(mip, int(offsets[1])),
		texel(mip, int(offsets[2])),
		texel(mip, int(offsets[3])),
	}

	colors: [3]simd.f32x4
	#unroll for channel in 0 ..< 3 {
		bytes := simd.shr(texels, simd.u32x4(u32(channel * 8))) & simd.u32x4(0xFF)
		if tex.color_space == .Srgb {
			b := simd.to_array(bytes)
			colors[channel] = {
				clr.byte_to_linear(b[0]),
				clr.byte_to_linear(b[1]),
				clr.byte_to_linear(b[2]),
				clr.byte_to_linear(b[3]),
			}
		} else {
			colors[channel] = simd.f32x4(simd.i32x4(bytes)) / simd.f32x4(255)
		}
	}
	return colors
}

// Filtered channels to bytes, rounded half up: sRGB colours go through the
// linear-to-sRGB curve, the others are bytes already.
@(private = "file")
quantize4 :: #force_inline proc(channels: [4]simd.f32x4, srgb: bool) -> (bytes: [4]simd.f32x4) {
	round :: #force_inline proc(x: simd.f32x4) -> simd.f32x4 {
		return simd.f32x4(simd.i32x4(x + 0.5) & 0xFF)
	}

	if srgb {
		#unroll for channel in 0 ..< 3 {
			bytes[channel] = clr.encode_lanes(channels[channel])
		}
		bytes[3] = round(channels[3] * 255)
	} else {
		#unroll for channel in 0 ..< 4 {
			bytes[channel] = round(channels[channel])
		}
	}
	return bytes
}

// One authored mip image (row-major, native 0xAARRGGBB).
Authored_Image :: struct {
	width, height: int,
	pixels:        []u32,
}

// Builds a texture from an authored mip chain (offline convolved irradiance,
// prefiltered environment). Levels are taken as-is, never regenerated. The
// chain must start at the given size, halve down to 1x1, and end there.
init_authored :: proc(
	images: []Authored_Image,
	layout: Layout = .Tiled_4x4,
	color_space: Color_Space = .Encoded_Bytes,
	allocator := context.allocator,
) -> (
	tex: Texture,
	err: Error,
) {
	if len(images) == 0 {
		return {}, .Authored_Chain_Empty
	}

	tex.color_space = color_space
	tex.allocator = allocator
	tex.levels = make([dynamic]Level, 0, len(images), allocator)
	expected_width := images[0].width
	expected_height := images[0].height
	for index in 0 ..< len(images) {
		image := images[index]
		if index != 0 && images[index - 1].width == 1 && images[index - 1].height == 1 {
			destroy(&tex)
			return {}, .Authored_Trailing_Levels
		}
		if image.width <= 0 ||
		   image.height <= 0 ||
		   image.width != expected_width ||
		   image.height != expected_height ||
		   len(image.pixels) != image.width * image.height {
			destroy(&tex)
			return {}, .Authored_Dimensions
		}

		level, level_err := make_level(image.width, image.height, layout, allocator)
		if level_err != .None {
			destroy(&tex)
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
		destroy(&tex)
		return {}, .Authored_Chain_Incomplete
	}
	return tex, .None
}

// One colour per lane of a quad: R, G and B vectors in linear light.
Rgb4 :: [3]simd.f32x4

// Four-lane RGB trilinear, linear light, at one LOD per lane. Lanes are
// independent, so the per-lane arithmetic is the SIMD arithmetic in the same
// order. Alpha is never sampled.
sample_trilinear_rgb4_lods :: proc(
	tex: ^Texture,
	u, v, lods: [4]f32,
	cache: ^Footprint_Cache = nil,
) -> Rgb4 {
	scratch: Lookup = ---
	lookup := quad4_lookup(tex, u, v, lods, cache, &scratch)
	if lookup.split {
		return sample_split_rgb4(tex, u, v, lods)
	}

	srgb := tex.color_space == .Srgb
	low, high: [3]simd.f32x4
	if lookup.use_nearest {
		low = sample_nearest4(tex, lookup.low_level, u, v)
	} else {
		low = sample_bilinear4(&tex.levels[lookup.low_level], &lookup.footprints[0], srgb, 3)
	}
	if lookup.low_level == lookup.high_level {
		return {low[2], low[1], low[0]}
	}
	if lookup.use_nearest {
		high = sample_nearest4(tex, lookup.high_level, u, v)
	} else {
		high = sample_bilinear4(&tex.levels[lookup.high_level], &lookup.footprints[1], srgb, 3)
	}
	return {
		mix_levels(low[2], high[2], lookup.fraction),
		mix_levels(low[1], high[1], lookup.fraction),
		mix_levels(low[0], high[0], lookup.fraction),
	}
}

// One lookup for each different LOD of the lanes.
@(private = "file")
sample_split_rgb4 :: #force_no_inline proc(tex: ^Texture, u, v, lods: [4]f32) -> (color: Rgb4) {
	wanted := simd.from_array(lods)
	for lod, lane in lods {
		if lane > 0 &&
		   (lod == lods[0] || lane > 1 && lod == lods[1] || lane > 2 && lod == lods[2]) {
			continue
		}

		one := sample_trilinear_rgb4_lods(tex, u, v, lod)
		mine := simd.lanes_eq(wanted, simd.f32x4(lod))
		for c in 0 ..< 3 {
			color[c] = simd.select(mine, one[c], color[c])
		}
	}
	return color
}

// sample_trilinear_rgb4_lods at one LOD, with one R,G,B vector per lane.
sample_trilinear_rgb_quad4_lod :: proc(
	tex: ^Texture,
	u, v: [4]f32,
	lod: f32,
	cache: ^Footprint_Cache = nil,
) -> [4]vmath.Vec3 {
	return rgb4_lanes(sample_trilinear_rgb4_lods(tex, u, v, lod, cache))
}

// One texel's colour in linear light, R,G,B order.
texel_rgb :: proc(texel: u32, color_space: Color_Space) -> vmath.Vec3 {
	bytes := [3]u32{(texel >> 16) & 0xFF, (texel >> 8) & 0xFF, texel & 0xFF}
	color: vmath.Vec3
	for byte, channel in bytes {
		color[channel] = clr.byte_to_linear(byte) if color_space == .Srgb else f32(byte) / 255
	}
	return color
}

// Four-lane RGB trilinear with anisotropic multi-tap sampling along the
// footprint major axis. Ineligible textures take the plain entry at the
// derivative LOD.
sample_trilinear_rgb4 :: proc(
	tex: ^Texture,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
	cache: ^Footprint_Cache = nil,
) -> Rgb4 {
	// Untextured materials bind a single white texel.
	base := &tex.levels[0]
	if base.width == 1 && base.height == 1 {
		color := texel_rgb(texel(base, 0), tex.color_space)
		return {simd.f32x4(color.x), simd.f32x4(color.y), simd.f32x4(color.z)}
	}

	eligible, taps, lod_tap, major_duv := aniso_plan(tex, derivatives)
	if !eligible {
		return sample_trilinear_rgb4_lods(
			tex,
			u,
			v,
			cached_mip_lod(tex, derivatives, cache),
			cache,
		)
	}

	sum: Rgb4
	for i in 0 ..< taps {
		t := (f32(i) + 0.5) / f32(taps) - 0.5
		off := major_duv * t
		u_off: [4]f32
		v_off: [4]f32
		for lane in 0 ..< 4 {
			u_off[lane] = u[lane] + off.x
			v_off[lane] = v[lane] + off.y
		}

		tap := sample_trilinear_rgb4_lods(tex, u_off, v_off, lod_tap, cache)
		for channel in 0 ..< 3 {
			sum[channel] += tap[channel]
		}
	}

	scale := simd.f32x4(1 / f32(taps))
	return {sum.r * scale, sum.g * scale, sum.b * scale}
}

// sample_trilinear_rgb4 for a quad that several triangles share: each lane gets
// what its own triangle's derivatives give.
sample_trilinear_rgb4_mixed :: proc(
	tex: ^Texture,
	u, v: [4]f32,
	derivatives: ^Lane_Derivatives,
	cache: ^Footprint_Cache,
) -> (
	color: Rgb4,
) {
	base := &tex.levels[0]
	if tex.anisotropy <= 1 && (base.width > 1 || base.height > 1) {
		return sample_trilinear_rgb4_lods(tex, u, v, lane_mip_lods(tex, derivatives, cache), cache)
	}
	for set in 0 ..< derivatives.count {
		one := sample_trilinear_rgb4(tex, u, v, derivatives.sets[set])
		mine := lanes_of(derivatives, set)
		for c in 0 ..< 3 {
			color[c] = simd.select(mine, one[c], color[c])
		}
	}
	return color
}

@(private = "file")
lanes_of :: proc(derivatives: ^Lane_Derivatives, set: int) -> simd.u32x4 {
	mask: [4]u32
	for of, lane in derivatives.of {
		mask[lane] = max(u32) if of == set else 0
	}
	return simd.from_array(mask)
}

// sample_trilinear_rgb4 with one R,G,B vector per lane.
sample_trilinear_rgb_quad4 :: proc(
	tex: ^Texture,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
	cache: ^Footprint_Cache = nil,
) -> [4]vmath.Vec3 {
	return rgb4_lanes(sample_trilinear_rgb4(tex, u, v, derivatives, cache))
}

// Packed four-lane anisotropic variant. Byte-domain averaging is exact only
// for Encoded_Bytes textures; others fall back to the plain packed entry.
sample_trilinear_quad4 :: proc(
	tex: ^Texture,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
	cache: ^Footprint_Cache = nil,
) -> [4]u32 {
	eligible, taps, lod_tap, major_duv := aniso_plan(tex, derivatives)
	if !eligible || tex.color_space != .Encoded_Bytes {
		return sample_trilinear_quad4_lod(
			tex,
			u,
			v,
			cached_mip_lod(tex, derivatives, cache),
			cache,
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

		s := sample_trilinear_quad4_lod(tex, u_off, v_off, lod_tap, cache)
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


// sample_trilinear_quad4 for a quad that several triangles share.
sample_trilinear_quad4_mixed :: proc(
	tex: ^Texture,
	u, v: [4]f32,
	derivatives: ^Lane_Derivatives,
	cache: ^Footprint_Cache,
) -> (
	texels: [4]u32,
) {
	if tex.anisotropy <= 1 {
		lods := lane_mip_lods(tex, derivatives, cache)
		return sample_trilinear_quad4_lods(tex, u, v, lods, cache)
	}
	for set in 0 ..< derivatives.count {
		one := sample_trilinear_quad4(tex, u, v, derivatives.sets[set])
		for of, lane in derivatives.of {
			if of == set {
				texels[lane] = one[lane]
			}
		}
	}
	return texels
}

rgb4_lanes :: proc(colors: Rgb4) -> [4]vmath.Vec3 {
	red, green, blue := simd.to_array(colors.r), simd.to_array(colors.g), simd.to_array(colors.b)
	out: [4]vmath.Vec3
	for lane in 0 ..< 4 {
		out[lane] = {red[lane], green[lane], blue[lane]}
	}
	return out
}
