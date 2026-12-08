package vmath

import cm "core:math"

SUBPIXEL_BITS :: 4
SUBPIXEL_SCALE :: i32(1) << SUBPIXEL_BITS
SUBPIXEL_CENTER_OFFSET :: SUBPIXEL_SCALE / 2

// Edge values and areas live two bits deeper than inputs: (2^4) * (2^4)
// products make them 28.8 fixed-point quantities, always evaluated in
// 64 bits to stay overflow-free for triangles far larger than the screen.
EDGE_FRACTIONAL_BITS :: 2 * SUBPIXEL_BITS

// Rounds half to even, matching C nearbyint under the default
// round-to-nearest-even mode. Odin's math.round goes half away from zero,
// which differs on exact .5 fractions — hence this manual version built
// only from exact operations (truncation, exact subtraction of nearby
// values, exact .5 comparisons).
round_half_even :: proc(x: f32) -> f32 {
	ax := abs(x)
	if cm.is_nan(x) || ax >= 8388608 { 	// 2^23: no fractional bits remain
		return x
	}

	t := cm.trunc(x) // toward zero; exact
	f := x - t // exact: |f| < 1
	af := abs(f)
	if af < 0.5 {
		return t
	}
	if af > 0.5 {
		if f > 0 {
			return t + 1
		}
		return t - 1
	}

	// Tie at exactly +-0.5: round to even.
	ti := i64(t) // |t| < 2^23 here, exact
	if ti % 2 == 0 {
		return t
	}
	if t > 0 {
		return t + 1
	}
	return t - 1
}

// Rounds a floating-point pixel coordinate to the nearest 28.4 sub-pixel
// unit. Out-of-range and NaN inputs convert to INT32_MIN, matching the
// cvttps conversion on x86-64 exactly.
to_fixed :: proc(pixel_coordinate: f32) -> i32 {
	scaled := pixel_coordinate * f32(SUBPIXEL_SCALE) // exact: power of two
	rounded := round_half_even(scaled)
	// i32() of an out-of-range float is a saturating INT32_MIN on x86-64
	// in practice, but that is not a contract: pin it explicitly so the
	// bit pattern is guaranteed on every target.
	if cm.is_nan(rounded) || rounded >= 2147483648 || rounded < -2147483648 {
		return min(i32)
	}
	return i32(rounded)
}

// Sub-pixel center of integer pixel coordinate x (28.4). Multiplication
// instead of a shift keeps negative pixel indices well defined.
pixel_center :: proc(pixel: i32) -> i32 {
	return (pixel * SUBPIXEL_SCALE) + SUBPIXEL_CENTER_OFFSET
}

// Standard 2D cross product (B - A) x (P - A) in 28.8 fixed-point:
// < 0 when P is on the interior side of edge A -> B for a front-facing
// (negative-shoelace) triangle.
edge_function :: proc(ax, ay, bx, by: i32, px, py: i64) -> i64 {
	edge_dx := i64(bx) - i64(ax)
	edge_dy := i64(by) - i64(ay)
	return edge_dx * (py - i64(ay)) - edge_dy * (px - i64(ax))
}

// Exact per-pixel edge deltas in 28.8 fixed-point: moving the sample point
// one full pixel right adds -16 * edge_dy; one full pixel down adds
// +16 * edge_dx.
edge_step_x :: proc(ay, by: i32) -> i64 {
	return -i64(by - ay) * i64(SUBPIXEL_SCALE)
}

edge_step_y :: proc(ax, bx: i32) -> i64 {
	return i64(bx - ax) * i64(SUBPIXEL_SCALE)
}

// Top-left fill rule (D3D/GL semantics under the +Y-down flip):
// a pixel whose center lies exactly on an edge is drawn only for
//   * top edges: exactly horizontal, interior below it (directed +X), or
//   * left edges: interior to the visually-right side (directed -Y).
is_top_or_left_edge :: proc(ax, ay, bx, by: i32) -> bool {
	edge_dx := bx - ax
	edge_dy := by - ay
	return edge_dy < 0 || (edge_dy == 0 && edge_dx > 0)
}

// Coverage bias added to a raw edge value before the <= 0 test: 0 keeps
// exact-on-edge centers for top/left edges, +1 culls them otherwise.
// Negated from the naive -1 because interior edge values are <= 0.
edge_bias :: proc(ax, ay, bx, by: i32) -> i64 {
	if is_top_or_left_edge(ax, ay, bx, by) {
		return 0
	}
	return 1
}

// Floor division that stays correct for negative dividends (a plain
// shift or truncated division rounds toward zero).
floor_div :: proc(value, divisor: i32) -> i32 {
	quotient := value / divisor
	remainder := value % divisor
	if remainder != 0 && (remainder < 0) != (divisor < 0) {
		return quotient - 1
	}
	return quotient
}

// Floor-division of a 28.4 sub-pixel coordinate to its containing pixel
// index: (X - center_offset) / 16 for any sign of X.
pixel_floor :: proc(fixed_x: i32) -> i32 {
	return floor_div(fixed_x - SUBPIXEL_CENTER_OFFSET, SUBPIXEL_SCALE)
}
