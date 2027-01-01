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
	using sampler:         Sampler,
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

	by_set := simd.to_array(mip_lods(derivatives.sets, width, height))
	for &lod, lane in lods {
		lod = by_set[derivatives.of[lane]]
	}
	if cache != nil {
		cache.mixed_width, cache.mixed_height = width, height
		cache.mixed, cache.mixed_lods = derivatives^, lods
	}
	return lods
}

// Column and row parts of a tiled layout_index in every lane. `span` is the texel
// count of a row of tiles.
@(private)
tiled_column :: #force_inline proc(x: $T/#simd[$N]i32) -> T {
	return simd.shl(simd.shr(x, 2), 4) + (x & 3)
}

@(private)
tiled_row :: #force_inline proc(y, span: $T/#simd[$N]i32) -> T {
	return simd.shr(y, 2) * span + simd.shl(y & 3, 2)
}

// A coordinate folded into [0, 1] under a wrap mode, in every lane.
@(private)
fold :: #force_inline proc(raw: $T/#simd[$N]f32, mode: Wrap) -> (folded: T) {
	// finite_coordinate in every lane.
	coordinate := simd.select(simd.lanes_eq(raw - raw, T(0)), raw, T(0))
	switch mode {
	case .Repeat:
		folded = coordinate - simd.floor(coordinate)
	case .Clamp_To_Edge:
		folded = simd.clamp(coordinate, T(0), T(1))
	case .Mirrored_Repeat:
		period := coordinate - T(2) * simd.floor(coordinate * T(0.5)) // [0, 2)
		folded = simd.select(simd.lanes_le(period, T(1)), period, T(2) - period)
	}
	return
}

// u in the first four lanes and v in the last, folded by their wrap modes.
@(private = "file")
fold_uv :: #force_inline proc(tex: ^Texture, u, v: [4]f32) -> simd.f32x8 {
	joined := simd.shuffle(simd.from_array(u), simd.from_array(v), 0, 1, 2, 3, 4, 5, 6, 7)
	if tex.wrap_s == tex.wrap_t {
		return fold(joined, tex.wrap_s)
	}
	return simd.select(COLUMNS, fold(joined, tex.wrap_s), fold(joined, tex.wrap_t))
}


// The lanes of fold_uv that hold u.
@(private = "file")
COLUMNS :: simd.u32x8{max(u32), max(u32), max(u32), max(u32), 0, 0, 0, 0}

// Corner offsets and blend fractions of a quad on one mip level: wrap_axis for
// both axes, then layout_index. `folded` comes from fold_uv.
@(private)
footprint_init :: proc(footprint: ^Footprint, tex: ^Texture, level: int, folded: simd.f32x8) {
	mip := &tex.levels[level]
	w, h := mip.width_f, mip.height_f
	texel := folded * simd.f32x8{w, w, w, w, h, h, h, h} - simd.f32x8(0.5)
	floored := simd.floor(texel)
	fraction := texel - floored
	footprint.fx = simd.shuffle(fraction, fraction, 0, 1, 2, 3)
	footprint.fy = simd.shuffle(fraction, fraction, 4, 5, 6, 7)

	columns, rows := i32(mip.width), i32(mip.height)
	size := simd.i32x8{columns, columns, columns, columns, rows, rows, rows, rows}
	base := simd.i32x8(floored)
	next := base + 1
	low, high: simd.i32x8
	if tex.wrap_s == .Repeat || tex.wrap_t == .Repeat {
		// base is in [-1, extent - 1], so each wrap needs one side only.
		low = simd.select(simd.lanes_lt(base, simd.i32x8(0)), base + size, base)
		high = simd.select(simd.lanes_ge(next, size), next - size, next)
	}
	if tex.wrap_s != .Repeat || tex.wrap_t != .Repeat {
		clamped_low, clamped_high := simd.max(base, simd.i32x8(0)), simd.min(next, size - 1)
		repeats := simd.u32x8(0)
		if tex.wrap_s == .Repeat {
			repeats = COLUMNS
		} else if tex.wrap_t == .Repeat {
			repeats = ~COLUMNS
		}
		low = simd.select(repeats, low, clamped_low)
		high = simd.select(repeats, high, clamped_high)
	}

	x0, x1 := simd.shuffle(low, low, 0, 1, 2, 3), simd.shuffle(high, high, 0, 1, 2, 3)
	y0, y1 := simd.shuffle(low, low, 4, 5, 6, 7), simd.shuffle(high, high, 4, 5, 6, 7)
	if mip.layout == .Tiled_4x4 {
		// Corners in one row or column share its part of the offset.
		span := simd.i32x8((columns + 3) / 4 * 16)
		column0 := tiled_column(simd.shuffle(x0, x0, 0, 1, 2, 3, 0, 1, 2, 3))
		column1 := tiled_column(simd.shuffle(x1, x1, 0, 1, 2, 3, 0, 1, 2, 3))
		row := tiled_row(simd.shuffle(y0, y1, 0, 1, 2, 3, 4, 5, 6, 7), span)
		footprint.left, footprint.right = row + column0, row + column1
	} else {
		xs := [2][4]i32{simd.to_array(x0), simd.to_array(x1)}
		ys := [2][4]i32{simd.to_array(y0), simd.to_array(y1)}
		offsets: [2][8]i32 = ---
		for side in 0 ..< 2 {
			for corner in 0 ..< 8 {
				offsets[side][corner] = i32(
					layout_index(
						mip.layout,
						mip.width,
						mip.height,
						int(ys[corner / 4][corner % 4]),
						int(xs[side][corner % 4]),
					),
				)
			}
		}
		footprint.left, footprint.right = simd.from_array(offsets[0]), simd.from_array(offsets[1])
	}
	// A negative offset turns into a huge one.
	footprint.last = simd.reduce_max(
		simd.max(simd.u32x8(footprint.left), simd.u32x8(footprint.right)),
	)
}

// lookup_plan for the usual filters, without a branch per lane.
@(private = "file")
lookup_plan_trilinear :: #force_inline proc(lookup: ^Lookup, top: int, lods: simd.f32x4) {
	I32x4 :: simd.i32x4
	// As mip_blend: within 1/32 of a level only that level is sampled.
	clamped := simd.clamp(lods, simd.f32x4(0), simd.f32x4(f32(top)))
	low := I32x4(clamped)
	next := simd.min(low + 1, I32x4(i32(top)))
	part := clamped - simd.f32x4(low)
	only_low := simd.lanes_lt(part, simd.f32x4(1.0 / 32))
	only_next := simd.lanes_gt(part, simd.f32x4(31.0 / 32))
	high := simd.select(only_low, low, next)
	low = simd.select(only_next, next, low)
	part = simd.select(only_low | only_next, simd.f32x4(0), part)
	lowest, highest := simd.reduce_min(low), simd.reduce_max(high)
	lookup.use_nearest = false
	lookup.split = highest > lowest + 1
	lookup.low_level, lookup.high_level = int(lowest), int(highest)
	// Lanes that are only on the high level.
	lookup.fraction = simd.select(simd.lanes_gt(low, I32x4(lowest)), simd.f32x4(1), part)
}

// A NaN lod is level 0, as in filter_plan. It also equals nothing, so lanes
// grouped by lod must not see one.
@(private)
known_lods :: #force_inline proc(lods: [4]f32) -> [4]f32 {
	values := simd.from_array(lods)
	return simd.to_array(simd.select(simd.lanes_eq(values, values), values, simd.f32x4(0)))
}

// Finds two neighbouring levels that serve every lane.
@(private = "file")
lookup_plan :: #force_inline proc(lookup: ^Lookup, tex: ^Texture, lods: [4]f32) {
	known := known_lods(lods)
	if tex.min_filter == .Linear_Mipmap_Linear && tex.mag_filter != .Nearest {
		lookup_plan_trilinear(lookup, len(tex.levels) - 1, simd.from_array(known))
		return
	}

	lookup.split = false
	fraction: f32
	lookup.use_nearest, lookup.low_level, lookup.high_level, fraction = filter_plan(tex, known[0])
	if known == known[0] {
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
		nearest, lows[lane], highs[lane], fractions[lane] = filter_plan(tex, known[lane])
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

	folded := fold_uv(tex, u, v)
	footprint_init(&lookup.footprints[0], tex, lookup.low_level, folded)
	if lookup.low_level != lookup.high_level {
		footprint_init(&lookup.footprints[1], tex, lookup.high_level, folded)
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
