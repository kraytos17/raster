package texture

import "base:intrinsics"
import simd "core:simd"
import "src:wide"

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
// levels are the same.
Lookup :: struct {
	// What the rest depends on. The base size settles the size of every level.
	width, height:         int,
	lod:                   f32,
	layout:                Layout,
	wrap_s, wrap_t:        Wrap,
	mag_filter:            Filter,
	min_filter:            Min_Filter,
	u, v:                  [4]f32,
	use_nearest:           bool,
	low_level, high_level: int,
	fraction:              f32,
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
}

// mip_lod for this texture, computed once per base size and cache.
@(private)
cached_mip_lod :: proc(
	tex: ^Texture2D,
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
	tiled := mip.layout == .Tiled_4x4
	tile_span := ((mip.width + 3) / 4) * 16
	both_repeat := wrap_s == .Repeat && wrap_t == .Repeat
	base_x, base_y: [4]i32
	if both_repeat {
		uv := wide.repeat4(simd.from_array(u))
		vv := wide.repeat4(simd.from_array(v))
		base_x, base_y, fx, fy = wide.bilinear_coordinates4(uv, vv, mip.width_f, mip.height_f)
		x0 := simd.from_array(base_x)
		y0 := simd.from_array(base_y)
		x1, y1 := x0 + 1, y0 + 1
		outside :=
			simd.lanes_lt(x0, 0) |
			simd.lanes_lt(y0, 0) |
			simd.lanes_ge(x1, simd.i32x4(i32(mip.width))) |
			simd.lanes_ge(y1, simd.i32x4(i32(mip.height)))
		if tiled && simd.reduce_or(outside) == 0 {
			// No corner leaves the level, so nothing wraps: the tiled offsets
			// of layout_index, four lanes at a time.
			column :: #force_inline proc(x: simd.i32x4) -> simd.i32x4 {
				return simd.shl(simd.shr(x, 2), 4) + (x & 3)
			}

			row :: #force_inline proc(y, tile_span: simd.i32x4) -> simd.i32x4 {
				return simd.shr(y, 2) * tile_span + simd.shl(y & 3, 2)
			}

			span := simd.i32x4(i32(tile_span))
			column0, column1 := column(x0), column(x1)
			row0, row1 := row(y0, span), row(y1, span)
			upper0, upper1 := row0 + column0, row0 + column1
			lower0, lower1 := row1 + column0, row1 + column1
			left = simd.shuffle(upper0, lower0, 0, 1, 2, 3, 4, 5, 6, 7)
			right = simd.shuffle(upper1, lower1, 0, 1, 2, 3, 4, 5, 6, 7)
			return left, right, fx, fy
		}
	}

	lefts, rights: [8]i32
	fractions_x, fractions_y := simd.to_array(fx), simd.to_array(fy)
	for lane in 0 ..< 4 {
		x0, x1, y0, y1: int
		if both_repeat {
			// base is in [-1, extent - 1], so each wrap needs one side only.
			x0 = int(base_x[lane] < 0 ? base_x[lane] + i32(mip.width) : base_x[lane])
			y0 = int(base_y[lane] < 0 ? base_y[lane] + i32(mip.height) : base_y[lane])
			next_x := base_x[lane] + 1
			next_y := base_y[lane] + 1
			x1 = int(next_x >= i32(mip.width) ? next_x - i32(mip.width) : next_x)
			y1 = int(next_y >= i32(mip.height) ? next_y - i32(mip.height) : next_y)
		} else {
			x0, x1, fractions_x[lane] = wrap_axis(u[lane], wrap_s, mip.width, mip.width_f)
			y0, y1, fractions_y[lane] = wrap_axis(v[lane], wrap_t, mip.height, mip.height_f)
		}

		offsets: [4]int // (x0,y0), (x1,y0), (x0,y1), (x1,y1)
		if tiled {
			// Factored tiled offsets: per-axis tile math shared across
			// the corners sharing that row or column. Identical sums to
			// layout_index, without its per-texel tile multiply.
			x_o0 := (x0 / 4) * 16 + x0 % 4
			x_o1 := (x1 / 4) * 16 + x1 % 4
			y_o0 := (y0 / 4) * tile_span + (y0 % 4) * 4
			y_o1 := (y1 / 4) * tile_span + (y1 % 4) * 4
			offsets = {y_o0 + x_o0, y_o0 + x_o1, y_o1 + x_o0, y_o1 + x_o1}
		} else {
			offsets = {
				layout_index(mip.layout, mip.width, mip.height, y0, x0),
				layout_index(mip.layout, mip.width, mip.height, y0, x1),
				layout_index(mip.layout, mip.width, mip.height, y1, x0),
				layout_index(mip.layout, mip.width, mip.height, y1, x1),
			}
		}

		lefts[lane], rights[lane] = i32(offsets[0]), i32(offsets[1])
		lefts[lane + 4], rights[lane + 4] = i32(offsets[2]), i32(offsets[3])
	}
	return simd.from_array(
		lefts,
	), simd.from_array(rights), simd.from_array(fractions_x), simd.from_array(fractions_y)
}

@(private = "file")
footprint_init :: proc(footprint: ^Footprint, tex: ^Texture2D, level: int, u, v: [4]f32) {
	left, right, fx, fy := quad4_corners(&tex.levels[level], u, v, tex.wrap_s, tex.wrap_t)
	footprint.left, footprint.right = left, right
	// A negative offset turns into a huge one.
	footprint.last = simd.reduce_max(simd.max(U32x8(left), U32x8(right)))
	footprint.fx, footprint.fy = fx, fy
}

@(private = "file")
lookup_init :: #force_inline proc(lookup: ^Lookup, tex: ^Texture2D, u, v: [4]f32, lod: f32) {
	lookup.use_nearest, lookup.low_level, lookup.high_level, lookup.fraction = filter_plan(
		tex,
		lod,
	)
	if lookup.use_nearest {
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
	tex: ^Texture2D,
	u, v: [4]f32,
	lod: f32,
	cache: ^Footprint_Cache,
	scratch: ^Lookup,
) -> ^Lookup {
	if cache == nil {
		lookup_init(scratch, tex, u, v, lod)
		return scratch
	}

	base := &tex.levels[0]
	lookup := &cache.lookups[intrinsics.count_trailing_zeros(base.width) & 1]
	if lookup.width != base.width ||
	   lookup.height != base.height ||
	   lookup.lod != lod ||
	   lookup.layout != base.layout ||
	   lookup.wrap_s != tex.wrap_s ||
	   lookup.wrap_t != tex.wrap_t ||
	   lookup.mag_filter != tex.mag_filter ||
	   lookup.min_filter != tex.min_filter ||
	   lookup.u != u ||
	   lookup.v != v {
		lookup.width, lookup.height = base.width, base.height
		lookup.lod, lookup.layout = lod, base.layout
		lookup.wrap_s, lookup.wrap_t = tex.wrap_s, tex.wrap_t
		lookup.mag_filter, lookup.min_filter = tex.mag_filter, tex.min_filter
		lookup.u, lookup.v = u, v
		lookup_init(lookup, tex, u, v, lod)
	}
	return lookup
}
