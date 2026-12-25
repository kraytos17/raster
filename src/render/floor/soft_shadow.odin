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
// and lanes not wanted are not.
soft_shadow_visibility4 :: proc(
	shadow: ^Soft_Shadow,
	light_clip: [4]simd.f32x4,
	normal: [3]simd.f32x4,
	sun_direction: vmath.Vec3,
	wanted: u32,
) -> (
	visibility: [4]f32,
) {
	Lane4 :: simd.f32x4
	Index4 :: #simd[4]i32
	SIZE :: f32(SOFT_SHADOW_SIZE)
	RADIUS :: f32(SOFT_SHADOW_RADIUS)
	half := Lane4(0.5)
	view := &shadow.view
	offset := Lane4(SOFT_SHADOW_NORMAL_OFFSET * shadow.texel)
	across, point: [3]Lane4
	#unroll for c in 0 ..< 3 {
		across[c] =
			Lane4(view[0][c]) * normal.x +
			Lane4(view[1][c]) * normal.y +
			Lane4(view[2][c]) * normal.z
		point[c] = light_clip[c] + across[c] * offset
	}
	x := (point.x + 1) * half * Lane4(SIZE)
	y := (1 - point.y) * half * Lane4(SIZE)
	low, high := Lane4(RADIUS), Lane4(SIZE - RADIUS)
	inside := simd.to_array(
		simd.lanes_ge(x, low) &
		simd.lanes_lt(x, high) &
		simd.lanes_ge(y, low) &
		simd.lanes_lt(y, high),
	)
	toward_sun := simd.to_array(
		normal.x * Lane4(sun_direction.x) +
		normal.y * Lane4(sun_direction.y) +
		normal.z * Lane4(sun_direction.z),
	)

	// Depth change per texel across the receiver. The view halves depth
	// relative to x and y, hence the factor one half.
	limit := Lane4(SOFT_SHADOW_MAX_SLOPE)
	slope_x := simd.clamp(-half * across.x / across.z, -limit, limit) / Lane4(SIZE)
	slope_y := simd.clamp(half * across.y / across.z, -limit, limit) / Lane4(SIZE)

	first_x := Index4(x + half) - Index4(SOFT_SHADOW_RADIUS)
	first_y := Index4(y + half) - Index4(SOFT_SHADOW_RADIUS)
	columns, rows := simd.to_array(first_x), simd.to_array(first_y)
	offsets_x := simd.to_array(Lane4(first_x) + half - x)
	offsets_y := simd.to_array(Lane4(first_y) + half - y)
	depths := simd.to_array(point.z + Lane4(SOFT_SHADOW_BIAS / SIZE))
	slopes_x, slopes_y := simd.to_array(slope_x), simd.to_array(slope_y)
	sums: [4]#simd[8]f32
	outside: [4]f32
	for lane in 0 ..< 4 {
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
	ab := add_pairs(sums[0], sums[1])
	cd := add_pairs(sums[2], sums[3])
	halves := add_pairs(ab, cd)
	total :=
		simd.shuffle(halves, halves, 0, 1, 2, 3) + simd.shuffle(halves, halves, 4, 5, 6, 7)
	// The tent weights add up to RADIUS squared along each axis.
	lit := simd.min(total / Lane4(RADIUS * RADIUS * RADIUS * RADIUS), Lane4(1))
	return simd.to_array(lit + simd.from_array(outside))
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

// One lookup of soft_shadow_visibility4.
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
	return soft_shadow_visibility4(shadow, light, facing, sun_direction, 1)[0]
}
