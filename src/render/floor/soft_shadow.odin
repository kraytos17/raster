package floor

import "base:intrinsics"
import "core:simd"
import "src:vmath"

SOFT_SHADOW_SIZE :: 512

// Half width of the filter, in texels: shadow edges fade over twice this.
// The lookup loads one eight-lane row per step, so this is fixed at 4.
@(private = "file")
SOFT_SHADOW_RADIUS :: 4

// Depth tolerance and the steepest receiver followed, in texels of depth and
// in texels of depth per texel across.
@(private = "file")
SOFT_SHADOW_BIAS :: 1.5
@(private = "file")
SOFT_SHADOW_MAX_SLOPE :: 4

// How far the lookup moves off the surface along its normal, in texels. Hides
// the gap between a flat triangle and its smooth normals.
@(private = "file")
SOFT_SHADOW_NORMAL_OFFSET :: 2

// Reverse-Z depth of the casters seen through `view`, a cube fitted around
// them, so one texel spans the same distance across and in depth.
Soft_Shadow :: struct {
	depth: []f32, // SOFT_SHADOW_SIZE squared
	view:  vmath.Mat4,
	texel: f32, // width of one texel in world units
}

// Fraction of the sun reaching the point of each `wanted` lane, 0 to 1: the
// light depth of the surrounding texels is compared with the plane of the
// receiver and averaged with a tent filter. `normal` is the unit surface normal
// without normal mapping. Points outside the map are lit; surfaces facing away
// and lanes not wanted are not. Takes four or eight lanes.
soft_shadow_visibility_lanes :: proc(
	shadow: ^Soft_Shadow,
	light_clip: [4]$T/#simd[$N]f32,
	normal: [3]T,
	sun_direction: vmath.Vec3,
	wanted: u32,
) -> (
	visibility: [N]f32,
) {
	Index :: #simd[N]i32
	SIZE :: f32(SOFT_SHADOW_SIZE)
	RADIUS :: f32(SOFT_SHADOW_RADIUS)
	half := T(0.5)
	view := &shadow.view
	offset := T(SOFT_SHADOW_NORMAL_OFFSET * shadow.texel)
	across, point: [3]T
	#unroll for c in 0 ..< 3 {
		across[c] =
			T(view[0][c]) * normal.x +
			T(view[1][c]) * normal.y +
			T(view[2][c]) * normal.z
		point[c] = light_clip[c] + across[c] * offset
	}
	x := (point.x + 1) * half * T(SIZE)
	y := (1 - point.y) * half * T(SIZE)
	low, high := T(RADIUS), T(SIZE - RADIUS)
	inside := simd.to_array(
		simd.lanes_ge(x, low) &
		simd.lanes_lt(x, high) &
		simd.lanes_ge(y, low) &
		simd.lanes_lt(y, high),
	)
	toward_sun := simd.to_array(
		normal.x * T(sun_direction.x) +
		normal.y * T(sun_direction.y) +
		normal.z * T(sun_direction.z),
	)

	// Depth change per texel across the receiver. The view halves depth
	// relative to x and y, hence the factor one half.
	limit := T(SOFT_SHADOW_MAX_SLOPE)
	slope_x := simd.clamp(-half * across.x / across.z, -limit, limit) / T(SIZE)
	slope_y := simd.clamp(half * across.y / across.z, -limit, limit) / T(SIZE)

	first_x := Index(x + half) - Index(SOFT_SHADOW_RADIUS)
	first_y := Index(y + half) - Index(SOFT_SHADOW_RADIUS)
	columns, rows := simd.to_array(first_x), simd.to_array(first_y)
	offsets_x := simd.to_array(T(first_x) + half - x)
	offsets_y := simd.to_array(T(first_y) + half - y)
	depths := simd.to_array(point.z + T(SOFT_SHADOW_BIAS / SIZE))
	slopes_x, slopes_y := simd.to_array(slope_x), simd.to_array(slope_y)
	sums: [N]#simd[8]f32
	outside: [N]f32
	for lane in 0 ..< N {
		if wanted & (1 << uint(lane)) == 0 || toward_sun[lane] <= 0 {
			continue
		}
		if inside[lane] == 0 {
			outside[lane] = 1
			continue
		}

		sums[lane] = filter_depths(
			shadow.depth[int(rows[lane]) * SOFT_SHADOW_SIZE + int(columns[lane]):],
			{offsets_x[lane], offsets_y[lane]},
			{slopes_x[lane], slopes_y[lane]},
			depths[lane],
		)
	}

	// Adds up each lane in the order of simd.reduce_add_pairs.
	total: T
	first := add_pairs(add_pairs(sums[0], sums[1]), add_pairs(sums[2], sums[3]))
	when N == 8 {
		second := add_pairs(add_pairs(sums[4], sums[5]), add_pairs(sums[6], sums[7]))
		total =
			simd.shuffle(first, second, 0, 1, 2, 3, 8, 9, 10, 11) +
			simd.shuffle(first, second, 4, 5, 6, 7, 12, 13, 14, 15)
	} else {
		total = simd.shuffle(first, first, 0, 1, 2, 3) + simd.shuffle(first, first, 4, 5, 6, 7)
	}
	// The tent weights add up to RADIUS squared along each axis.
	share := total / T(RADIUS * RADIUS * RADIUS * RADIUS)
	// The rounded weights of a fully lit point rarely add up to exactly 1.
	share = simd.select(simd.lanes_gt(share, T(1 - 1.0 / (1 << 16))), T(1), share)
	return simd.to_array(share + simd.from_array(outside))
}

// Sums of neighbouring lanes of `a` and `b`, in the order of vhaddps.
@(private = "file")
add_pairs :: #force_inline proc(a, b: #simd[8]f32) -> #simd[8]f32 {
	return(
		simd.shuffle(a, b, 0, 2, 8, 10, 4, 6, 12, 14) +
		simd.shuffle(a, b, 1, 3, 9, 11, 5, 7, 13, 15)
	)
}

// Tent-weighted share of the 8x8 texels at the start of `depth` that do not
// block the receiver. `offset` leads from the receiver to the first texel.
@(private = "file")
filter_depths :: #force_inline proc(
	depth: []f32,
	offset, slope: vmath.Vec2,
	receiver: f32,
) -> #simd[8]f32 {
	Lanes :: #simd[8]f32
	RADIUS :: f32(SOFT_SHADOW_RADIUS)
	WIDTH :: 2 * SOFT_SHADOW_RADIUS
	steps := Lanes{0, 1, 2, 3, 4, 5, 6, 7}
	offset_x, offset_y := steps + Lanes(offset.x), steps + Lanes(offset.y)
	weight_x := simd.max(Lanes(RADIUS) - simd.abs(offset_x), Lanes(0))
	weight_y := simd.to_array(simd.max(Lanes(RADIUS) - simd.abs(offset_y), Lanes(0)))
	plane := Lanes(receiver) + Lanes(slope.x) * offset_x
	rise := simd.to_array(Lanes(slope.y) * offset_y)
	texels := raw_data(depth[:(WIDTH - 1) * SOFT_SHADOW_SIZE + WIDTH])
	sum: Lanes
	#unroll for row in 0 ..< WIDTH {
		occluder := intrinsics.unaligned_load((^Lanes)(texels[row * SOFT_SHADOW_SIZE:]))
		lit := simd.lanes_ge(plane + Lanes(rise[row]), occluder)
		sum += simd.select(lit, weight_x * Lanes(weight_y[row]), Lanes(0))
	}
	return sum
}

// One lookup of soft_shadow_visibility_lanes.
soft_shadow_visibility :: proc(
	shadow: ^Soft_Shadow,
	light_clip: vmath.Vec4,
	normal, sun_direction: vmath.Vec3,
) -> f32 {
	light: [4]simd.f32x4
	for &lanes, c in light {
		lanes = simd.f32x4(light_clip[c])
	}
	facing := [3]simd.f32x4{simd.f32x4(normal.x), simd.f32x4(normal.y), simd.f32x4(normal.z)}
	return soft_shadow_visibility_lanes(shadow, light, facing, sun_direction, 1)[0]
}
