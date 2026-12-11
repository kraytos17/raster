package wide

import simd "core:simd"
import "core:sync"
import "core:sys/info"

foreign import libm "system:m"

@(private)
_avx2_once: sync.Once

@(private)
_avx2_cached: bool

cpu_has_avx2 :: proc() -> bool {
	when ODIN_ARCH != .amd64 {
		return false
	} else {
		sync.once_do(&_avx2_once, proc() {
			_avx2_cached = .avx2 in info.cpu_features()
		})
		return _avx2_cached
	}
}

// Eight-lane barycentric weights: w0 = e1*inv, w1 = e2*inv,
// w2 = 1-(w0+w1), the exact scalar op order per lane. Needs AVX2 at the
// call site (see cpu_has_avx2); the SSE2 baseline cannot express f32x8.
@(enable_target_feature = "avx2")
barycentric_weights8 :: proc(e1, e2: simd.f32x8, inv_area: f32) -> (w0, w1, w2: simd.f32x8) {
	w0 = e1 * inv_area
	w1 = e2 * inv_area
	w2 = 1 - (w0 + w1)
	return w0, w1, w2
}

@(private = "file")
foreign libm {
	exp2f :: proc "c" (x: f32) -> f32 ---
}

// Four-lane quad math with the exact scalar operation order per lane, so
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

// Four-lane bilinear coordinate setup matching the scalar order exactly:
// wrap = x - floor(x); texel = wrap*extent - .5; base = floor(texel);
// fraction = texel - base.
bilinear_coordinates4 :: proc(
	u, v: simd.f32x4,
	width, height: f32,
) -> (
	base_x, base_y: [4]i32,
	fraction_x, fraction_y: simd.f32x4,
) {
	wrap_u := u - simd.floor(u)
	wrap_v := v - simd.floor(v)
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

// Four-lane tangent-space perturb: axis normalize (zero-guarded),
// bitangent = cross(normal, axis) * handedness, combination normalize
// (zero-guarded). Guards select 0 after computing, matching the scalar
// `len == 0 ? 0 : x / len` bit-for-bit.
perturb_normals4 :: proc(
	nx, ny, nz, tx, ty, tz, tw, mx, my, mz: simd.f32x4,
) -> (
	ox, oy, oz: simd.f32x4,
) {
	ax, ay, az := normalize4(tx, ty, tz)
	in_x, in_y, in_z := nx, ny, nz
	bit_x := (in_y * az - in_z * ay) * tw
	bit_y := (in_z * ax - in_x * az) * tw
	bit_z := (in_x * ay - in_y * ax) * tw
	comb_x := ax * mx + bit_x * my + in_x * mz
	comb_y := ay * mx + bit_y * my + in_y * mz
	comb_z := az * mx + bit_z * my + in_z * mz
	return normalize4(comb_x, comb_y, comb_z)
}

// Zero-guarding normalize: 0 / 0 is NaN, so select 0 where the length is 0.
normalize4 :: proc(vx, vy, vz: simd.f32x4) -> (ox, oy, oz: simd.f32x4) {
	zero := simd.f32x4(0)
	len_sq := vx * vx + vy * vy + vz * vz
	len := simd.sqrt(len_sq)
	nonzero := simd.lanes_ne(len, 0)
	ox = simd.select(nonzero, vx / len, zero)
	oy = simd.select(nonzero, vy / len, zero)
	oz = simd.select(nonzero, vz / len, zero)
	return ox, oy, oz
}

// Four-lane IBL reflection: r = n * (2 * view_dot) - view.
reflection4 :: proc(
	nx, ny, nz, vdx, vdy, vdz, view_dot: simd.f32x4,
) -> (
	rnx, rny, rnz: simd.f32x4,
) {
	twice := 2 * view_dot
	rnx = nx * twice - vdx
	rny = ny * twice - vdy
	rnz = nz * twice - vdz
	return rnx, rny, rnz
}

// Four-lane octahedral encode to [0, 1]^2 with lower-hemisphere fold.
// sign(0) is +1; the zero vector maps to the center.
octahedral_encode4 :: proc(dx, dy, dz: simd.f32x4) -> (out_u, out_v: simd.f32x4) {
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
	sign_x := simd.select(neg_x, simd.f32x4(-1), simd.f32x4(1))
	sign_y := simd.select(neg_y, simd.f32x4(-1), simd.f32x4(1))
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

// Four-lane split-sum DFG fit matching integrate_brdf_approx: saturate
// inputs, linear head, one scalar exp2 per lane (same libm call on the same
// input bits), then the min/max tail in the same order.
brdf_dfg4 :: proc(view_dot, roughness: simd.f32x4) -> (dfg_x, dfg_y: simd.f32x4) {
	nv := simd.clamp(view_dot, 0, 1)
	rough := simd.clamp(roughness, 0, 1)
	r_x := 1 - rough
	r_y := 0.0425 - 0.0275 * rough
	r_z := 1.04 - 0.572 * rough
	r_w := -0.04 + 0.022 * rough
	exponent := transmute([4]f32)(-9.28 * nv)
	fitted: [4]f32
	for lane in 0 ..< 4 {
		fitted[lane] = exp2f(exponent[lane])
	}

	exp_fit := transmute(simd.f32x4)fitted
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
