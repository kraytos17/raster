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

// Fraction of the sun reaching a point, 0 to 1: the light depth of the
// surrounding texels is compared with the plane of the receiver and averaged
// with a tent filter. `normal` is the unit surface normal without normal
// mapping. Points outside the map are lit; surfaces facing away are not.
soft_shadow_visibility :: proc(
	shadow: ^Soft_Shadow,
	light_clip: vmath.Vec4,
	normal, sun_direction: vmath.Vec3,
) -> f32 {
	if vmath.dot(normal, sun_direction) <= 0 {
		return 0
	}

	SIZE :: f32(SOFT_SHADOW_SIZE)
	RADIUS :: f32(SOFT_SHADOW_RADIUS)
	across := vmath.mul(shadow.view, vmath.Vec4{normal.x, normal.y, normal.z, 0})
	point := light_clip + across * (SOFT_SHADOW_NORMAL_OFFSET * shadow.texel)
	x := (point.x + 1) * 0.5 * SIZE
	y := (1 - point.y) * 0.5 * SIZE
	if !(x >= RADIUS && x < SIZE - RADIUS && y >= RADIUS && y < SIZE - RADIUS) {
		return 1
	}

	// Depth change per texel across the receiver. The view halves depth
	// relative to x and y, hence the factor one half.
	LIMIT :: f32(SOFT_SHADOW_MAX_SLOPE)
	slope_x := clamp(-0.5 * across.x / across.z, -LIMIT, LIMIT) / SIZE
	slope_y := clamp(0.5 * across.y / across.z, -LIMIT, LIMIT) / SIZE

	Lanes :: #simd[8]f32
	first_x := int(x + 0.5) - SOFT_SHADOW_RADIUS
	first_y := int(y + 0.5) - SOFT_SHADOW_RADIUS
	offset_x := Lanes{0, 1, 2, 3, 4, 5, 6, 7} + Lanes(f32(first_x) + 0.5 - x)
	weight_x := simd.max(Lanes(RADIUS) - simd.abs(offset_x), Lanes(0))
	plane := Lanes(point.z + SOFT_SHADOW_BIAS / SIZE) + Lanes(slope_x) * offset_x
	sum: Lanes
	for row in 0 ..< 2 * SOFT_SHADOW_RADIUS {
		offset_y := f32(first_y + row) + 0.5 - y
		weight := weight_x * Lanes(max(RADIUS - abs(offset_y), 0))
		texels := shadow.depth[(first_y + row) * SOFT_SHADOW_SIZE + first_x:][:8]
		occluder := intrinsics.unaligned_load((^Lanes)(raw_data(texels)))
		lit := simd.lanes_ge(plane + Lanes(slope_y * offset_y), occluder)
		sum += simd.select(lit, weight, Lanes(0))
	}
	// The tent weights add up to RADIUS squared along each axis.
	return min(simd.reduce_add_pairs(sum) / (RADIUS * RADIUS * RADIUS * RADIUS), 1)
}
