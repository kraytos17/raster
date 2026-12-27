package texture

import "base:intrinsics"
import "core:simd"

// Texel offsets and blend fractions of a quad on one mip level. `left` and
// `right` hold the corners at x0 and x1: four lanes at y0, then four at y1.
// `last` is the highest offset.
Footprint :: struct {
	left, right: #simd[8]i32,
	fx, fy:      simd.f32x4,
	last:        u32,
}

// The filter plan of a quad and its footprints on the low and high level. The
// footprints are not set for nearest filters, nor the second one when both
// levels are the same. A plan with `split` set has nothing else: the levels of
// the lanes are too far apart to share one.
Lookup :: struct {
	// What the rest depends on. The base size settles the size of every level.
	width, height:         int,
	lods:                  [4]f32, // by lane
	layout:                Layout,
	wrap_s, wrap_t:        Wrap,
	mag_filter:            Filter,
	min_filter:            Min_Filter,
	u, v:                  [4]f32,
	use_nearest:           bool,
	split:                 bool,
	low_level, high_level: int,
	fraction:              simd.f32x4, // of the high level; 1 takes it alone
	footprints:            [2]Footprint,
}

// Shares work between textures of equal shape sampled for the same quad.
// Lookups through one cache may use different derivatives; the mip level is
// recomputed when they change. Zero widths mark empty entries.
Footprint_Cache :: struct {
	lookups:               [2]Lookup, // by width, so sizes a factor of two apart both stay
	lod_width, lod_height: int, // base size `lod` belongs to
	lod_derivatives:       Quad_Derivatives, // what `lod` was computed from
	lod:                   f32,
	mixed_width:           int, // the same of a quad that several triangles share
	mixed_height:          int,
	mixed:                 Lane_Derivatives,
	mixed_lods:            [4]f32, // by lane
}

// The derivatives of a quad whose lanes belong to different triangles.
Lane_Derivatives :: struct {
	sets:  [4]Quad_Derivatives, // `count` of them
	count: int,
	of:    [4]int, // the set of each lane
}

// mip_lod for this texture, computed once per base size and cache.
@(private)
cached_mip_lod :: proc(
	tex: ^Texture,
	derivatives: Quad_Derivatives,
	cache: ^Footprint_Cache,
) -> f32 {
	width, height := tex.levels[0].width, tex.levels[0].height
	if cache == nil {
		return mip_lod(derivatives, width, height)
	}
	if cache.lod_width != width ||
	   cache.lod_height != height ||
	   cache.lod_derivatives != derivatives {
		cache.lod_width, cache.lod_height = width, height
		cache.lod_derivatives = derivatives
		cache.lod = mip_lod(derivatives, width, height)
	}
	return cache.lod
}

// cached_mip_lod for every lane.
@(private)
lane_mip_lods :: proc(
	tex: ^Texture,
	derivatives: ^Lane_Derivatives,
	cache: ^Footprint_Cache,
) -> (
	lods: [4]f32,
) {
	width, height := tex.levels[0].width, tex.levels[0].height
	if cache != nil &&
	   cache.mixed_width == width &&
	   cache.mixed_height == height &&
	   cache.mixed.sets == derivatives.sets {
		return cache.mixed_lods
	}

	by_set: [4]f32
	for i in 0 ..< derivatives.count {
		by_set[i] = mip_lod(derivatives.sets[i], width, height)
	}
	for &lod, lane in lods {
		lod = by_set[derivatives.of[lane]]
	}
	if cache != nil {
		cache.mixed_width, cache.mixed_height = width, height
		cache.mixed, cache.mixed_lods = derivatives^, lods
	}
	return lods
}

// Column and row parts of a tiled layout_index, for four lanes. `span` is the
// texel count of a row of tiles.
@(private)
tiled_column4 :: #force_inline proc(x: simd.i32x4) -> simd.i32x4 {
	return simd.shl(simd.shr(x, 2), 4) + (x & 3)
}

@(private)
tiled_row4 :: #force_inline proc(y, span: simd.i32x4) -> simd.i32x4 {
	return simd.shr(y, 2) * span + simd.shl(y & 3, 2)
}

// A coordinate folded into [0, 1] under a wrap mode, for four lanes.
@(private)
fold4 :: #force_inline proc(coordinate: simd.f32x4, mode: Wrap) -> (folded: simd.f32x4) {
	F32x4 :: simd.f32x4
	switch mode {
	case .Repeat:
		folded = coordinate - simd.floor(coordinate)
	case .Clamp_To_Edge:
		folded = simd.clamp(coordinate, F32x4(0), F32x4(1))
	case .Mirrored_Repeat:
		period := coordinate - F32x4(2) * simd.floor(coordinate * F32x4(0.5)) // [0, 2)
		folded = simd.select(simd.lanes_le(period, F32x4(1)), period, F32x4(2) - period)
	}
	return
}

// wrap_axis for four lanes.
@(private = "file")
wrap_axis4 :: #force_inline proc(
	coordinate: simd.f32x4,
	mode: Wrap,
	extent: int,
	extent_f: f32,
) -> (
	index0, index1: simd.i32x4,
	fraction: simd.f32x4,
) {
	F32x4 :: simd.f32x4
	size := simd.i32x4(i32(extent))
	folded := fold4(coordinate, mode)
	texel := folded * F32x4(extent_f) - F32x4(0.5)
	floored := simd.floor(texel)
	fraction = texel - floored
	base := simd.i32x4(floored)
	next := base + 1
	if mode == .Repeat {
		// base is in [-1, extent - 1], so each wrap needs one side only.
		index0 = simd.select(simd.lanes_lt(base, 0), base + size, base)
		index1 = simd.select(simd.lanes_ge(next, size), next - size, next)
	} else {
		index0 = simd.max(base, simd.i32x4(0))
		index1 = simd.min(next, size - 1)
	}
	return
}

// Corner offsets, ordered as in Footprint, and blend fractions of a quad on one
// mip level.
@(private = "file")
quad4_corners :: proc(
	mip: ^Level,
	u, v: [4]f32,
	wrap_s, wrap_t: Wrap,
) -> (
	left, right: I32x8,
	fx, fy: simd.f32x4,
) {
	x0, x1, y0, y1: simd.i32x4 = ---, ---, ---, ---
	x0, x1, fx = wrap_axis4(simd.from_array(u), wrap_s, mip.width, mip.width_f)
	y0, y1, fy = wrap_axis4(simd.from_array(v), wrap_t, mip.height, mip.height_f)
	if mip.layout == .Tiled_4x4 {
		// Corners in one row or column share its part of the offset.
		span := simd.i32x4(i32(((mip.width + 3) / 4) * 16))
		column0, column1 := tiled_column4(x0), tiled_column4(x1)
		row0, row1 := tiled_row4(y0, span), tiled_row4(y1, span)
		left = simd.shuffle(row0 + column0, row1 + column0, 0, 1, 2, 3, 4, 5, 6, 7)
		right = simd.shuffle(row0 + column1, row1 + column1, 0, 1, 2, 3, 4, 5, 6, 7)
		return left, right, fx, fy
	}

	columns := [2][4]i32{simd.to_array(x0), simd.to_array(x1)}
	rows := [2][4]i32{simd.to_array(y0), simd.to_array(y1)}
	offsets: [2][8]i32 = ---
	for side in 0 ..< 2 {
		for corner in 0 ..< 8 {
			row, column := rows[corner / 4][corner % 4], columns[side][corner % 4]
			offsets[side][corner] = i32(
				layout_index(mip.layout, mip.width, mip.height, int(row), int(column)),
			)
		}
	}
	return simd.from_array(offsets[0]), simd.from_array(offsets[1]), fx, fy
}

@(private)
footprint_init :: proc(footprint: ^Footprint, tex: ^Texture, level: int, u, v: [4]f32) {
	left, right, fx, fy := quad4_corners(&tex.levels[level], u, v, tex.wrap_s, tex.wrap_t)
	footprint.left, footprint.right = left, right
	// A negative offset turns into a huge one.
	footprint.last = simd.reduce_max(simd.max(U32x8(left), U32x8(right)))
	footprint.fx, footprint.fy = fx, fy
}

// Finds two neighbouring levels that serve every lane.
@(private = "file")
lookup_plan :: #force_inline proc(lookup: ^Lookup, tex: ^Texture, lods: [4]f32) {
	lookup.split = false
	fraction: f32
	lookup.use_nearest, lookup.low_level, lookup.high_level, fraction = filter_plan(tex, lods[0])
	if lods == lods[0] {
		lookup.fraction = simd.f32x4(fraction)
		return
	}

	lows, highs := [4]int {
			0 = lookup.low_level,
		}, [4]int {
			0 = lookup.high_level,
		}
	fractions := [4]f32 {
		0 = fraction,
	}

	lookup.split = lookup.use_nearest
	for lane in 1 ..< 4 {
		nearest: bool
		nearest, lows[lane], highs[lane], fractions[lane] = filter_plan(tex, lods[lane])
		lookup.split ||= nearest
	}

	low := min(lows[0], lows[1], lows[2], lows[3])
	high := max(highs[0], highs[1], highs[2], highs[3])
	lookup.low_level, lookup.high_level = low, high
	lookup.split ||= high > low + 1
	for &part, lane in fractions {
		if lows[lane] > low {
			part = 1 // only on the high level
		}
	}
	lookup.fraction = simd.from_array(fractions)
}

@(private = "file")
lookup_init :: #force_inline proc(lookup: ^Lookup, tex: ^Texture, u, v, lods: [4]f32) {
	lookup_plan(lookup, tex, lods)
	if lookup.use_nearest || lookup.split {
		return
	}

	footprint_init(&lookup.footprints[0], tex, lookup.low_level, u, v)
	if lookup.low_level != lookup.high_level {
		footprint_init(&lookup.footprints[1], tex, lookup.high_level, u, v)
	}
}

// The lookup of a quad in `tex`, taken from the cache when an equally shaped
// texture left it there. Without a cache it is built in `scratch`.
@(private)
quad4_lookup :: #force_inline proc(
	tex: ^Texture,
	u, v, lods: [4]f32,
	cache: ^Footprint_Cache,
	scratch: ^Lookup,
) -> ^Lookup {
	if cache == nil {
		lookup_init(scratch, tex, u, v, lods)
		return scratch
	}

	base := &tex.levels[0]
	lookup := &cache.lookups[intrinsics.count_trailing_zeros(base.width) & 1]
	if lookup.width != base.width ||
	   lookup.height != base.height ||
	   lookup.lods != lods ||
	   lookup.layout != base.layout ||
	   lookup.wrap_s != tex.wrap_s ||
	   lookup.wrap_t != tex.wrap_t ||
	   lookup.mag_filter != tex.mag_filter ||
	   lookup.min_filter != tex.min_filter ||
	   lookup.u != u ||
	   lookup.v != v {
		lookup.width, lookup.height = base.width, base.height
		lookup.lods, lookup.layout = lods, base.layout
		lookup.wrap_s, lookup.wrap_t = tex.wrap_s, tex.wrap_t
		lookup.mag_filter, lookup.min_filter = tex.mag_filter, tex.min_filter
		lookup.u, lookup.v = u, v
		lookup_init(lookup, tex, u, v, lods)
	}
	return lookup
}
