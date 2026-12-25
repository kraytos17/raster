package texture

import cm "core:math"
import "core:math/bits"
import "core:mem"

Layout :: enum u8 {
	Row_Major,
	Tiled_4x4, // 4x4 tiles, row-major tiles, row-major within a tile
	Morton, // Z-order over the padded square
}

Color_Space :: enum u8 {
	Encoded_Bytes, // historical byte-domain filtering
	Srgb, // decode RGB to linear before filtering; alpha stays linear
}

Error :: enum {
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

Level :: struct {
	width, height: int,
	layout:        Layout,
	texels:        []u32,
	width_f:       f32,
	height_f:      f32,
}

Wrap :: enum u8 {
	Repeat, // zero value: every existing texture
	Clamp_To_Edge,
	Mirrored_Repeat,
}

Filter :: enum u8 {
	Linear, // zero value: magFilter 9729
	Nearest, // magFilter 9728
}

Min_Filter :: enum u8 {
	Linear_Mipmap_Linear, // zero value: minFilter 9987
	Nearest, // 9728
	Linear, // 9729
	Nearest_Mipmap_Nearest, // 9984
	Linear_Mipmap_Nearest, // 9985
	Nearest_Mipmap_Linear, // 9986
}

Texture2D :: struct {
	levels:      [dynamic]Level,
	color_space: Color_Space,
	wrap_s:      Wrap,
	wrap_t:      Wrap,
	mag_filter:  Filter,
	min_filter:  Min_Filter,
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
layout_index :: proc(layout: Layout, width, height, row, col: int) -> int {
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

// Row and column parts of `layout_index`: the index is their sum for every
// layout (Morton's row and column bits are disjoint, so the sum is the
// interleave). Hoisting the row part out of pixel loops keeps the per-texel
// work to a few additions.
@(private = "file")
layout_row_part :: #force_inline proc(layout: Layout, width, row: int) -> int {
	switch layout {
	case .Row_Major:
		return row * width
	case .Tiled_4x4:
		return (row / 4) * ((width + 3) / 4) * 16 + (row % 4) * 4
	case .Morton:
		return morton_spread(row) << 1
	}
	return 0
}

@(private = "file")
layout_col_part :: #force_inline proc(layout: Layout, col: int) -> int {
	switch layout {
	case .Row_Major:
		return col
	case .Tiled_4x4:
		return (col / 4) * 16 + col % 4
	case .Morton:
		return morton_spread(col)
	}
	return 0
}

// Spreads the low 16 bits of `value` to even bit positions.
@(private = "file")
morton_spread :: proc "contextless" (value: int) -> int {
	bits := u32(value)
	bits = (bits | bits << 8) & 0x00FF_00FF
	bits = (bits | bits << 4) & 0x0F0F_0F0F
	bits = (bits | bits << 2) & 0x3333_3333
	bits = (bits | bits << 1) & 0x5555_5555
	return int(bits)
}

@(private = "file")
morton_padded_side :: proc(width, height: int) -> int {
	// std::bit_ceil(max(width, height)) for width, height >= 1.
	return 1 << uint(bits.len(uint(max(width, height) - 1)))
}

// Texels a level occupies in memory for `layout`.
layout_span :: proc(layout: Layout, width, height: int) -> int {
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
	layout: Layout,
	allocator: mem.Allocator,
) -> (
	level: Level,
	err: Error,
) {
	span := layout_span(layout, width, height)
	texels, alloc_err := make([]u32, span, allocator)
	if alloc_err != nil {
		return {}, .Out_Of_Memory
	}
	return Level {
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
init :: proc(
	width, height: int,
	pixels: []u32,
	layout: Layout = .Row_Major,
	color_space: Color_Space = .Encoded_Bytes,
	allocator := context.allocator,
) -> (
	tex: Texture2D,
	err: Error,
) {
	if width <= 0 || height <= 0 {
		return {}, .Invalid_Dimensions
	}
	if len(pixels) != width * height {
		return {}, .Pixel_Count_Mismatch
	}

	tex.color_space = color_space
	tex.allocator = allocator
	tex.levels = make([dynamic]Level, 0, 1, allocator)
	base, base_err := make_level(width, height, layout, allocator)
	if base_err != .None {
		destroy(&tex)
		return {}, base_err
	}

	append(&tex.levels, base)
	switch layout {
	case .Row_Major:
		copy(base.texels, pixels)
	case .Tiled_4x4:
		// One tile row of four texels is contiguous on both sides.
		tiles_x := (width + 3) / 4
		for tile_y in 0 ..< (height + 3) / 4 {
			for tile_x in 0 ..< tiles_x {
				tile := tile_y * tiles_x + tile_x
				cols := min(4, width - tile_x * 4)
				for ty in 0 ..< 4 {
					row := tile_y * 4 + ty
					if row >= height {
						break
					}
					src := pixels[row * width + tile_x * 4:][:cols]
					copy(base.texels[tile * 16 + ty * 4:][:cols], src)
				}
			}
		}
	case .Morton:
		for row in 0 ..< height {
			row_part := layout_row_part(layout, width, row)
			for col in 0 ..< width {
				base.texels[row_part + layout_col_part(layout, col)] = pixels[row * width + col]
			}
		}
	}
	if mip_err := build_mips(&tex); mip_err != .None {
		destroy(&tex)
		return {}, mip_err
	}
	return tex, .None
}

destroy :: proc(tex: ^Texture2D) {
	for &level in tex.levels {
		delete(level.texels, tex.allocator)
	}

	delete(tex.levels)
	tex.levels = nil
}

level_count :: proc(tex: ^Texture2D) -> int {
	return len(tex.levels)
}

@(private)
clamp_level :: proc(tex: ^Texture2D, level: int) -> int {
	return min(level, len(tex.levels) - 1)
}

@(private = "file")
build_mips :: proc(tex: ^Texture2D) -> Error {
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
			srow0 := layout_row_part(source.layout, source.width, min(y * 2, source.height - 1))
			srow1 := layout_row_part(
				source.layout,
				source.width,
				min(y * 2 + 1, source.height - 1),
			)

			drow := layout_row_part(dst.layout, next_width, y)
			for x in 0 ..< next_width {
				sums: [4]u32
				linear_sums: [4]f32
				sample_count: u32
				for dy in 0 ..< 2 {
					srow := srow0 if dy == 0 else srow1
					for dx in 0 ..< 2 {
						source_x := min(x * 2 + dx, source.width - 1)
						texel := source.texels[srow + layout_col_part(source.layout, source_x)]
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
					// encode_srgb_byte is the table form of
					// quantize_channel(linear_to_srgb(x) * 255) on [0, 1],
					// which the average of decoded bytes stays within.
					for channel in 0 ..< 3 {
						shift := u32(channel * 8)
						average := linear_sums[channel] / f32(sample_count)
						result |= encode_srgb_byte(average) << shift
					}

					alpha := quantize_channel(f32(sums[3]) / f32(sample_count) / 255 * 255)
					result |= (alpha & 0xFF) << 24
				} else {
					for channel in 0 ..< 4 {
						shift := u32(channel * 8)
						result |= ((sums[channel] / sample_count) & 0xFF) << shift
					}
				}
				dst.texels[drow + layout_col_part(dst.layout, x)] = result
			}
		}
		append(&tex.levels, dst)
	}
	return .None
}

// Fold a coordinate into [0, 1) under a wrap mode (nearest sampling).
@(private)
wrap_unit :: proc(coordinate: f32, mode: Wrap) -> f32 {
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
	mode: Wrap,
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
	mip: Level,
	u, v: f32,
	wrap_s, wrap_t: Wrap,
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

// Filter dispatch plan for one LOD: nearest vs bilinear sampling, the level
// pair to blend, and the blend fraction. Default filters reproduce the
// legacy trilinear computation exactly.
@(private)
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
		low, high, blend := mip_blend(clamped, top_i)
		return true, low, high, blend
	case .Linear_Mipmap_Linear:
		low, high, blend := mip_blend(clamped, top_i)
		return false, low, high, blend
	}
	return false, 0, 0, 0
}

// Levels and weight of a between-mips blend for a LOD already clamped to
// [0, top]. Within 1/32 of a level only that level is sampled.
@(private)
mip_blend :: proc(lod: f32, top: int) -> (low, high: int, fraction: f32) {
	low = int(lod)
	high = min(low + 1, top)
	fraction = lod - f32(low)
	if fraction < 1.0 / 32 {
		return low, low, 0
	}
	if fraction > 31.0 / 32 {
		return high, high, 0
	}
	return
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
	return cm.log2(rho) if rho > 1 else 0
}
