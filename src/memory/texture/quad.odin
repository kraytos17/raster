package texture

import "base:intrinsics"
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

// Four-lane trilinear at an explicit LOD. Blends run wide in the texture's
// filter domain (bytes for Encoded_Bytes, linear light for sRGB). Returns what
// sample_trilinear packs, one vector per byte in texel order (B, G, R, A).
sample_trilinear_bytes4_lod :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	lod: f32,
	cache: ^Footprint_Cache = nil,
) -> [4]simd.f32x4 {
	scratch: Lookup = ---
	lookup := quad4_lookup(tex, u, v, lod, cache, &scratch)
	if lookup.use_nearest {
		packed: [4]u32
		for lane in 0 ..< 4 {
			packed[lane] = sample_trilinear(tex, u[lane], v[lane], lod)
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
			mixed[channel] = wide.trilinear_mix4(mixed[channel], high[channel], lookup.fraction)
		}
	}
	return quantize4(mixed, srgb)
}

// sample_trilinear_bytes4_lod, packed to 0xAARRGGBB.
sample_trilinear_quad4_lod :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	lod: f32,
	cache: ^Footprint_Cache = nil,
) -> [4]u32 {
	bytes := sample_trilinear_bytes4_lod(tex, u, v, lod, cache)
	packed: simd.i32x4
	#unroll for channel in 0 ..< 4 {
		packed |= simd.shl(simd.i32x4(bytes[channel]), simd.u32x4(u32(channel * 8)))
	}
	return transmute([4]u32)packed
}

@(private = "file")
U32x8 :: #simd[8]u32
@(private = "file")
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
	decode_srgb :: #force_inline proc(bytes: U32x8) -> F32x8 {
		b := simd.to_array(bytes)
		return {
			srgb_byte_to_linear(b[0]),
			srgb_byte_to_linear(b[1]),
			srgb_byte_to_linear(b[2]),
			srgb_byte_to_linear(b[3]),
			srgb_byte_to_linear(b[4]),
			srgb_byte_to_linear(b[5]),
			srgb_byte_to_linear(b[6]),
			srgb_byte_to_linear(b[7]),
		}
	}
	// byte / 255, bit for bit: the first product is exact and the second adds
	// what is missing, so only the sum rounds.
	unit :: #force_inline proc(byte: F32x8) -> F32x8 {
		return byte * F32x8(257.0 / 65536) + byte * F32x8(1.0 / (255.0 * 65536))
	}

	// One bounds check for all corners.
	texels := raw_data(mip.texels[:int(footprint.last) + 1])
	left, right := load(texels, footprint.left), load(texels, footprint.right)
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
sample_nearest4 :: proc(tex: ^Texture2D, level: int, u, v: [4]f32) -> [3]simd.f32x4 {
	blue, green, red: [4]f32
	for lane in 0 ..< 4 {
		texel := sample_nearest_linear(tex, u[lane], v[lane], level)
		blue[lane], green[lane], red[lane] = texel[0], texel[1], texel[2]
	}
	return {simd.from_array(blue), simd.from_array(green), simd.from_array(red)}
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
			bytes[channel] = encode_srgb_lanes(channels[channel])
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
// Mirrors the C++ span constructor's checks and their order.
init_authored :: proc(
	images: []Authored_Image,
	layout: Layout = .Tiled_4x4,
	color_space: Color_Space = .Encoded_Bytes,
	allocator := context.allocator,
) -> (
	tex: Texture2D,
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

// Texel offsets and blend fractions of a quad on one mip level. `left` and
// `right` hold the corners at x0 and x1: four lanes at y0, then four at y1.
// `last` is the highest offset.
Footprint :: struct {
	left, right: #simd[8]i32,
	fx, fy:      simd.f32x4,
	last:        u32,
}

// The filter plan of a quad and its footprints on the low and high level. The
// footprints are not set for nearest filters, nor the second one when both
// levels are the same.
Lookup :: struct {
	// What the rest depends on. The base size settles the size of every level.
	width, height:         int,
	lod:                   f32,
	layout:                Layout,
	wrap_s, wrap_t:        Wrap,
	mag_filter:            Filter,
	min_filter:            Min_Filter,
	u, v:                  [4]f32,
	use_nearest:           bool,
	low_level, high_level: int,
	fraction:              f32,
	footprints:            [2]Footprint,
}

// Shares work between textures of equal shape sampled for the same quad.
// Lookups through one cache may use different derivatives; the mip level is
// recomputed when they change. Zero widths mark empty entries.
Footprint_Cache :: struct {
	lookups:               [2]Lookup, // by width, so sizes a factor of two apart both stay
	lod_width, lod_height: int, // base size `lod` belongs to
	lod_derivatives:       Quad_Derivatives, // what `lod` was computed from
	lod:                   f32,
}

// mip_lod for this texture, computed once per base size and cache.
@(private = "file")
cached_mip_lod :: proc(
	tex: ^Texture2D,
	derivatives: Quad_Derivatives,
	cache: ^Footprint_Cache,
) -> f32 {
	width, height := tex.levels[0].width, tex.levels[0].height
	if cache == nil {
		return mip_lod(derivatives, width, height)
	}
	if cache.lod_width != width ||
	   cache.lod_height != height ||
	   cache.lod_derivatives != derivatives {
		cache.lod_width, cache.lod_height = width, height
		cache.lod_derivatives = derivatives
		cache.lod = mip_lod(derivatives, width, height)
	}
	return cache.lod
}

// Corner offsets, ordered as in Footprint, and blend fractions of a quad on one
// mip level.
@(private = "file")
quad4_corners :: proc(
	mip: ^Level,
	u, v: [4]f32,
	wrap_s, wrap_t: Wrap,
) -> (
	left, right: I32x8,
	fx, fy: simd.f32x4,
) {
	tiled := mip.layout == .Tiled_4x4
	tile_span := ((mip.width + 3) / 4) * 16
	both_repeat := wrap_s == .Repeat && wrap_t == .Repeat
	base_x, base_y: [4]i32
	if both_repeat {
		uv := wide.repeat4(simd.from_array(u))
		vv := wide.repeat4(simd.from_array(v))
		base_x, base_y, fx, fy = wide.bilinear_coordinates4(
			uv,
			vv,
			mip.width_f,
			mip.height_f,
		)

		x0 := simd.from_array(base_x)
		y0 := simd.from_array(base_y)
		x1, y1 := x0 + 1, y0 + 1
		outside :=
			simd.lanes_lt(x0, 0) |
			simd.lanes_lt(y0, 0) |
			simd.lanes_ge(x1, simd.i32x4(i32(mip.width))) |
			simd.lanes_ge(y1, simd.i32x4(i32(mip.height)))
		if tiled && simd.reduce_or(outside) == 0 {
			// No corner leaves the level, so nothing wraps: the tiled offsets
			// of layout_index, four lanes at a time.
			column :: #force_inline proc(x: simd.i32x4) -> simd.i32x4 {
				return simd.shl(simd.shr(x, 2), 4) + (x & 3)
			}
			row :: #force_inline proc(y, tile_span: simd.i32x4) -> simd.i32x4 {
				return simd.shr(y, 2) * tile_span + simd.shl(y & 3, 2)
			}
			span := simd.i32x4(i32(tile_span))
			column0, column1 := column(x0), column(x1)
			row0, row1 := row(y0, span), row(y1, span)
			upper0, upper1 := row0 + column0, row0 + column1
			lower0, lower1 := row1 + column0, row1 + column1
			left = simd.shuffle(upper0, lower0, 0, 1, 2, 3, 4, 5, 6, 7)
			right = simd.shuffle(upper1, lower1, 0, 1, 2, 3, 4, 5, 6, 7)
			return left, right, fx, fy
		}
	}

	lefts, rights: [8]i32
	fractions_x, fractions_y := simd.to_array(fx), simd.to_array(fy)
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
			x0, x1, fractions_x[lane] = wrap_axis(u[lane], wrap_s, mip.width, mip.width_f)
			y0, y1, fractions_y[lane] = wrap_axis(v[lane], wrap_t, mip.height, mip.height_f)
		}
		offsets: [4]int // (x0,y0), (x1,y0), (x0,y1), (x1,y1)
		if tiled {
			// Factored tiled offsets: per-axis tile math shared across
			// the corners sharing that row or column. Identical sums to
			// layout_index, without its per-texel tile multiply.
			x_o0 := (x0 / 4) * 16 + x0 % 4
			x_o1 := (x1 / 4) * 16 + x1 % 4
			y_o0 := (y0 / 4) * tile_span + (y0 % 4) * 4
			y_o1 := (y1 / 4) * tile_span + (y1 % 4) * 4
			offsets = {y_o0 + x_o0, y_o0 + x_o1, y_o1 + x_o0, y_o1 + x_o1}
		} else {
			offsets = {
				layout_index(mip.layout, mip.width, mip.height, y0, x0),
				layout_index(mip.layout, mip.width, mip.height, y0, x1),
				layout_index(mip.layout, mip.width, mip.height, y1, x0),
				layout_index(mip.layout, mip.width, mip.height, y1, x1),
			}
		}
		lefts[lane], rights[lane] = i32(offsets[0]), i32(offsets[1])
		lefts[lane + 4], rights[lane + 4] = i32(offsets[2]), i32(offsets[3])
	}
	return simd.from_array(lefts),
		simd.from_array(rights),
		simd.from_array(fractions_x),
		simd.from_array(fractions_y)
}

@(private = "file")
footprint_init :: proc(footprint: ^Footprint, tex: ^Texture2D, level: int, u, v: [4]f32) {
	left, right, fx, fy := quad4_corners(&tex.levels[level], u, v, tex.wrap_s, tex.wrap_t)
	footprint.left, footprint.right = left, right
	// A negative offset turns into a huge one.
	footprint.last = simd.reduce_max(simd.max(U32x8(left), U32x8(right)))
	footprint.fx, footprint.fy = fx, fy
}

@(private = "file")
lookup_init :: #force_inline proc(lookup: ^Lookup, tex: ^Texture2D, u, v: [4]f32, lod: f32) {
	lookup.use_nearest, lookup.low_level, lookup.high_level, lookup.fraction = filter_plan(
		tex,
		lod,
	)
	if lookup.use_nearest {
		return
	}
	footprint_init(&lookup.footprints[0], tex, lookup.low_level, u, v)
	if lookup.low_level != lookup.high_level {
		footprint_init(&lookup.footprints[1], tex, lookup.high_level, u, v)
	}
}

// The lookup of a quad in `tex`, taken from the cache when an equally shaped
// texture left it there. Without a cache it is built in `scratch`.
@(private = "file")
quad4_lookup :: #force_inline proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	lod: f32,
	cache: ^Footprint_Cache,
	scratch: ^Lookup,
) -> ^Lookup {
	if cache == nil {
		lookup_init(scratch, tex, u, v, lod)
		return scratch
	}

	base := &tex.levels[0]
	lookup := &cache.lookups[intrinsics.count_trailing_zeros(base.width) & 1]
	if lookup.width != base.width ||
	   lookup.height != base.height ||
	   lookup.lod != lod ||
	   lookup.layout != base.layout ||
	   lookup.wrap_s != tex.wrap_s ||
	   lookup.wrap_t != tex.wrap_t ||
	   lookup.mag_filter != tex.mag_filter ||
	   lookup.min_filter != tex.min_filter ||
	   lookup.u != u ||
	   lookup.v != v {
		lookup.width, lookup.height = base.width, base.height
		lookup.lod, lookup.layout = lod, base.layout
		lookup.wrap_s, lookup.wrap_t = tex.wrap_s, tex.wrap_t
		lookup.mag_filter, lookup.min_filter = tex.mag_filter, tex.min_filter
		lookup.u, lookup.v = u, v
		lookup_init(lookup, tex, u, v, lod)
	}
	return lookup
}

// One colour per lane of a quad: R, G and B vectors in linear light.
Rgb4 :: [3]simd.f32x4

// Four-lane RGB trilinear, linear light, uniform LOD. Lanes are independent,
// so the per-lane arithmetic is the SIMD arithmetic in the same order. Alpha
// is never sampled.
sample_trilinear_rgb4_lod :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	lod: f32,
	cache: ^Footprint_Cache = nil,
) -> Rgb4 {
	scratch: Lookup = ---
	lookup := quad4_lookup(tex, u, v, lod, cache, &scratch)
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
		wide.trilinear_mix4(low[2], high[2], lookup.fraction),
		wide.trilinear_mix4(low[1], high[1], lookup.fraction),
		wide.trilinear_mix4(low[0], high[0], lookup.fraction),
	}
}

// sample_trilinear_rgb4_lod with one R,G,B vector per lane.
sample_trilinear_rgb_quad4_lod :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	lod: f32,
	cache: ^Footprint_Cache = nil,
) -> [4]vmath.Vec3 {
	return rgb4_lanes(sample_trilinear_rgb4_lod(tex, u, v, lod, cache))
}

// One texel's colour in linear light, R,G,B order.
@(private)
texel_rgb :: proc(texel: u32, color_space: Color_Space) -> vmath.Vec3 {
	bytes := [3]u32{(texel >> 16) & 0xFF, (texel >> 8) & 0xFF, texel & 0xFF}
	color: vmath.Vec3
	for byte, channel in bytes {
		color[channel] = srgb_byte_to_linear(byte) if color_space == .Srgb else f32(byte) / 255
	}
	return color
}

// Four-lane RGB trilinear with anisotropic multi-tap sampling along the
// footprint major axis. Ineligible textures take the plain entry at the
// derivative LOD, bit-identical to the historical path.
sample_trilinear_rgb4 :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
	cache: ^Footprint_Cache = nil,
) -> Rgb4 {
	// Untextured materials bind a single white texel.
	base := &tex.levels[0]
	if base.width == 1 && base.height == 1 {
		color := texel_rgb(base.texels[0], tex.color_space)
		return {simd.f32x4(color.x), simd.f32x4(color.y), simd.f32x4(color.z)}
	}

	eligible, taps, lod_tap, major_duv := aniso_plan(tex, derivatives)
	if !eligible {
		return sample_trilinear_rgb4_lod(tex, u, v, cached_mip_lod(tex, derivatives, cache), cache)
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

		tap := sample_trilinear_rgb4_lod(tex, u_off, v_off, lod_tap, cache)
		for channel in 0 ..< 3 {
			sum[channel] += tap[channel]
		}
	}

	scale := simd.f32x4(1 / f32(taps))
	return {sum.r * scale, sum.g * scale, sum.b * scale}
}

// sample_trilinear_rgb4 with one R,G,B vector per lane.
sample_trilinear_rgb_quad4 :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
	cache: ^Footprint_Cache = nil,
) -> [4]vmath.Vec3 {
	return rgb4_lanes(sample_trilinear_rgb4(tex, u, v, derivatives, cache))
}

// Packed four-lane anisotropic variant. Byte-domain averaging is exact only
// for Encoded_Bytes textures; others fall back to the plain packed entry.
sample_trilinear_quad4 :: proc(
	tex: ^Texture2D,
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

@(private)
rgb4_lanes :: proc(colors: Rgb4) -> [4]vmath.Vec3 {
	red, green, blue := simd.to_array(colors.r), simd.to_array(colors.g), simd.to_array(colors.b)
	out: [4]vmath.Vec3
	for lane in 0 ..< 4 {
		out[lane] = {red[lane], green[lane], blue[lane]}
	}
	return out
}
