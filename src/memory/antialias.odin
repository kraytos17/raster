package memory

import "base:intrinsics"
import "core:simd"
import "src:memory/texture"

// An edge needs this much luma contrast, and at least 1/8 of the brightest
// neighbour.
@(private = "file")
ANTIALIAS_MIN_CONTRAST :: 16

// How far to follow an edge to each side, in pixels.
@(private = "file")
ANTIALIAS_SEARCH :: 12

// Strongest blend for detail thinner than a pixel.
@(private = "file")
ANTIALIAS_THIN_BLEND :: f32(0.5)

@(private = "file")
U32x8 :: #simd[8]u32

@(private = "file")
luma :: #force_inline proc "contextless" (pixel: u32) -> int {
	return int(
		(((pixel >> 16) & 0xFF) * 77 + ((pixel >> 8) & 0xFF) * 150 + (pixel & 0xFF) * 29) >> 8,
	)
}

@(private = "file")
luma8 :: #force_inline proc "contextless" (pixels: U32x8) -> U32x8 {
	r := simd.shr(pixels, 16) & 0xFF
	g := simd.shr(pixels, 8) & 0xFF
	b := pixels & 0xFF
	return simd.shr(r * 77 + g * 150 + b * 29, 8)
}

// One interior pixel of the FXAA filter: finds the edge through it, follows the
// edge both ways, and blends toward the pixel across it by the area the edge
// cuts off. Blending is in linear light.
@(private)
antialias_pixel :: proc(color: []u32, width, height, x, y: int) -> u32 {
	i := y * width + x
	center := luma(color[i])
	north, south := luma(color[i - width]), luma(color[i + width])
	west, east := luma(color[i - 1]), luma(color[i + 1])
	highest := max(center, north, south, west, east)
	contrast := highest - min(center, north, south, west, east)
	if contrast * 8 < max(ANTIALIAS_MIN_CONTRAST * 8, highest) {
		return color[i]
	}

	north_west, north_east := luma(color[i - width - 1]), luma(color[i - width + 1])
	south_west, south_east := luma(color[i + width - 1]), luma(color[i + width + 1])
	horizontal :=
		abs(north_west + south_west - 2 * west) +
			2 * abs(north + south - 2 * center) +
			abs(north_east + south_east - 2 * east) >=
		abs(north_west + north_east - 2 * north) +
			2 * abs(west + east - 2 * center) +
			abs(south_west + south_east - 2 * south)

	// `along` steps down the edge, `across` to the pixel on its far side.
	along, across := 1, width
	before, after := north, south
	behind, ahead := x, width - 1 - x
	if !horizontal {
		along, across = width, 1
		before, after = west, east
		behind, ahead = y, height - 1 - y
	}

	gradient := abs(after - center)
	other := after
	if abs(before - center) >= gradient {
		gradient, other, across = abs(before - center), before, -across
	}

	// Lumas are summed over the pixel pair either side of the edge, so all
	// comparisons are doubled. The edge ends where the pair leaves the mean.
	pair := center + other
	follow :: #force_inline proc(
		color: []u32,
		start, step, across, limit, pair, gradient: int,
	) -> (
		distance, change: int,
	) {
		distance = min(limit, ANTIALIAS_SEARCH)
		for k in 1 ..= distance {
			at := start + k * step
			change = luma(color[at]) + luma(color[at + across]) - pair
			if abs(change) * 2 >= gradient {
				return k, change
			}
		}
		return distance, 0
	}

	back, back_change := follow(color, i, -along, across, behind, pair, gradient)
	forth, forth_change := follow(color, i, along, across, ahead, pair, gradient)
	near, change := back, back_change
	if forth < back {
		near, change = forth, forth_change
	}

	blend: f32
	// Blend only on the side of the edge that the nearer end cuts into.
	if change != 0 && (change < 0) != (center < other) {
		blend = 0.5 - (f32(near) - 0.5) / f32(back + forth - 1)
	}

	around := 2 * (north + south + west + east) + north_west + north_east + south_west + south_east
	// How far the pixel stands out from all its neighbours, 0 on a straight edge.
	thin := f32(abs(around - 12 * center) - 4 * contrast) / f32(8 * contrast)
	blend = max(blend, min(thin, 1) * ANTIALIAS_THIN_BLEND)
	near_side, far_side := color[i], color[i + across]
	result: u32 = 0xFF000000
	for shift := u32(0); shift < 24; shift += 8 {
		from := texture.srgb_byte_to_linear((near_side >> shift) & 0xFF)
		to := texture.srgb_byte_to_linear((far_side >> shift) & 0xFF)
		result |= texture.encode_srgb_byte(from + (to - from) * blend) << shift
	}
	return result
}

// Writes rows [y_begin, y_end) of the smoothed display image to `out`, which
// has the layout of `fb.color`. Call after the tonemap. The outermost pixels
// are copied. Reads rows outside the range, so `out` must not alias
// `fb.color`; disjoint row ranges may run concurrently.
antialias_rows :: proc(fb: ^Framebuffer, out: []u32, y_begin, y_end: int) {
	width, height := fb.width, fb.height
	for y in y_begin ..< y_end {
		row := y * width
		copy(out[row:row + width], fb.color[row:row + width])
		if y == 0 || y == height - 1 {
			continue
		}

		x := 1
		for ; x + 8 <= width - 1; x += 8 {
			load :: #force_inline proc "contextless" (pixel: ^u32) -> U32x8 {
				return intrinsics.unaligned_load((^U32x8)(pixel))
			}

			i := row + x
			center := load(&fb.color[i])
			north, south := load(&fb.color[i - width]), load(&fb.color[i + width])
			west, east := load(&fb.color[i - 1]), load(&fb.color[i + 1])
			different := (center ~ north) | (center ~ south) | (center ~ west) | (center ~ east)
			if simd.reduce_or(different) == 0 {
				continue
			}

			lumas := [5]U32x8{luma8(center), luma8(north), luma8(south), luma8(west), luma8(east)}
			highest, lowest := lumas[0], lumas[0]
			for k in 1 ..< 5 {
				highest = simd.max(highest, lumas[k])
				lowest = simd.min(lowest, lumas[k])
			}

			// The contrast test of antialias_pixel, to skip it for most pixels.
			edges := simd.lanes_ge(
				(highest - lowest) * 8,
				simd.max(U32x8(ANTIALIAS_MIN_CONTRAST * 8), highest),
			)
			if simd.reduce_or(edges) == 0 {
				continue
			}
			for edge, lane in simd.to_array(edges) {
				if edge != 0 {
					out[i + lane] = antialias_pixel(fb.color, width, height, x + lane, y)
				}
			}
		}
		for ; x < width - 1; x += 1 {
			out[row + x] = antialias_pixel(fb.color, width, height, x, y)
		}
	}
}
