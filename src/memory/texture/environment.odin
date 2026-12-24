package texture

import "base:intrinsics"
import "base:runtime"
import "core:simd"
import "src:vmath"

// Mip chain of an octahedral direction map, decoded to linear R,G,B,0. Each
// level carries a border of one texel, so filtering needs no wrapping: past an
// edge the map continues at the same edge, mirrored along it.
Environment_Map :: struct {
	levels:    [dynamic]Environment_Level,
	allocator: runtime.Allocator,
}

Environment_Level :: struct {
	width, height: int, // without the border
	texels:        [][4]f32, // (width + 2) * (height + 2), row-major
}

// Decodes every level of `tex`, which can be destroyed afterwards.
environment_map_init :: proc(
	tex: ^Texture2D,
	allocator := context.allocator,
) -> (
	environment: Environment_Map,
	err: Error,
) {
	environment.allocator = allocator
	environment.levels = make([dynamic]Environment_Level, 0, len(tex.levels), allocator)
	for level in tex.levels {
		width, height := level.width, level.height
		stride := width + 2
		texels, alloc_err := make([][4]f32, stride * (height + 2), allocator)
		if alloc_err != nil {
			environment_map_destroy(&environment)
			return {}, .Out_Of_Memory
		}

		for y in -1 ..= height {
			for x in -1 ..= width {
				column, row := octahedral_fold(x, y, width, height)
				texel := level.texels[layout_index(level.layout, width, height, row, column)]
				color := texel_rgb(texel, tex.color_space)
				texels[(y + 1) * stride + x + 1] = {color.x, color.y, color.z, 0}
			}
		}
		append(&environment.levels, Environment_Level{width, height, texels})
	}
	return environment, .None
}

environment_map_destroy :: proc(environment: ^Environment_Map) {
	for level in environment.levels {
		delete(level.texels, environment.allocator)
	}

	delete(environment.levels)
	environment.levels = nil
}

// Texel holding (x, y), which may be one texel outside an octahedral map.
@(private = "file")
octahedral_fold :: proc(x, y, width, height: int) -> (folded_x, folded_y: int) {
	folded_x, folded_y = x, y
	if folded_x < 0 || folded_x >= width {
		folded_x = clamp(folded_x, 0, width - 1)
		folded_y = height - 1 - folded_y
	}
	if folded_y < 0 || folded_y >= height {
		folded_y = clamp(folded_y, 0, height - 1)
		folded_x = width - 1 - folded_x
	}
	return
}

@(private = "file")
F32x4 :: #simd[4]f32
@(private = "file")
I32x4 :: #simd[4]i32
@(private = "file")
F32x8 :: #simd[8]f32

// Bilinear lookup at one level per lane. Each result holds the colours of two
// lanes, as stored.
@(private = "file")
environment_bilinear4 :: #force_inline proc(
	environment: ^Environment_Map,
	level: I32x4,
	u, v: F32x4,
) -> (
	colors: [2]F32x8,
) {
	// First texel, counting the border, and blend fraction along one axis. The
	// coordinate is clamped to [0, 1]; NaN becomes 0.
	axis :: #force_inline proc(coordinate, extent: F32x4) -> (first: I32x4, fraction: F32x4) {
		zero, one := F32x4(0), F32x4(1)
		positive := simd.lanes_gt(coordinate, zero)
		clamped := simd.select(positive, simd.min(coordinate, one), zero)
		texel := clamped * extent - F32x4(0.5)
		base := I32x4(texel) - simd.select(simd.lanes_lt(texel, zero), I32x4(1), I32x4(0))
		return base + I32x4(1), texel - F32x4(base)
	}
	// Lanes 0 and 1, then 2 and 3, each repeated over the channels of a texel.
	spread :: #force_inline proc(x: F32x4) -> [2]F32x8 {
		return {
			simd.shuffle(x, x, 0, 0, 0, 0, 1, 1, 1, 1),
			simd.shuffle(x, x, 2, 2, 2, 2, 3, 3, 3, 3),
		}
	}
	load2 :: #force_inline proc(a, b: ^[4]f32) -> F32x8 {
		low := intrinsics.unaligned_load((^F32x4)(a))
		high := intrinsics.unaligned_load((^F32x4)(b))
		return simd.shuffle(low, high, 0, 1, 2, 3, 4, 5, 6, 7)
	}

	levels: [4]^Environment_Level
	widths, heights: [4]f32
	for index, lane in simd.to_array(level) {
		levels[lane] = &environment.levels[index]
		widths[lane], heights[lane] = f32(levels[lane].width), f32(levels[lane].height)
	}
	first_x, fraction_x := axis(u, simd.from_array(widths))
	first_y, fraction_y := axis(v, simd.from_array(heights))
	x, y := simd.to_array(first_x), simd.to_array(first_y)
	right, left := spread(fraction_x), spread(1 - fraction_x)
	lower, upper := spread(fraction_y), spread(1 - fraction_y)
	#unroll for pair in 0 ..< 2 {
		a, b := 2 * pair, 2 * pair + 1
		stride_a, stride_b := levels[a].width + 2, levels[b].width + 2
		corners_a := levels[a].texels[int(y[a]) * stride_a + int(x[a]):][:stride_a + 2]
		corners_b := levels[b].texels[int(y[b]) * stride_b + int(x[b]):][:stride_b + 2]
		top :=
			load2(&corners_a[0], &corners_b[0]) * left[pair] +
			load2(&corners_a[1], &corners_b[1]) * right[pair]
		bottom :=
			load2(&corners_a[stride_a], &corners_b[stride_b]) * left[pair] +
			load2(&corners_a[stride_a + 1], &corners_b[stride_b + 1]) * right[pair]
		colors[pair] = top * upper[pair] + bottom * lower[pair]
	}
	return colors
}

// Trilinear lookups at octahedral coordinates (see pbr.octahedral_encode), each
// lane at its own level. Fractions near a level snap to it, as in mip_blend.
sample_environment4 :: proc(environment: ^Environment_Map, u, v, lods: simd.f32x4) -> Rgb4 {
	top := i32(len(environment.levels) - 1)
	lod := simd.clamp(lods, F32x4(0), F32x4(f32(top)))
	low := I32x4(lod)
	high := simd.min(low + I32x4(1), I32x4(top))
	fraction := lod - F32x4(low)
	snap_low := simd.lanes_lt(fraction, F32x4(1.0 / 32))
	snap_high := simd.lanes_gt(fraction, F32x4(31.0 / 32))
	fraction = simd.select(snap_low | snap_high, F32x4(0), fraction)
	high = simd.select(snap_low, low, high)
	low = simd.select(snap_high, high, low)

	colors := environment_bilinear4(environment, low, u, v)
	if low != high {
		coarser := environment_bilinear4(environment, high, u, v)
		colors[0] +=
			(coarser[0] - colors[0]) * simd.shuffle(fraction, fraction, 0, 0, 0, 0, 1, 1, 1, 1)
		colors[1] +=
			(coarser[1] - colors[1]) * simd.shuffle(fraction, fraction, 2, 2, 2, 2, 3, 3, 3, 3)
	}
	return {
		simd.shuffle(colors[0], colors[1], 0, 4, 8, 12),
		simd.shuffle(colors[0], colors[1], 1, 5, 9, 13),
		simd.shuffle(colors[0], colors[1], 2, 6, 10, 14),
	}
}

// sample_environment4 with one R,G,B vector per lane.
sample_environment_quad4 :: proc(
	environment: ^Environment_Map,
	u, v, lods: [4]f32,
) -> [4]vmath.Vec3 {
	return rgb4_lanes(
		sample_environment4(
			environment,
			simd.from_array(u),
			simd.from_array(v),
			simd.from_array(lods),
		),
	)
}

// One lookup of sample_environment4.
sample_environment :: proc(environment: ^Environment_Map, u, v, lod: f32) -> vmath.Vec3 {
	return sample_environment_quad4(environment, u, v, lod)[0]
}
