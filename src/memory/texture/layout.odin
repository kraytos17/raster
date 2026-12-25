package texture

import "core:math/bits"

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
@(private)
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

@(private)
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
