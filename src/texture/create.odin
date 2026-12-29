package texture

import "base:intrinsics"
import "core:mem"
import "src:color"
import "src:logs"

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
		logs.debug(
			.Render,
			"no memory for a %dx%d texture level, %d KB: %v",
			width,
			height,
			span * 4 / 1024,
			alloc_err,
		)
		return {}, .Out_Of_Memory
	}
	return Level {
			width = width,
			height = height,
			layout = layout,
			texels = texels,
			stride = 4,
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
		logs.debug(.Render, "texture of %dx%d pixels, both sides must be above 0", width, height)
		return {}, .Invalid_Dimensions
	}
	if len(pixels) != width * height {
		logs.debug(
			.Render,
			"texture of %dx%d needs %d pixels, %d were given",
			width,
			height,
			width * height,
			len(pixels),
		)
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
	logs.trace(
		.Render,
		"texture %dx%d, %d levels, %v, %v",
		width,
		height,
		len(tex.levels),
		layout,
		color_space,
	)
	return tex, .None
}

// A 1x1 white texture, for scenes without a base colour map.
init_white :: proc(allocator := context.allocator) -> (Texture, Error) {
	return init(1, 1, []u32{0xFFFFFFFF}, .Tiled_4x4, .Srgb, allocator)
}

// Another texture with the same levels, which are freed with the last one that
// has them. Its sampler may differ. All of them belong to one thread at a time.
share :: proc(tex: ^Texture) -> Texture {
	if tex.owners == nil {
		tex.owners = new(int, tex.allocator)
		tex.owners^ = 1
	}

	tex.owners^ += 1
	return tex^
}

destroy :: proc(tex: ^Texture) {
	if tex.owners != nil {
		tex.owners^ -= 1
		if tex.owners^ > 0 {
			tex.levels, tex.owners = nil, nil
			return
		}

		free(tex.owners, tex.allocator)
		tex.owners = nil
	}
	for &level in tex.levels {
		delete(level.texels, tex.allocator)
	}

	delete(tex.levels)
	tex.levels = nil
}

@(private)
clamp_level :: proc(tex: ^Texture, level: int) -> int {
	return min(level, len(tex.levels) - 1)
}

// Drops the alpha byte of every texel if all are opaque, which saves a quarter of
// the memory. Samples stay the same. The levels must be made by init, whose mips
// of an opaque base are opaque.
pack_opaque :: proc(tex: ^Texture) -> Error {
	base := &tex.levels[0]
	if base.stride != 4 {
		return .None
	}

	// Tiles are padded with texels that are not part of the picture.
	alpha := ~u32(0)
	for y in 0 ..< base.height {
		row := layout_row_part(base.layout, base.width, y)
		for x in 0 ..< base.width {
			alpha &= base.texels[row + layout_col_part(base.layout, x)]
		}
	}
	if alpha >> 24 != 0xFF {
		return .None
	}
	for &level in tex.levels {
		// Loads and stores move four bytes, so the last texel needs one to spare.
		packed, err := make([]u32, (len(level.texels) * 3 + 4) / 4, tex.allocator)
		if err != nil {
			logs.debug(
				.Render,
				"no memory to pack a %dx%d texture level, it keeps 4 bytes per texel: %v",
				level.width,
				level.height,
				err,
			)
			return .Out_Of_Memory
		}

		bytes := ([^]u8)(raw_data(packed))
		for pixel, i in level.texels {
			intrinsics.unaligned_store((^u32)(bytes[i * 3:]), pixel)
		}

		delete(level.texels, tex.allocator)
		level.texels, level.stride, level.fill = packed, 3, 0xFF00_0000
	}
	return .None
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
