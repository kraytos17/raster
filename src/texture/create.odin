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
								value = color.byte_to_linear(byte)
							}
							linear_sums[channel] += value
						}
						sample_count += 1
					}
				}

				result: u32
				if srgb {
					// color.encode_byte is the table form of
					// quantize_channel(linear_to_srgb(x) * 255) on [0, 1],
					// which the average of decoded bytes stays within.
					for channel in 0 ..< 3 {
						shift := u32(channel * 8)
						average := linear_sums[channel] / f32(sample_count)
						result |= color.encode_byte(average) << shift
					}

					alpha := color.quantize(f32(sums[3]) / f32(sample_count) / 255 * 255)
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
