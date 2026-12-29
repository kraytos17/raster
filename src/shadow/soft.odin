package shadow

import "base:intrinsics"
import "core:simd"
import "src:vmath"

SOFT_SIZE :: 512

// The map is summarized in blocks, so that fully lit points skip the filter.
// A block answers for every footprint starting in it, and so reaches seven
// texels past its own edge.
@(private = "file")
SOFT_SHADOW_BLOCK_SHIFT :: 3

@(private = "file")
SOFT_SHADOW_BLOCK :: 1 << SOFT_SHADOW_BLOCK_SHIFT

@(private = "file")
SOFT_SHADOW_REACH :: SOFT_SHADOW_BLOCK + 2 * SOFT_SHADOW_RADIUS - 1

// Blocks along each side of the map.
SOFT_BLOCKS :: SOFT_SIZE / SOFT_SHADOW_BLOCK

// A plane at least as high as every texel within a block's reach. `height` is
// its depth at the centre of that area, the slopes are depth per texel.
Block :: struct {
	height, slope_x, slope_y: f32,
}

// The largest half width of the filter, in texels: shadow edges fade over twice
// this at most, and less where the caster is near.
// The lookup loads one eight-lane row per step, so this is fixed at 4.
@(private = "file")
SOFT_SHADOW_RADIUS :: 4

// Half width of the filter right at the caster: less would show the texels.
@(private = "file")
SOFT_SHADOW_CONTACT_RADIUS :: f32(1.25)

// Radians from the middle to the edge of a sun whose size is not known. The real
// one is ten times smaller, which few models look good under.
DEFAULT_SUN_SIZE :: f32(0.04)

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
Soft :: struct {
	depth:  []f32, // SOFT_SHADOW_SIZE squared
	blocks: []Block, // SOFT_SHADOW_BLOCKS squared, or none
	view:   vmath.Mat4,
	texel:  f32, // width of one texel in world units
	size:   f32, // of the sun: radians from its middle to its edge
}

// Fraction of the sun reaching the point of each `wanted` lane, 0 to 1: the
// light depth of the surrounding texels is compared with the plane of the
// receiver and averaged with a tent filter, the wider the further away the casters
// are (percentage-closer soft shadows). `normal` is the unit surface normal
// without normal mapping. Points outside the map are lit; surfaces facing away
// and lanes not wanted are not. Takes four or eight lanes.
soft_visibility_lanes :: proc(
	shadow: ^Soft,
	light_clip: [4]$T/#simd[$N]f32,
	normal: [3]T,
	sun_direction: vmath.Vec3,
	wanted: u32,
) -> (
	visibility: [N]f32,
) where N == 4 || N == 8 {
	Index :: #simd[N]i32
	Mask :: #simd[N]u32
	SIZE :: f32(SOFT_SIZE)
	RADIUS :: f32(SOFT_SHADOW_RADIUS)

	half := T(0.5)
	view := &shadow.view
	offset := T(SOFT_SHADOW_NORMAL_OFFSET * shadow.texel)
	across, point: [3]T
	#unroll for c in 0 ..< 3 {
		across[c] = T(view[0][c]) * normal.x + T(view[1][c]) * normal.y + T(view[2][c]) * normal.z
		point[c] = light_clip[c] + across[c] * offset
	}

	x := (point.x + 1) * half * T(SIZE)
	y := (1 - point.y) * half * T(SIZE)
	low, high := T(RADIUS), T(SIZE - RADIUS)
	inside :=
		simd.lanes_ge(x, low) &
		simd.lanes_lt(x, high) &
		simd.lanes_ge(y, low) &
		simd.lanes_lt(y, high)
	toward_sun :=
		normal.x * T(sun_direction.x) +
		normal.y * T(sun_direction.y) +
		normal.z * T(sun_direction.z)

	lane_bits: Mask
	for i in 0 ..< N {
		lane_bits = simd.replace(lane_bits, i, 1 << uint(i))
	}

	asked := simd.lanes_ne(Mask(wanted) & lane_bits, Mask(0)) & simd.lanes_gt(toward_sun, T(0))
	// Lanes known to be lit, and lanes that need the filter.
	lit := asked & ~inside
	asked &= inside

	// Depth change per texel across the receiver. The view halves depth
	// relative to x and y, hence the factor one half.
	limit := T(SOFT_SHADOW_MAX_SLOPE)
	slope_x := simd.clamp(-half * across.x / across.z, -limit, limit) / T(SIZE)
	slope_y := simd.clamp(half * across.y / across.z, -limit, limit) / T(SIZE)

	first_x := Index(x + half) - Index(SOFT_SHADOW_RADIUS)
	first_y := Index(y + half) - Index(SOFT_SHADOW_RADIUS)
	receiver := point.z + T(SOFT_SHADOW_BIAS / SIZE)
	// Most points are fully lit: the receiver passes in front of the plane of
	// their block all over its reach, so of every texel the filter would read.
	if len(shadow.blocks) != 0 && simd.reduce_or(asked) != 0 {
		// Lanes not asked for may lie anywhere.
		bits := Mask(SOFT_SHADOW_BLOCK_SHIFT)
		column := simd.shr(simd.select(asked, first_x, Index(0)), bits)
		row := simd.shr(simd.select(asked, first_y, Index(0)), bits)
		heights, blocks_x, blocks_y: [N]f32
		for index, i in simd.to_array(row * Index(SOFT_BLOCKS) + column) {
			block := &shadow.blocks[index]
			heights[i], blocks_x[i], blocks_y[i] = block.height, block.slope_x, block.slope_y
		}

		middle := T(f32(SOFT_SHADOW_REACH) / 2)
		plane := receiver
		plane += slope_x * (T(column * Index(SOFT_SHADOW_BLOCK)) + middle - x)
		plane += slope_y * (T(row * Index(SOFT_SHADOW_BLOCK)) + middle - y)
		// How far the two planes can close in towards the corners, and a margin
		// over the rounding errors of both.
		spread :=
			simd.abs(slope_x - simd.from_array(blocks_x)) +
			simd.abs(slope_y - simd.from_array(blocks_y))

		closing := spread * T(f32(SOFT_SHADOW_REACH - 1) / 2) + T(1.0 / (1 << 20))
		clear := asked & simd.lanes_ge(plane - closing, simd.from_array(heights))
		lit |= clear
		asked &= ~clear
	}

	shown := simd.select(lit, T(1), T(0))
	if simd.reduce_or(asked) == 0 {
		return simd.to_array(shown)
	}

	filtered := simd.to_array(asked)
	columns, rows := simd.to_array(first_x), simd.to_array(first_y)
	offsets_x := simd.to_array(T(first_x) + half - x)
	offsets_y := simd.to_array(T(first_y) + half - y)
	depths := simd.to_array(receiver)
	slopes_x, slopes_y := simd.to_array(slope_x), simd.to_array(slope_y)
	shares: [N]f32
	for lane in 0 ..< N {
		if filtered[lane] == 0 {
			continue
		}
		shares[lane] = filter_depths(
			shadow.depth[int(rows[lane]) * SOFT_SIZE + int(columns[lane]):],
			{offsets_x[lane], offsets_y[lane]},
			{slopes_x[lane], slopes_y[lane]},
			depths[lane],
			shadow.size,
		)
	}
	return simd.to_array(simd.from_array(shares) + shown)
}

// Summarizes row `row` of the blocks from the depth map. Call it for every row
// after the map has changed.
update_blocks :: proc(shadow: ^Soft, row: int) {
	Lanes :: #simd[16]f32
	#assert(SOFT_SHADOW_REACH < 16)

	columns := Lanes{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	used := simd.lanes_lt(columns, Lanes(SOFT_SHADOW_REACH))
	// Lanes with a right neighbour within reach.
	paired := simd.lanes_lt(columns, Lanes(SOFT_SHADOW_REACH - 1))
	middle := f32(SOFT_SHADOW_REACH - 1) / 2
	blocks := shadow.blocks[row * SOFT_BLOCKS:][:SOFT_BLOCKS]
	for &block, column in blocks {
		// The last blocks of each direction reach past the map: never lit.
		if row == SOFT_BLOCKS - 1 || column == SOFT_BLOCKS - 1 {
			block = {
				height = max(f32),
			}
			continue
		}

		first := (row * SOFT_SIZE + column) * SOFT_SHADOW_BLOCK
		rows: [SOFT_SHADOW_REACH]Lanes
		nearest: Lanes
		for &texels, r in rows {
			source := shadow.depth[first + r * SOFT_SIZE:][:16]
			texels = intrinsics.unaligned_load((^Lanes)(raw_data(source)))
			nearest = simd.max(nearest, texels)
		}
		// Most of the map holds no caster.
		if simd.reduce_max(simd.select(used, nearest, Lanes(0))) == 0 {
			block = {}
			continue
		}

		// The slopes are the mean step between neighbouring covered texels.
		across, down, across_count, down_count: Lanes
		for texels, r in rows {
			covered := simd.lanes_ne(texels, Lanes(0))
			right := simd.shuffle(
				texels,
				texels,
				1,
				2,
				3,
				4,
				5,
				6,
				7,
				8,
				9,
				10,
				11,
				12,
				13,
				14,
				15,
				15,
			)

			pairs := paired & covered & simd.lanes_ne(right, Lanes(0))
			across += simd.select(pairs, right - texels, Lanes(0))
			across_count += simd.select(pairs, Lanes(1), Lanes(0))
			if r > 0 {
				above := rows[r - 1]
				both := used & covered & simd.lanes_ne(above, Lanes(0))
				down += simd.select(both, texels - above, Lanes(0))
				down_count += simd.select(both, Lanes(1), Lanes(0))
			}
		}

		slope_x := simd.reduce_add_bisect(across) / max(simd.reduce_add_bisect(across_count), 1)
		slope_y := simd.reduce_add_bisect(down) / max(simd.reduce_add_bisect(down_count), 1)
		highest := Lanes(min(f32))
		level := (columns - Lanes(middle)) * Lanes(slope_x)
		for texels, r in rows {
			above_plane := texels - level - Lanes((f32(r) - middle) * slope_y)
			highest = simd.max(highest, simd.select(used, above_plane, highest))
		}
		block = {simd.reduce_max(highest), slope_x, slope_y}
	}
}

// Tent-weighted share of the 8x8 texels at the start of `depth` that do not
// block the receiver. `offset` leads from the receiver to the first texel.
@(private = "file")
filter_depths :: #force_inline proc(
	depth: []f32,
	offset, slope: vmath.Vec2,
	receiver, sun_size: f32,
) -> f32 {
	Lanes :: #simd[8]f32
	RADIUS :: f32(SOFT_SHADOW_RADIUS)
	WIDTH :: 2 * SOFT_SHADOW_RADIUS

	steps := Lanes{0, 1, 2, 3, 4, 5, 6, 7}
	offset_x, offset_y := steps + Lanes(offset.x), steps + Lanes(offset.y)
	plane := Lanes(receiver) + Lanes(slope.x) * offset_x
	rise := simd.to_array(Lanes(slope.y) * offset_y)
	texels := raw_data(depth[:(WIDTH - 1) * SOFT_SIZE + WIDTH])

	// How far the casters are in front of the receiver, on average.
	blocked: [WIDTH]#simd[8]u32 = ---
	count, distance: Lanes
	#unroll for row in 0 ..< WIDTH {
		occluder := intrinsics.unaligned_load((^Lanes)(texels[row * SOFT_SIZE:]))
		front := occluder - (plane + Lanes(rise[row]))
		blocked[row] = simd.lanes_gt(front, Lanes(0))
		count += simd.select(blocked[row], Lanes(1), Lanes(0))
		distance += simd.select(blocked[row], front, Lanes(0))
	}

	casters := simd.reduce_add_bisect(count)
	if casters == 0 {
		return 1
	}
	if casters == WIDTH * WIDTH {
		return 0
	}

	texels_away := simd.reduce_add_bisect(distance) / casters * SOFT_SIZE
	radius := clamp(texels_away * sun_size, SOFT_SHADOW_CONTACT_RADIUS, RADIUS)
	weight_x := simd.max(Lanes(radius) - simd.abs(offset_x), Lanes(0))
	weight_y := simd.max(Lanes(radius) - simd.abs(offset_y), Lanes(0))
	down := simd.to_array(weight_y)
	sum: Lanes
	#unroll for row in 0 ..< WIDTH {
		sum += simd.select(blocked[row], Lanes(0), weight_x * Lanes(down[row]))
	}

	total := simd.reduce_add_bisect(weight_x) * simd.reduce_add_bisect(weight_y)
	share := simd.reduce_add_bisect(sum) / total
	// The rounded weights of a fully lit point rarely add up to exactly 1.
	return 1 if share > 1 - 1.0 / (1 << 16) else share
}

// One lookup of soft_shadow_visibility_lanes.
soft_visibility :: proc(
	shadow: ^Soft,
	light_clip: vmath.Vec4,
	normal, sun_direction: vmath.Vec3,
) -> f32 {
	light: [4]simd.f32x4
	for &lanes, c in light {
		lanes = simd.f32x4(light_clip[c])
	}

	facing := [3]simd.f32x4{simd.f32x4(normal.x), simd.f32x4(normal.y), simd.f32x4(normal.z)}
	return soft_visibility_lanes(shadow, light, facing, sun_direction, 1)[0]
}
