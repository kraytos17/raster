package texture

import cm "core:math"
import "core:simd"

// Fold a coordinate into [0, 1) under a wrap mode (nearest sampling).
@(private)
wrap_unit :: proc(coordinate: f32, mode: Wrap) -> f32 {
	folded: f32
	switch mode {
	case .Repeat:
		folded = coordinate - cm.floor(coordinate)
	case .Clamp_To_Edge:
		folded = coordinate
	case .Mirrored_Repeat:
		period := coordinate - 2 * cm.floor(coordinate * 0.5) // [0, 2)
		folded = period <= 1 ? period : 2 - period
	}
	return clamp(folded, 0, 0.99999994)
}

// Two texel indices and the blend fraction along one axis for bilinear
// filtering under a wrap mode.
@(private)
wrap_axis :: proc(
	coordinate: f32,
	mode: Wrap,
	extent: int,
	extent_f: f32,
) -> (
	index0, index1: int,
	fraction: f32,
) {
	switch mode {
	case .Repeat:
		wrapped := coordinate - cm.floor(coordinate)
		texel := wrapped * extent_f - 0.5
		floored := cm.floor(texel)
		base := i32(floored)
		fraction = texel - floored
		signed := i32(extent)
		// base is in [-1, extent - 1], so each wrap needs one side only.
		index0 = int(base < 0 ? base + signed : base)
		next := base + 1
		index1 = int(next >= signed ? next - signed : next)
	case .Clamp_To_Edge, .Mirrored_Repeat:
		folded: f32
		if mode == .Clamp_To_Edge {
			folded = clamp(coordinate, 0, 1)
		} else {
			period := coordinate - 2 * cm.floor(coordinate * 0.5) // [0, 2)
			folded = period <= 1 ? period : 2 - period
		}

		texel := folded * extent_f - 0.5
		floored := cm.floor(texel)
		base := i32(floored)
		fraction = texel - floored
		last := i32(extent) - 1
		index0 = int(max(base, 0))
		index1 = int(min(base + 1, last))
	}
	return
}

// Four corner texels and fractions for bilinear filtering, wrapping at the
// edges. Corner order: (x0,y0), (x1,y0), (x0,y1), (x1,y1).
@(private)
bilinear_corners :: proc(
	mip: Level,
	u, v: f32,
	wrap_s, wrap_t: Wrap,
) -> (
	corners: [4]u32,
	fraction_x, fraction_y: f32,
) {
	mip := mip
	x0, x1: int
	y0, y1: int
	x0, x1, fraction_x = wrap_axis(u, wrap_s, mip.width, mip.width_f)
	y0, y1, fraction_y = wrap_axis(v, wrap_t, mip.height, mip.height_f)
	corners[0] = texel(&mip, layout_index(mip.layout, mip.width, mip.height, y0, x0))
	corners[1] = texel(&mip, layout_index(mip.layout, mip.width, mip.height, y0, x1))
	corners[2] = texel(&mip, layout_index(mip.layout, mip.width, mip.height, y1, x0))
	corners[3] = texel(&mip, layout_index(mip.layout, mip.width, mip.height, y1, x1))
	return
}

// Filter dispatch plan for one LOD: nearest vs bilinear sampling, the level
// pair to blend, and the blend fraction. Default filters are trilinear.
@(private)
filter_plan :: proc(
	tex: ^Texture,
	lod: f32,
) -> (
	use_nearest: bool,
	low_level, high_level: int,
	fraction: f32,
) {
	top_i := len(tex.levels) - 1
	clamped := clamp(lod, 0, f32(top_i))
	if clamped <= 0 && tex.mag_filter == .Nearest {
		return true, 0, 0, 0
	}
	switch tex.min_filter {
	case .Nearest:
		return true, 0, 0, 0
	case .Linear:
		return false, 0, 0, 0
	case .Nearest_Mipmap_Nearest:
		r := clamp(int(cm.floor(clamped + 0.5)), 0, top_i)
		return true, r, r, 0
	case .Linear_Mipmap_Nearest:
		r := clamp(int(cm.floor(clamped + 0.5)), 0, top_i)
		return false, r, r, 0
	case .Nearest_Mipmap_Linear:
		low, high, blend := mip_blend(clamped, top_i)
		return true, low, high, blend
	case .Linear_Mipmap_Linear:
		low, high, blend := mip_blend(clamped, top_i)
		return false, low, high, blend
	}
	return false, 0, 0, 0
}

// Levels and weight of a between-mips blend for a LOD already clamped to
// [0, top]. Within 1/32 of a level only that level is sampled.
@(private)
mip_blend :: proc(lod: f32, top: int) -> (low, high: int, fraction: f32) {
	low = int(lod)
	high = min(low + 1, top)
	fraction = lod - f32(low)
	if fraction < 1.0 / 32 {
		return low, low, 0
	}
	if fraction > 31.0 / 32 {
		return high, high, 0
	}
	return
}

// Mip LOD from texel-space derivative lengths, clamped at zero.
mip_lod :: proc(derivatives: Quad_Derivatives, texture_width, texture_height: int) -> f32 {
	w, h := f32(texture_width), f32(texture_height)
	along, down := derivatives.duv_dx, derivatives.duv_dy
	x := simd.f32x2{along.x * w, down.x * w}
	y := simd.f32x2{along.y * h, down.y * h}
	rho := simd.reduce_max(simd.sqrt(x * x + y * y))
	return simd.extract(log2_lanes(simd.f32x2(rho)), 0) if rho > 1 else 0
}

// mip_lod of four derivatives.
@(private)
mip_lods :: proc(
	derivatives: [4]Quad_Derivatives,
	texture_width, texture_height: int,
) -> simd.f32x4 {
	F32x4 :: simd.f32x4
	d := transmute([4][4]f32)derivatives
	w, h := F32x4(f32(texture_width)), F32x4(f32(texture_height))
	dx_x := F32x4{d[0][0], d[1][0], d[2][0], d[3][0]} * w
	dx_y := F32x4{d[0][1], d[1][1], d[2][1], d[3][1]} * h
	dy_x := F32x4{d[0][2], d[1][2], d[2][2], d[3][2]} * w
	dy_y := F32x4{d[0][3], d[1][3], d[2][3], d[3][3]} * h
	rho := simd.max(simd.sqrt(dx_x * dx_x + dx_y * dx_y), simd.sqrt(dy_x * dy_x + dy_y * dy_y))
	return simd.select(simd.lanes_gt(rho, F32x4(1)), log2_lanes(rho), F32x4(0))
}

// math.log2 in every lane, bit for bit, for values from 1 on: the scalar one takes
// six times as long per value.
@(private)
log2_lanes :: #force_inline proc(x: $T/#simd[$N]f32) -> T {
	Floats :: #simd[N]f64
	Ints :: #simd[N]i32
	SQRT_HALF :: 0x3F3504F3

	// x = m * 2^k with m from half to twice the square root of 2.
	k := simd.shr(transmute(Ints)x - Ints(SQRT_HALF), (#simd[N]u32)(23))
	m := Floats(transmute(T)(transmute(Ints)x - simd.shl(k, (#simd[N]u32)(23))))
	// The logarithm of m as the series of atanh: 2 / ln 2 * (s + s^3 / 3 + ...).
	s := (m - 1) / (m + 1)
	z := s * s
	sum := Floats(1.0 / 17)
	#unroll for i in 1 ..= 8 {
		sum = sum * z + Floats(1.0 / f64(17 - 2 * i))
	}
	return T(Floats(k) + sum * (s * Floats(2 / cm.LN2)))
}
