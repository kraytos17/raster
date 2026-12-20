package memory

import cm "core:math"
import "core:math/bits"
import "core:mem"
import "src:vmath"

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

@(private)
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

@(private)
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
@(private)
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

// Two texel indices and the blend fraction along one axis for bilinear
// filtering under a wrap mode. Repeat is exactly the legacy arithmetic.
@(private)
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
@(private)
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

// Shared scalar trilinear core in linear light, B,G,R,A channel order (the
// level helpers' native order). The packed entry keeps its own body: for
// Encoded_Bytes textures it blends in byte domain, which this core's
// linear-domain blend would change.
@(private = "file")
texture_sample_trilinear_core :: proc(tex: ^Texture2D, u, v, lod: f32) -> [4]f32 {
	use_nearest, low_level, high_level, fraction := filter_plan(tex, lod)
	sample_linear := sample_bilinear_linear
	if use_nearest {
		sample_linear = sample_nearest_linear
	}

	low := sample_linear(tex, u, v, low_level)
	if low_level == high_level {
		return low
	}

	high := sample_linear(tex, u, v, high_level)
	mixed: [4]f32
	for channel in 0 ..< 4 {
		mixed[channel] = low[channel] + (high[channel] - low[channel]) * fraction
	}
	return mixed
}

// Linear-light RGBA. Packed channels are B,G,R,A, so the public R,G,B,A
// order reads indices 2,1,0,3.
texture_sample_trilinear_linear :: proc(tex: ^Texture2D, u, v, lod: f32) -> vmath.Vec4 {
	c := texture_sample_trilinear_core(tex, u, v, lod)
	return {c[2], c[1], c[0], c[3]}
}

// Scalar RGB trilinear in linear light, R,G,B output.
texture_sample_trilinear_rgb :: proc(tex: ^Texture2D, u, v, lod: f32) -> vmath.Vec3 {
	c := texture_sample_trilinear_core(tex, u, v, lod)
	return {c[2], c[1], c[0]}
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
