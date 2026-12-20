package memory

import cm "core:math"
import "core:math/bits"
import "core:mem"
import simd "core:simd"
import "src:vmath"
import "src:wide"

Texture_Layout :: enum u8 {
	Row_Major,
	Tiled_4x4, // 4x4 tiles, row-major tiles, row-major within a tile
	Morton, // Z-order over the padded square
}

Texture_Color_Space :: enum u8 {
	Encoded_Bytes, // historical byte-domain filtering
	Srgb, // decode RGB to linear before filtering; alpha stays linear
}

Texture_Error :: enum {
	None,
	Invalid_Dimensions,
	Pixel_Count_Mismatch,
	Empty_Mip_Chain,
	Out_Of_Memory,
	Authored_Chain_Empty,
	Authored_Trailing_Levels,
	Authored_Dimensions,
	Authored_Chain_Incomplete,
}

Texture_Level :: struct {
	width, height: int,
	layout:        Texture_Layout,
	texels:        []u32,
	width_f:       f32,
	height_f:      f32,
}

Texture_Wrap :: enum u8 {
	Repeat, // zero value: every existing texture
	Clamp_To_Edge,
	Mirrored_Repeat,
}

Texture_Filter :: enum u8 {
	Linear, // zero value: magFilter 9729
	Nearest, // magFilter 9728
}

Texture_Min_Filter :: enum u8 {
	Linear_Mipmap_Linear, // zero value: minFilter 9987
	Nearest, // 9728
	Linear, // 9729
	Nearest_Mipmap_Nearest, // 9984
	Nearest_Mipmap_Linear, // 9985
	Linear_Mipmap_Nearest, // 9986
}

Texture2D :: struct {
	levels:      [dynamic]Texture_Level,
	color_space: Texture_Color_Space,
	wrap_s:      Texture_Wrap,
	wrap_t:      Texture_Wrap,
	mag_filter:  Texture_Filter,
	min_filter:  Texture_Min_Filter,
	anisotropy:  f32,
	allocator:   mem.Allocator,
}

// Exact sRGB EOTF used as the source for the byte LUT below.
srgb_to_linear :: proc(encoded: f32) -> f32 {
	value := clamp(encoded, 0, 1)
	if value <= 0.04045 {
		return value / 12.92
	}
	return cm.pow((value + 0.055) / 1.055, 2.4)
}

linear_to_srgb :: proc(linear: f32) -> f32 {
	value := clamp(linear, 0, 1)
	if value == 0 || value == 1 {
		return value
	}
	if value <= 0.0031308 {
		return value * 12.92
	}
	return 1.055 * cm.pow(value, 1 / 2.4) - 0.055
}

@(private = "file")
srgb_byte_table: [256]f32

@(init, private)
init_srgb_byte_table :: proc "contextless" () {
	context = {}
	for index in 0 ..< 256 {
		srgb_byte_table[index] = srgb_to_linear(f32(index) / 255)
	}
}

srgb_byte_to_linear :: proc(byte: u32) -> f32 {
	return srgb_byte_table[byte & 0xFF]
}

// Round-half-up for non-negative values in [0, 255].
quantize_channel :: proc(value: f32) -> u32 {
	return u32(value + 0.5)
}

// Packs four channels (B, G, R, A order) into 0xAARRGGBB, one rounding each.
pack_channels :: proc(channels: [4]f32) -> u32 {
	result: u32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		result |= (quantize_channel(channels[channel]) & 0xFF) << shift
	}
	return result
}

// Index of (row, col) in a `width` x `height` level stored with `layout`.
layout_index :: proc(layout: Texture_Layout, width, height, row, col: int) -> int {
	switch layout {
	case .Row_Major:
		return row * width + col
	case .Tiled_4x4:
		tiles_x := (width + 3) / 4
		tile := (row / 4) * tiles_x + col / 4
		in_tile := (row % 4) * 4 + col % 4
		return tile * 16 + in_tile
	case .Morton:
		side := morton_padded_side(width, height)
		bit_count := bits.len(uint(side - 1))
		morton := 0
		for bit in 0 ..< bit_count {
			morton |= ((col >> uint(bit)) & 1) << uint(2 * bit)
			morton |= ((row >> uint(bit)) & 1) << uint(2 * bit + 1)
		}
		return morton
	}
	return 0
}

@(private = "file")
morton_padded_side :: proc(width, height: int) -> int {
	// std::bit_ceil(max(width, height)) for width, height >= 1.
	return 1 << uint(bits.len(uint(max(width, height) - 1)))
}

// Texels a level occupies in memory for `layout`.
layout_span :: proc(layout: Texture_Layout, width, height: int) -> int {
	switch layout {
	case .Row_Major:
		return width * height
	case .Tiled_4x4:
		return ((width + 3) / 4) * ((height + 3) / 4) * 16
	case .Morton:
		side := morton_padded_side(width, height)
		return side * side
	}
	return 0
}

@(private = "file")
make_level :: proc(
	width, height: int,
	layout: Texture_Layout,
	allocator: mem.Allocator,
) -> (
	level: Texture_Level,
	err: Texture_Error,
) {
	span := layout_span(layout, width, height)
	texels, alloc_err := make([]u32, span, allocator)
	if alloc_err != nil {
		return {}, .Out_Of_Memory
	}
	return Texture_Level {
			width = width,
			height = height,
			layout = layout,
			texels = texels,
			width_f = f32(width),
			height_f = f32(height),
		},
		.None
}

// Builds a texture from row-major pixels, then generates a box-filtered mip
// chain down to 1x1 (linear-light averaging for sRGB textures).
texture_init :: proc(
	width, height: int,
	pixels: []u32,
	layout: Texture_Layout = .Row_Major,
	color_space: Texture_Color_Space = .Encoded_Bytes,
	allocator := context.allocator,
) -> (
	tex: Texture2D,
	err: Texture_Error,
) {
	if width <= 0 || height <= 0 {
		return {}, .Invalid_Dimensions
	}
	if len(pixels) != width * height {
		return {}, .Pixel_Count_Mismatch
	}

	tex.color_space = color_space
	tex.allocator = allocator
	tex.levels = make([dynamic]Texture_Level, 0, 1, allocator)
	base, base_err := make_level(width, height, layout, allocator)
	if base_err != .None {
		texture_destroy(&tex)
		return {}, base_err
	}

	append(&tex.levels, base)
	for row in 0 ..< height {
		for col in 0 ..< width {
			base.texels[layout_index(layout, width, height, row, col)] = pixels[row * width + col]
		}
	}
	if mip_err := build_mips(&tex); mip_err != .None {
		texture_destroy(&tex)
		return {}, mip_err
	}
	return tex, .None
}

texture_destroy :: proc(tex: ^Texture2D) {
	for &level in tex.levels {
		delete(level.texels, tex.allocator)
	}

	delete(tex.levels)
	tex.levels = nil
}

texture_level_count :: proc(tex: ^Texture2D) -> int {
	return len(tex.levels)
}

@(private = "file")
clamp_level :: proc(tex: ^Texture2D, level: int) -> int {
	return min(level, len(tex.levels) - 1)
}

@(private = "file")
build_mips :: proc(tex: ^Texture2D) -> Texture_Error {
	srgb := tex.color_space == .Srgb
	for {
		source := tex.levels[len(tex.levels) - 1]
		if source.width <= 1 && source.height <= 1 {
			break
		}

		next_width := max((source.width + 1) / 2, 1)
		next_height := max((source.height + 1) / 2, 1)
		dst, dest_err := make_level(next_width, next_height, source.layout, tex.allocator)
		if dest_err != .None {
			return dest_err
		}
		for y in 0 ..< next_height {
			for x in 0 ..< next_width {
				sums: [4]u32
				linear_sums: [4]f32
				sample_count: u32
				for dy in 0 ..< 2 {
					for dx in 0 ..< 2 {
						source_x := min(x * 2 + dx, source.width - 1)
						source_y := min(y * 2 + dy, source.height - 1)
						texel :=
							source.texels[layout_index(source.layout, source.width, source.height, source_y, source_x)]
						for channel in 0 ..< 4 {
							shift := u32(channel * 8)
							byte := (texel >> shift) & 0xFF
							sums[channel] += byte
							value := f32(byte)
							if srgb && channel < 3 {
								value = srgb_byte_to_linear(byte)
							}
							linear_sums[channel] += value
						}
						sample_count += 1
					}
				}

				result: u32
				if srgb {
					averaged: [4]f32
					for channel in 0 ..< 4 {
						if channel < 3 {
							averaged[channel] = linear_sums[channel] / f32(sample_count)
						} else {
							averaged[channel] = f32(sums[channel]) / f32(sample_count) / 255
						}
					}
					for channel in 0 ..< 3 {
						averaged[channel] = linear_to_srgb(averaged[channel]) * 255
					}

					averaged[3] *= 255
					result = pack_channels(averaged)
				} else {
					for channel in 0 ..< 4 {
						shift := u32(channel * 8)
						result |= ((sums[channel] / sample_count) & 0xFF) << shift
					}
				}
				dst.texels[layout_index(dst.layout, next_width, next_height, y, x)] = result
			}
		}
		append(&tex.levels, dst)
	}
	return .None
}

// Fold a coordinate into [0, 1) under a wrap mode (nearest sampling).
@(private = "file")
wrap_unit :: proc(coordinate: f32, mode: Texture_Wrap) -> f32 {
	folded: f32
	switch mode {
	case .Repeat:
		folded = coordinate - cm.floor(coordinate)
	case .Clamp_To_Edge:
		folded = coordinate
	case .Mirrored_Repeat:
		period := coordinate - 2 * cm.floor(coordinate * 0.5) // [0, 2)
		folded = period <= 1 ? period : 2 - period
	}
	return clamp(folded, 0, 0.99999994)
}

// Nearest texel under the texture's wrap modes (the level chosen by clamping).
texture_sample_nearest :: proc(tex: ^Texture2D, u, v: f32, mip_level := 0) -> u32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	x := int(wrap_unit(u, tex.wrap_s) * mip.width_f)
	y := int(wrap_unit(v, tex.wrap_t) * mip.height_f)
	return mip.texels[layout_index(mip.layout, mip.width, mip.height, y, x)]
}

// Two texel indices and the blend fraction along one axis for bilinear
// filtering under a wrap mode. Repeat is exactly the legacy arithmetic.
@(private = "file")
wrap_axis :: proc(
	coordinate: f32,
	mode: Texture_Wrap,
	extent: int,
	extent_f: f32,
) -> (
	index0, index1: int,
	fraction: f32,
) {
	switch mode {
	case .Repeat:
		wrapped := coordinate - cm.floor(coordinate)
		texel := wrapped * extent_f - 0.5
		floored := cm.floor(texel)
		base := i32(floored)
		fraction = texel - floored
		signed := i32(extent)
		// base is in [-1, extent - 1], so each wrap needs one side only.
		index0 = int(base < 0 ? base + signed : base)
		next := base + 1
		index1 = int(next >= signed ? next - signed : next)
	case .Clamp_To_Edge, .Mirrored_Repeat:
		folded: f32
		if mode == .Clamp_To_Edge {
			folded = clamp(coordinate, 0, 1)
		} else {
			period := coordinate - 2 * cm.floor(coordinate * 0.5) // [0, 2)
			folded = period <= 1 ? period : 2 - period
		}

		texel := folded * extent_f - 0.5
		floored := cm.floor(texel)
		base := i32(floored)
		fraction = texel - floored
		last := i32(extent) - 1
		index0 = int(max(base, 0))
		index1 = int(min(base + 1, last))
	}
	return
}

// Four corner texels and fractions for bilinear filtering, wrapping at the
// edges. Corner order: (x0,y0), (x1,y0), (x0,y1), (x1,y1).
@(private = "file")
bilinear_corners :: proc(
	mip: Texture_Level,
	u, v: f32,
	wrap_s, wrap_t: Texture_Wrap,
) -> (
	corners: [4]u32,
	fraction_x, fraction_y: f32,
) {
	x0, x1: int
	y0, y1: int
	x0, x1, fraction_x = wrap_axis(u, wrap_s, mip.width, mip.width_f)
	y0, y1, fraction_y = wrap_axis(v, wrap_t, mip.height, mip.height_f)
	corners[0] = mip.texels[layout_index(mip.layout, mip.width, mip.height, y0, x0)]
	corners[1] = mip.texels[layout_index(mip.layout, mip.width, mip.height, y0, x1)]
	corners[2] = mip.texels[layout_index(mip.layout, mip.width, mip.height, y1, x0)]
	corners[3] = mip.texels[layout_index(mip.layout, mip.width, mip.height, y1, x1)]
	return
}

// Bilinear in byte units, one rounding per channel at pack time.
@(private = "file")
sample_bilinear_channels :: proc(tex: ^Texture2D, u, v: f32, mip_level: int) -> [4]f32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	corners, fx, fy := bilinear_corners(mip, u, v, tex.wrap_s, tex.wrap_t)
	wx0 := 1 - fx
	wy0 := 1 - fy
	result: [4]f32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		v00 := f32((corners[0] >> shift) & 0xFF)
		v10 := f32((corners[1] >> shift) & 0xFF)
		v01 := f32((corners[2] >> shift) & 0xFF)
		v11 := f32((corners[3] >> shift) & 0xFF)
		result[channel] = (v00 * wx0 + v10 * fx) * wy0 + (v01 * wx0 + v11 * fx) * fy
	}
	return result
}

// Bilinear in linear units for sRGB textures (RGB decoded, alpha /255).
@(private = "file")
sample_bilinear_linear :: proc(tex: ^Texture2D, u, v: f32, mip_level: int) -> [4]f32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	corners, fx, fy := bilinear_corners(mip, u, v, tex.wrap_s, tex.wrap_t)
	wx0 := 1 - fx
	wy0 := 1 - fy
	srgb := tex.color_space == .Srgb
	decode :: proc(texel: u32, channel: int, srgb: bool) -> f32 {
		shift := u32(channel * 8)
		if srgb && channel < 3 {
			return srgb_byte_to_linear((texel >> shift) & 0xFF)
		}
		return f32((texel >> shift) & 0xFF) / 255
	}

	result: [4]f32
	for channel in 0 ..< 4 {
		v00 := decode(corners[0], channel, srgb)
		v10 := decode(corners[1], channel, srgb)
		v01 := decode(corners[2], channel, srgb)
		v11 := decode(corners[3], channel, srgb)
		result[channel] = (v00 * wx0 + v10 * fx) * wy0 + (v01 * wx0 + v11 * fx) * fy
	}
	return result
}

// Nearest in byte units, one texel per the wrap_unit selection.
@(private = "file")
sample_nearest_channels :: proc(tex: ^Texture2D, u, v: f32, mip_level: int) -> [4]f32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	x := int(wrap_unit(u, tex.wrap_s) * mip.width_f)
	y := int(wrap_unit(v, tex.wrap_t) * mip.height_f)
	texel := mip.texels[layout_index(mip.layout, mip.width, mip.height, y, x)]
	result: [4]f32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		result[channel] = f32((texel >> shift) & 0xFF)
	}
	return result
}

// Nearest in linear units for sRGB textures (RGB decoded, alpha /255).
@(private = "file")
sample_nearest_linear :: proc(tex: ^Texture2D, u, v: f32, mip_level: int) -> [4]f32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	x := int(wrap_unit(u, tex.wrap_s) * mip.width_f)
	y := int(wrap_unit(v, tex.wrap_t) * mip.height_f)
	texel := mip.texels[layout_index(mip.layout, mip.width, mip.height, y, x)]
	srgb := tex.color_space == .Srgb
	result: [4]f32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		if srgb && channel < 3 {
			result[channel] = srgb_byte_to_linear((texel >> shift) & 0xFF)
		} else {
			result[channel] = f32((texel >> shift) & 0xFF) / 255
		}
	}
	return result
}

// Nearest RGB for one lane, linear light, BGR order like sample_bilinear_rgb.
@(private = "file")
sample_nearest_rgb :: proc(tex: ^Texture2D, mip_index: int, u, v: f32) -> [3]f32 {
	mip := tex.levels[mip_index]
	x := int(wrap_unit(u, tex.wrap_s) * mip.width_f)
	y := int(wrap_unit(v, tex.wrap_t) * mip.height_f)
	texel := mip.texels[layout_index(mip.layout, mip.width, mip.height, y, x)]
	srgb := tex.color_space == .Srgb
	result: [3]f32
	for channel in 0 ..< 3 {
		shift := u32(channel * 8)
		if srgb {
			result[channel] = srgb_byte_to_linear((texel >> shift) & 0xFF)
		} else {
			result[channel] = f32((texel >> shift) & 0xFF) / 255
		}
	}
	return result
}

// Filter dispatch plan for one LOD: nearest vs bilinear sampling, the level
// pair to blend, and the blend fraction. Default filters reproduce the
// legacy trilinear computation exactly.
@(private = "file")
filter_plan :: proc(
	tex: ^Texture2D,
	lod: f32,
) -> (
	use_nearest: bool,
	low_level, high_level: int,
	fraction: f32,
) {
	top_i := len(tex.levels) - 1
	clamped := clamp(lod, 0, f32(top_i))
	if clamped <= 0 && tex.mag_filter == .Nearest {
		return true, 0, 0, 0
	}
	switch tex.min_filter {
	case .Nearest:
		return true, 0, 0, 0
	case .Linear:
		return false, 0, 0, 0
	case .Nearest_Mipmap_Nearest:
		r := clamp(int(cm.floor(clamped + 0.5)), 0, top_i)
		return true, r, r, 0
	case .Linear_Mipmap_Nearest:
		r := clamp(int(cm.floor(clamped + 0.5)), 0, top_i)
		return false, r, r, 0
	case .Nearest_Mipmap_Linear:
		low := int(cm.floor(clamped))
		return true, low, min(low + 1, top_i), clamped - f32(low)
	case .Linear_Mipmap_Linear:
		low := int(cm.floor(clamped))
		return false, low, min(low + 1, top_i), clamped - f32(low)
	}
	return false, 0, 0, 0
}

// Trilinear, packed output. sRGB textures mix in linear light and re-encode.
texture_sample_trilinear :: proc(tex: ^Texture2D, u, v, lod: f32) -> u32 {
	use_nearest, low_level, high_level, fraction := filter_plan(tex, lod)
	srgb := tex.color_space == .Srgb
	sample_linear := sample_bilinear_linear
	sample_channels := sample_bilinear_channels
	if use_nearest {
		sample_linear = sample_nearest_linear
		sample_channels = sample_nearest_channels
	}
	if low_level == high_level {
		if srgb {
			low := sample_linear(tex, u, v, low_level)
			encoded := [4]f32 {
				linear_to_srgb(low[0]) * 255,
				linear_to_srgb(low[1]) * 255,
				linear_to_srgb(low[2]) * 255,
				low[3] * 255,
			}
			return pack_channels(encoded)
		}
		return pack_channels(sample_channels(tex, u, v, low_level))
	}
	if srgb {
		low := sample_linear(tex, u, v, low_level)
		high := sample_linear(tex, u, v, high_level)
		mix :: proc(a, b: f32, t: f32) -> f32 {
			return a + (b - a) * t
		}

		encoded := [4]f32 {
			linear_to_srgb(mix(low[0], high[0], fraction)) * 255,
			linear_to_srgb(mix(low[1], high[1], fraction)) * 255,
			linear_to_srgb(mix(low[2], high[2], fraction)) * 255,
			mix(low[3], high[3], fraction) * 255,
		}
		return pack_channels(encoded)
	}

	low := sample_channels(tex, u, v, low_level)
	high := sample_channels(tex, u, v, high_level)
	mixed: [4]f32
	for channel in 0 ..< 4 {
		mixed[channel] = low[channel] + (high[channel] - low[channel]) * fraction
	}
	return pack_channels(mixed)
}

// Linear-light RGBA. Packed channels are B,G,R,A, so the public R,G,B,A
// order reads indices 2,1,0,3.
texture_sample_trilinear_linear :: proc(tex: ^Texture2D, u, v, lod: f32) -> vmath.Vec4 {
	use_nearest, low_level, high_level, fraction := filter_plan(tex, lod)
	sample_linear := sample_bilinear_linear
	if use_nearest {
		sample_linear = sample_nearest_linear
	}

	low := sample_linear(tex, u, v, low_level)
	if low_level == high_level {
		return {low[2], low[1], low[0], low[3]}
	}

	high := sample_linear(tex, u, v, high_level)
	return {
		low[2] + (high[2] - low[2]) * fraction,
		low[1] + (high[1] - low[1]) * fraction,
		low[0] + (high[0] - low[0]) * fraction,
		low[3] + (high[3] - low[3]) * fraction,
	}
}

// Scalar RGB trilinear in linear light, R,G,B output. Dispatches on the
// texture's filter fields like the packed/linear entries.
texture_sample_trilinear_rgb :: proc(tex: ^Texture2D, u, v, lod: f32) -> vmath.Vec3 {
	use_nearest, low_level, high_level, fraction := filter_plan(tex, lod)
	sample_rgb := sample_bilinear_rgb
	if use_nearest {
		sample_rgb = sample_nearest_rgb
	}

	low := sample_rgb(tex, low_level, u, v)
	if low_level == high_level {
		return {low[2], low[1], low[0]}
	}

	high := sample_rgb(tex, high_level, u, v)
	mixed: [3]f32
	for channel in 0 ..< 3 {
		mixed[channel] = low[channel] + (high[channel] - low[channel]) * fraction
	}
	return {mixed[2], mixed[1], mixed[0]}
}

// Per-quad UV derivatives from a 2x2 lane arrangement (0,1 top; 2,3 bottom).
Quad_Derivatives :: struct {
	duv_dx: vmath.Vec2,
	duv_dy: vmath.Vec2,
}

quad_derivatives :: proc(uv: [4]vmath.Vec2) -> Quad_Derivatives {
	return {
		duv_dx = {
			((uv[1].x - uv[0].x) + (uv[3].x - uv[2].x)) * 0.5,
			((uv[1].y - uv[0].y) + (uv[3].y - uv[2].y)) * 0.5,
		},
		duv_dy = {
			((uv[2].x - uv[0].x) + (uv[3].x - uv[1].x)) * 0.5,
			((uv[2].y - uv[0].y) + (uv[3].y - uv[1].y)) * 0.5,
		},
	}
}

// Mip LOD from texel-space derivative lengths, clamped at zero.
mip_lod :: proc(derivatives: Quad_Derivatives, texture_width, texture_height: int) -> f32 {
	w := f32(texture_width)
	h := f32(texture_height)
	dx_x := derivatives.duv_dx.x * w
	dx_y := derivatives.duv_dx.y * h
	dy_x := derivatives.duv_dy.x * w
	dy_y := derivatives.duv_dy.y * h

	length :: proc(x, y: f32) -> f32 {
		return cm.sqrt(x * x + y * y)
	}

	rho := max(length(dx_x, dx_y), length(dy_x, dy_y))
	return max(cm.log2(max(rho, 1)), 0)
}

// Anisotropic tap plan for one quad footprint. Ineligible textures (the
// common case) fall back to the plain trilinear entries bit-exactly.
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
texture_sample_trilinear_quad4 :: proc(tex: ^Texture2D, u, v: [4]f32, lod: f32) -> [4]u32 {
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
	fxv := transmute(simd.f32x4)fx
	fyv := transmute(simd.f32x4)fy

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
				transmute(simd.f32x4)d00,
				transmute(simd.f32x4)d10,
				transmute(simd.f32x4)d01,
				transmute(simd.f32x4)d11,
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
			transmute(simd.f32x4)a00,
			transmute(simd.f32x4)a10,
			transmute(simd.f32x4)a01,
			transmute(simd.f32x4)a11,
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
				transmute(simd.f32x4)d00,
				transmute(simd.f32x4)d10,
				transmute(simd.f32x4)d01,
				transmute(simd.f32x4)d11,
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
	blue := transmute([4]f32)levels[0]
	green := transmute([4]f32)levels[1]
	red := transmute([4]f32)levels[2]
	alpha := transmute([4]f32)levels[3]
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
@(private = "file")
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
		uv := transmute(simd.f32x4)u
		vv := transmute(simd.f32x4)v
		frac_x, frac_y: simd.f32x4
		base_x, base_y, frac_x, frac_y = wide.bilinear_coordinates4(
			uv,
			vv,
			mip.width_f,
			mip.height_f,
		)

		fx = transmute([4]f32)frac_x
		fy = transmute([4]f32)frac_y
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
	fxv := transmute(simd.f32x4)fx
	fyv := transmute(simd.f32x4)fy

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
				transmute(simd.f32x4)d00,
				transmute(simd.f32x4)d10,
				transmute(simd.f32x4)d01,
				transmute(simd.f32x4)d11,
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
				transmute(simd.f32x4)d00,
				transmute(simd.f32x4)d10,
				transmute(simd.f32x4)d01,
				transmute(simd.f32x4)d11,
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
texture_sample_trilinear_rgb_quad4 :: proc(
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
texture_sample_trilinear_rgb_quad4_aniso :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
) -> [4]vmath.Vec3 {
	eligible, taps, lod_tap, major_duv := aniso_plan(tex, derivatives)
	if !eligible {
		return texture_sample_trilinear_rgb_quad4(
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

		s := texture_sample_trilinear_rgb_quad4(tex, u_off, v_off, lod_tap)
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
texture_sample_trilinear_quad4_aniso :: proc(
	tex: ^Texture2D,
	u, v: [4]f32,
	derivatives: Quad_Derivatives,
) -> [4]u32 {
	eligible, taps, lod_tap, major_duv := aniso_plan(tex, derivatives)
	if !eligible || tex.color_space != .Encoded_Bytes {
		return texture_sample_trilinear_quad4(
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

		s := texture_sample_trilinear_quad4(tex, u_off, v_off, lod_tap)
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
	red := transmute([4]f32)levels[2]
	green := transmute([4]f32)levels[1]
	blue := transmute([4]f32)levels[0]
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
		return texture_sample_trilinear_rgb_quad4(tex, u, v, lods[0])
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
