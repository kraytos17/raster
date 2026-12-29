package wide

import "core:math/linalg"
import "core:simd"

// Shading combinations built on the lane math in math.odin.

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


// IBL reflection: r = n * (2 * view_dot) - view.
reflection :: proc(nx, ny, nz, vdx, vdy, vdz, view_dot: $T/#simd[$N]f32) -> (rnx, rny, rnz: T) {
	twice := 2 * view_dot
	rnx = nx * twice - vdx
	rny = ny * twice - vdy
	rnz = nz * twice - vdz
	return rnx, rny, rnz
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

// Diffuse apply: gain = ambient + max(dot, 0) * sun; out = c * gain.
apply_light_dot :: proc(
	red, green, blue, dot: $T/#simd[$N]f32,
	ambient: f32,
	sun: T,
) -> (
	out_red, out_green, out_blue: T,
) {
	diffuse := simd.max(dot, 0)
	gain := ambient + diffuse * sun
	out_red = red * gain
	out_green = green * gain
	out_blue = blue * gain
	return out_red, out_green, out_blue
}

// Clamp each channel to [0, 1], scale by 255, round half up (truncating
// conversion), pack 0xFFRRGGBB.
quantize_pack :: proc(red, green, blue: $T/#simd[$N]f32) -> [N]u32 {
	Bytes :: #simd[N]u32
	quantize :: #force_inline proc(value: $T/#simd[$N]f32) -> #simd[N]u32 {
		clamped := simd.clamp(value, 0, 1)
		// (clamped * 255 + 0.5) truncated == round half up on [0, 255].
		return transmute(#simd[N]u32)(cast(#simd[N]i32)(clamped * 255 + 0.5))
	}

	r, g, b := quantize(red), quantize(green), quantize(blue)
	packed := Bytes(0xFF000000) | simd.shl(r, Bytes(16)) | simd.shl(g, Bytes(8)) | b
	return simd.to_array(packed)
}
