package framebuffer

import "base:intrinsics"
import "core:math/bits"
import "core:simd"
import colors "src:color"

// An edge needs this much luma contrast, and at least 1/8 of the brightest
// neighbour.
@(private)
ANTIALIAS_MIN_CONTRAST :: 16

// How far to follow an edge to each side, in pixels.
@(private)
ANTIALIAS_SEARCH :: 12

// Strongest blend for detail thinner than a pixel.
@(private)
ANTIALIAS_THIN_BLEND :: f32(0.5)

@(private = "file")
Bytes :: #simd[32]u8

// Pixels of an edge looked at together.
@(private = "file")
Span :: #simd[16]u8

@(private = "file")
Wide_Span :: #simd[16]i16

// Bytes a luma strip holds before the first and after the last pixel, so that what
// is loaded together may start or end outside its rows.
@(private = "file")
LUMA_PADDING :: size_of(Bytes)

// Bytes antialias_rows needs to work on `rows` rows of a picture.
luma_strip_length :: proc(width, rows: int) -> int {
	return width * (rows + 2) + 2 * LUMA_PADDING
}

@(private = "file")
write_lumas :: proc(pixels: []u32, lumas: []u8) {
	i := 0
	for ; i + 8 <= len(pixels); i += 8 {
		values := luma8(intrinsics.unaligned_load((^simd.u32x8)(&pixels[i])))
		intrinsics.unaligned_store((^#simd[8]u8)(&lumas[i]), (#simd[8]u8)(values))
	}
	for ; i < len(pixels); i += 1 {
		lumas[i] = u8(luma(pixels[i]))
	}
}

@(private = "file")
luma :: #force_inline proc "contextless" (pixel: u32) -> int {
	return int(
		(((pixel >> 16) & 0xFF) * 77 + ((pixel >> 8) & 0xFF) * 150 + (pixel & 0xFF) * 29) >> 8,
	)
}

@(private = "file")
luma8 :: #force_inline proc "contextless" (pixels: simd.u32x8) -> simd.u32x8 {
	r := simd.shr(pixels, 16) & 0xFF
	g := simd.shr(pixels, 8) & 0xFF
	b := pixels & 0xFF
	return simd.shr(r * 77 + g * 150 + b * 29, 8)
}

// Pixels from `at` on whose luma differs enough from a direct neighbour's.
@(private = "file")
edges_of :: #force_inline proc(luma: [^]u8, width: int) -> u32 {
	load :: #force_inline proc(from: [^]u8) -> Bytes {
		return intrinsics.unaligned_load((^Bytes)(from))
	}

	center, west, east := load(luma), load(luma[-1:]), load(luma[1:])
	north, south := load(luma[-width:]), load(luma[width:])
	highest := simd.max(center, simd.max(simd.max(north, south), simd.max(west, east)))
	lowest := simd.min(center, simd.min(simd.min(north, south), simd.min(west, east)))
	contrast := highest - lowest
	// Both sides of contrast * 8 >= highest, but within a byte. Where it wraps, the
	// contrast is 0.
	enough := simd.max(simd.shr(highest - 1, Bytes(3)) + 1, Bytes(ANTIALIAS_MIN_CONTRAST))
	return transmute(u32)simd.extract_msbs(simd.lanes_ge(contrast, enough))
}

// How many of the next pixels along a horizontal edge still belong to it, and how
// far the luma of the pixel pair across it has then moved from `pair`: 0 if it
// goes on for `limit` pixels.
@(private = "file")
follow_row :: #force_inline proc(
	luma: [^]u8,
	across, limit, pair, gradient: int,
	$BACKWARD: bool,
) -> (
	distance, change: int,
) {
	from := -len(Span) when BACKWARD else 1
	near := Wide_Span(intrinsics.unaligned_load((^Span)(luma[from:])))
	far := Wide_Span(intrinsics.unaligned_load((^Span)(luma[from + across:])))
	moved := near + far - Wide_Span(i16(pair))
	ends := simd.lanes_ge(simd.abs(moved) * 2, Wide_Span(i16(gradient)))
	mask := u32(transmute(u16)simd.extract_msbs(ends))

	when BACKWARD {
		distance = int(bits.leading_zeros(u16(mask))) + 1
	} else {
		distance = int(bits.trailing_zeros(u16(mask))) + 1
	}
	if distance > limit {
		return limit, 0
	}

	step := -distance when BACKWARD else distance
	return distance, int(luma[step]) + int(luma[step + across]) - pair
}

// follow_row along a vertical edge, a pixel at a time. The edge may leave the rows
// of the strip, so it takes the luma from the colours.
@(private = "file")
follow_column :: #force_inline proc(
	color: []u32,
	at, step, across, limit, pair, gradient: int,
) -> (
	distance, change: int,
) {
	for k in 1 ..= limit {
		change = luma(color[at + k * step]) + luma(color[at + k * step + across]) - pair
		if abs(change) * 2 >= gradient {
			return k, change
		}
	}
	return limit, 0
}

// One interior pixel of the FXAA filter: follows the edge through it both ways and
// blends toward the pixel across it by the area the edge cuts off. Blending is in
// linear light. `lumas` points at the pixel in the luma strip.
@(private = "file")
antialias_edge :: proc(color: []u32, lumas: [^]u8, width, height, x, y: int) -> u32 {
	at :: #force_inline proc(lumas: [^]u8, offset: int) -> int {
		return int(lumas[offset])
	}

	i := y * width + x
	center := at(lumas, 0)
	north, south := at(lumas, -width), at(lumas, width)
	west, east := at(lumas, -1), at(lumas, 1)
	north_west, north_east := at(lumas, -width - 1), at(lumas, -width + 1)
	south_west, south_east := at(lumas, width - 1), at(lumas, width + 1)
	horizontal :=
		abs(north_west + south_west - 2 * west) +
			2 * abs(north + south - 2 * center) +
			abs(north_east + south_east - 2 * east) >=
		abs(north_west + north_east - 2 * north) +
			2 * abs(west + east - 2 * center) +
			abs(south_west + south_east - 2 * south)

	// `across` steps to the pixel on the far side of the edge.
	across, before, after := width, north, south
	if !horizontal {
		across, before, after = 1, west, east
	}

	gradient := abs(after - center)
	other := after
	if abs(before - center) >= gradient {
		gradient, other, across = abs(before - center), before, -across
	}

	// Lumas are summed over the pixel pair either side of the edge, so all
	// comparisons are doubled. The edge ends where the pair leaves the mean.
	pair := center + other
	back, back_change, forth, forth_change: int
	if horizontal {
		behind, ahead := min(x, ANTIALIAS_SEARCH), min(width - 1 - x, ANTIALIAS_SEARCH)
		back, back_change = follow_row(lumas, across, behind, pair, gradient, true)
		forth, forth_change = follow_row(lumas, across, ahead, pair, gradient, false)
	} else {
		behind, ahead := min(y, ANTIALIAS_SEARCH), min(height - 1 - y, ANTIALIAS_SEARCH)
		back, back_change = follow_column(color, i, -width, across, behind, pair, gradient)
		forth, forth_change = follow_column(color, i, width, across, ahead, pair, gradient)
	}

	near, change := back, back_change
	if forth < back {
		near, change = forth, forth_change
	}

	blend: f32
	// Blend only on the side of the edge that the nearer end cuts into.
	if change != 0 && (change < 0) != (center < other) {
		blend = 0.5 - (f32(near) - 0.5) / f32(back + forth - 1)
	}

	// How far the pixel stands out from all its neighbours, 0 on a straight edge.
	around := 2 * (north + south + west + east) + north_west + north_east + south_west + south_east
	contrast := max(center, north, south, west, east) - min(center, north, south, west, east)
	if stands_out := abs(around - 12 * center) - 4 * contrast; stands_out > 0 {
		thin := f32(stands_out) / f32(8 * contrast)
		blend = max(blend, min(thin, 1) * ANTIALIAS_THIN_BLEND)
	}

	if blend <= 0 {
		return color[i] | 0xFF000000
	}

	near_side, far_side := color[i], color[i + across]
	result: u32 = 0xFF000000
	for shift := u32(0); shift < 24; shift += 8 {
		from := colors.byte_to_linear((near_side >> shift) & 0xFF)
		to := colors.byte_to_linear((far_side >> shift) & 0xFF)
		result |= colors.encode_byte(from + (to - from) * blend) << shift
	}
	return result
}

// Writes rows [y_begin, y_end) of the smoothed display image to `out`, which has
// the layout of `fb.color`. Call after the tonemap. The outermost pixels are
// copied. Reads rows outside the range, so `out` must not alias `fb.color`;
// disjoint row ranges may run concurrently, each with a `strip` of its own of
// luma_strip_length bytes to work in.
antialias_rows :: proc(fb: ^Framebuffer, strip: []u8, out: []u32, y_begin, y_end: int) {
	width, height := fb.width, fb.height
	assert(len(strip) >= luma_strip_length(width, y_end - y_begin))
	copy(out[y_begin * width:y_end * width], fb.color[y_begin * width:y_end * width])

	// The strip also holds the row before the range and the one after it.
	above, below := max(y_begin - 1, 0), min(y_end + 1, height)
	lumas := strip[LUMA_PADDING:]
	write_lumas(fb.color[above * width:below * width], lumas[:(below - above) * width])
	for y in max(y_begin, 1) ..< min(y_end, height - 1) {
		row := raw_data(lumas)[(y - above) * width:]
		for x := 1; x < width - 1; x += len(Bytes) {
			edges := edges_of(row[x:], width)
			// The last pixels of a row are looked at along with what follows them.
			if left := width - 1 - x; left < len(Bytes) {
				edges &= 1 << uint(left) - 1
			}
			for ; edges != 0; edges &= edges - 1 {
				at := x + int(bits.trailing_zeros(edges))
				out[y * width + at] = antialias_edge(fb.color, row[at:], width, height, at, y)
			}
		}
	}
}
