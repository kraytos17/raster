package texture

import "core:mem"
import "src:color"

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
	tex: Texture,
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

destroy :: proc(tex: ^Texture) {
	for &level in tex.levels {
		delete(level.texels, tex.allocator)
	}

	delete(tex.levels)
	tex.levels = nil
}

level_count :: proc(tex: ^Texture) -> int {
	return len(tex.levels)
}

@(private)
clamp_level :: proc(tex: ^Texture, level: int) -> int {
	return min(level, len(tex.levels) - 1)
}

@(private = "file")
build_mips :: proc(tex: ^Texture) -> Error {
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

		append(&tex.levels, dst)
		mip_rows(tex, len(tex.levels) - 1, 0, next_height)
	}
	return .None
}

// Box-filters rows [first, last) of mip `level` from the level above it. Rows
// are independent, so callers may split them across threads.
mip_rows :: proc(tex: ^Texture, level, first, last: int) {
	source, dst := tex.levels[level - 1], tex.levels[level]
	srgb := tex.color_space == .Srgb
	for y in first ..< last {
		srow0 := layout_row_part(source.layout, source.width, min(y * 2, source.height - 1))
		srow1 := layout_row_part(source.layout, source.width, min(y * 2 + 1, source.height - 1))
		drow := layout_row_part(dst.layout, dst.width, y)
		for x in 0 ..< dst.width {
			left := layout_col_part(source.layout, min(x * 2, source.width - 1))
			right := layout_col_part(source.layout, min(x * 2 + 1, source.width - 1))
			a, b := source.texels[srow0 + left], source.texels[srow0 + right]
			c, d := source.texels[srow1 + left], source.texels[srow1 + right]
			result := average_srgb(a, b, c, d) if srgb else average_bytes(a, b, c, d)
			dst.texels[drow + layout_col_part(dst.layout, x)] = result
		}
	}
}

// The rounded-down average of each byte, two channels at a time in 16 bits.
@(private = "file")
average_bytes :: #force_inline proc(a, b, c, d: u32) -> u32 {
	MASK :: 0x00FF_00FF
	even := (a & MASK) + (b & MASK) + (c & MASK) + (d & MASK)
	odd := (a >> 8 & MASK) + (b >> 8 & MASK) + (c >> 8 & MASK) + (d >> 8 & MASK)
	return even >> 2 & MASK | (odd >> 2 & MASK) << 8
}

// Colour averaged in linear light, alpha as stored.
@(private = "file")
average_srgb :: #force_inline proc(a, b, c, d: u32) -> (result: u32) {
	// color.encode_byte is the table form of
	// quantize_channel(linear_to_srgb(x) * 255) on [0, 1], which the average of
	// decoded bytes stays within.
	for shift in ([3]u32{0, 8, 16}) {
		sum :=
			color.byte_to_linear(a >> shift & 0xFF) +
			color.byte_to_linear(b >> shift & 0xFF) +
			color.byte_to_linear(c >> shift & 0xFF) +
			color.byte_to_linear(d >> shift & 0xFF)
		result |= color.encode_byte(sum / 4) << shift
	}

	alpha := (a >> 24) + (b >> 24) + (c >> 24) + (d >> 24)
	return result | (color.quantize(f32(alpha) / 4 / 255 * 255) & 0xFF) << 24
}
