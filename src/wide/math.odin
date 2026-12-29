package wide

import cm "core:math"
import "core:simd"

// Quad math in SIMD lanes with the exact scalar operation order per lane, so
// output is bit-identical to the scalar lane loops. Separate `*` and `+` are
// not contracted; fusion happens only through fused_mul_add, fmuladd, or
// matrix code paths, none of which these procs use.

// Zero-guarding normalize: 0 / 0 is NaN, so select 0 where the length is 0.
normalize :: proc(vx, vy, vz: $T/#simd[$N]f32) -> (ox, oy, oz: T) {
	zero := T(0)
	len_sq := vx * vx + vy * vy + vz * vz
	len := simd.sqrt(len_sq)
	nonzero := simd.lanes_ne(len, 0)
	ox = simd.select(nonzero, vx / len, zero)
	oy = simd.select(nonzero, vy / len, zero)
	oz = simd.select(nonzero, vz / len, zero)
	return ox, oy, oz
}


// Octahedral encode to [0, 1]^2 with lower-hemisphere fold.
// sign(0) is +1; the zero vector maps to the center.
octahedral_encode :: proc(dx, dy, dz: $T/#simd[$N]f32) -> (out_u, out_v: T) {
	abs_x := simd.abs(dx)
	abs_y := simd.abs(dy)
	abs_z := simd.abs(dz)
	extent := abs_x + abs_y + abs_z
	nonzero := simd.lanes_ne(extent, 0)
	scale := simd.select(nonzero, 1 / extent, 0)
	folded_x := dx * scale
	folded_y := dy * scale
	folded_z := dz * scale
	neg_x := simd.lanes_lt(folded_x, 0)
	neg_y := simd.lanes_lt(folded_y, 0)
	sign_x := simd.select(neg_x, T(-1), T(1))
	sign_y := simd.select(neg_y, T(-1), T(1))
	upper := simd.lanes_ge(folded_z, 0)
	top_u := folded_x * 0.5 + 0.5
	top_v := folded_y * 0.5 + 0.5
	// (1 - |folded_y|) * sign_x * 0.5 + 0.5, in scalar order.
	fold_u := (1 - simd.abs(folded_y)) * sign_x * 0.5 + 0.5
	fold_v := (1 - simd.abs(folded_x)) * sign_y * 0.5 + 0.5
	out_u = simd.select(upper, top_u, fold_u)
	out_v = simd.select(upper, top_v, fold_v)
	return out_u, out_v
}


// 2^(i/32) as double bits, less i in the bits that count steps of 1/32.
@(private = "file", rodata)
exp_table := [32]u64 {
	0x3ff0000000000000,
	0x3fefd9b0d3158574,
	0x3fefb5586cf9890f,
	0x3fef9301d0125b51,
	0x3fef72b83c7d517b,
	0x3fef54873168b9aa,
	0x3fef387a6e756238,
	0x3fef1e9df51fdee1,
	0x3fef06fe0a31b715,
	0x3feef1a7373aa9cb,
	0x3feedea64c123422,
	0x3feece086061892d,
	0x3feebfdad5362a27,
	0x3feeb42b569d4f82,
	0x3feeab07dd485429,
	0x3feea47eb03a5585,
	0x3feea09e667f3bcd,
	0x3fee9f75e8ec5f74,
	0x3feea11473eb0187,
	0x3feea589994cce13,
	0x3feeace5422aa0db,
	0x3feeb737b0cdc5e5,
	0x3feec49182a3f090,
	0x3feed503b23e255d,
	0x3feee89f995ad3ad,
	0x3feeff76f2fb5e47,
	0x3fef199bdd85529c,
	0x3fef3720dcef9069,
	0x3fef5818dcfba487,
	0x3fef7c97337b9b5f,
	0x3fefa4afa2a490da,
	0x3fefd0765b6e4540,
}

// e^x in every lane, bit for bit what glibc's expf returns (checked for every
// x from -120 to 0, where one differs): 2^(steps/32) from the table times a
// cubic for the rest. x must stay above -700.
exp :: #force_inline proc "contextless" (x: $T/#simd[$N]f32) -> T {
	F64 :: #simd[N]f64
	U64 :: #simd[N]u64
	STEPS :: 32.0
	SHIFT :: 6755399441055744.0 // 1.5 * 2^52: adding it rounds to an integer
	C1 :: f64(0h3FE62E42FF0C52D6) / STEPS
	C2 :: f64(0h3FCEBFCE50FAC4F3) / STEPS / STEPS
	C3 :: f64(0h3FAC6AF84B912394) / STEPS / STEPS / STEPS

	scaled := F64(x) * F64(f64(0h3FF71547652B82FE) * STEPS)
	shifted := scaled + F64(SHIFT)
	steps := transmute(U64)shifted
	rest := scaled - (shifted - F64(SHIFT))
	entries: [N]u64
	for step, lane in simd.to_array(steps & U64(31)) {
		entries[lane] = exp_table[step]
	}

	power := transmute(F64)(simd.from_array(entries) + simd.shl(steps, U64(47)))
	cubic := (F64(C3) * rest + F64(C2)) * (rest * rest) + (F64(C1) * rest + F64(1))
	return T(cubic * power)
}

// math.log2 in every lane, bit for bit, for values from 1 on: the scalar one takes
// six times as long per value.
log2 :: #force_inline proc(x: $T/#simd[$N]f32) -> T {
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
