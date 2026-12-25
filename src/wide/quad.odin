package wide

import "core:math/linalg"
import simd "core:simd"

// Quad math in SIMD lanes with the exact scalar operation order per lane, so
// output is bit-identical to the scalar lane loops. x86-64 baseline has no
// FMA instructions, so the compiler cannot fuse mul+add pairs and drift.
bilinear_blend4 :: proc(v00, v10, v01, v11, fx, fy: simd.f32x4) -> simd.f32x4 {
	wx0 := 1 - fx
	wy0 := 1 - fy
	top := v00 * wx0 + v10 * fx
	bottom := v01 * wx0 + v11 * fx
	return top * wy0 + bottom * fy
}

trilinear_mix4 :: proc(low, high: simd.f32x4, fraction: f32) -> simd.f32x4 {
	return low + (high - low) * fraction
}

// Repeat wrap: x - floor(x).
repeat4 :: proc(x: simd.f32x4) -> simd.f32x4 {
	return x - simd.floor(x)
}

// Four-lane bilinear setup of wrapped coordinates, matching the scalar order
// exactly: texel = wrap*extent - .5; base = floor(texel); fraction = texel -
// base.
bilinear_coordinates4 :: proc(
	wrap_u, wrap_v: simd.f32x4,
	width, height: f32,
) -> (
	base_x, base_y: [4]i32,
	fraction_x, fraction_y: simd.f32x4,
) {
	texel_x := wrap_u * width - 0.5
	texel_y := wrap_v * height - 0.5
	floor_x := simd.floor(texel_x)
	floor_y := simd.floor(texel_y)
	base_x = transmute([4]i32)(cast(simd.i32x4)(floor_x))
	base_y = transmute([4]i32)(cast(simd.i32x4)(floor_y))
	fraction_x = texel_x - floor_x
	fraction_y = texel_y - floor_y
	return base_x, base_y, fraction_x, fraction_y
}

// Tangent-space perturb: axis normalize (zero-guarded),
// bitangent = cross(normal, axis) * handedness, combination normalize
// (zero-guarded). Guards select 0 after computing, matching the scalar
// `len == 0 ? 0 : x / len` bit-for-bit.
perturb_normals :: proc(
	nx, ny, nz, tx, ty, tz, tw, mx, my, mz: $T/#simd[$N]f32,
) -> (
	ox, oy, oz: T,
) {
	ax, ay, az := normalize(tx, ty, tz)
	in_x, in_y, in_z := nx, ny, nz
	bit_x := (in_y * az - in_z * ay) * tw
	bit_y := (in_z * ax - in_x * az) * tw
	bit_z := (in_x * ay - in_y * ax) * tw
	comb_x := ax * mx + bit_x * my + in_x * mz
	comb_y := ay * mx + bit_y * my + in_y * mz
	comb_z := az * mx + bit_z * my + in_z * mz
	return normalize(comb_x, comb_y, comb_z)
}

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

// IBL reflection: r = n * (2 * view_dot) - view.
reflection :: proc(
	nx, ny, nz, vdx, vdy, vdz, view_dot: $T/#simd[$N]f32,
) -> (
	rnx, rny, rnz: T,
) {
	twice := 2 * view_dot
	rnx = nx * twice - vdx
	rny = ny * twice - vdy
	rnz = nz * twice - vdz
	return rnx, rny, rnz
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
// x from -6.5 to 0): 2^(steps/32) from the table times a cubic for the rest.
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

// Split-sum DFG fit matching integrate_brdf_approx: saturate inputs, linear head,
// then the exp of LN2 * x that linalg.exp2 takes.
brdf_dfg :: proc(view_dot, roughness: $T/#simd[$N]f32) -> (dfg_x, dfg_y: T) {
	nv := simd.clamp(view_dot, 0, 1)
	rough := simd.clamp(roughness, 0, 1)
	r_x := 1 - rough
	r_y := 0.0425 - 0.0275 * rough
	r_z := 1.04 - 0.572 * rough
	r_w := -0.04 + 0.022 * rough
	exp_fit := exp(T(linalg.LN2) * (-9.28 * nv))
	r_x_sq := r_x * r_x
	a004 := simd.min(r_x_sq, exp_fit) * r_x + r_y
	dfg_x = simd.max(-1.04 * a004 + r_z, 0)
	dfg_y = simd.max(1.04 * a004 + r_w, 0)
	return dfg_x, dfg_y
}

// Four-lane diffuse apply: gain = ambient + max(dot, 0) * sun; out = c * gain.
apply_light_dot4 :: proc(
	red, green, blue, dot: simd.f32x4,
	ambient: f32,
	sun: simd.f32x4,
) -> (
	out_red, out_green, out_blue: simd.f32x4,
) {
	diffuse := simd.max(dot, 0)
	gain := ambient + diffuse * sun
	out_red = red * gain
	out_green = green * gain
	out_blue = blue * gain
	return out_red, out_green, out_blue
}

// Four-lane sRGB pack matching to_argb exactly: clamp to [0, 1], scale by
// 255, round half up (truncating conversion), pack 0xFFRRGGBB.
quantize_pack4 :: proc(red, green, blue: simd.f32x4) -> [4]u32 {
	quantize :: proc(value: simd.f32x4) -> [4]i32 {
		clamped := simd.clamp(value, 0, 1)
		// (clamped * 255 + 0.5) truncated == round half up on [0, 255].
		return transmute([4]i32)(cast(simd.i32x4)(clamped * 255 + 0.5))
	}

	r := quantize(red)
	g := quantize(green)
	b := quantize(blue)
	out: [4]u32
	for lane in 0 ..< 4 {
		out[lane] =
			0xFF000000 |
			u32((r[lane] & 0xFF) << 16) |
			u32((g[lane] & 0xFF) << 8) |
			u32(b[lane] & 0xFF)
	}
	return out
}
