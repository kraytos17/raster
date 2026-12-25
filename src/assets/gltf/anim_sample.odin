package gltf

import "core:math"
import "src:vmath"

@(private)
slerp :: proc(a, b: vmath.Vec4, t: f32) -> vmath.Vec4 {
	dot := a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
	end := b
	if dot < 0 {
		dot = -dot
		end = {-end.x, -end.y, -end.z, -end.w}
	}
	if dot > 0.9995 {
		lerped := vmath.Vec4 {
			a.x + (end.x - a.x) * t,
			a.y + (end.y - a.y) * t,
			a.z + (end.z - a.z) * t,
			a.w + (end.w - a.w) * t,
		}

		len_sq :=
			lerped.x * lerped.x + lerped.y * lerped.y + lerped.z * lerped.z + lerped.w * lerped.w
		if len_sq <= 0 {
			return a
		}

		inv_len := 1 / math.sqrt(len_sq)
		return {lerped.x * inv_len, lerped.y * inv_len, lerped.z * inv_len, lerped.w * inv_len}
	}

	theta := math.acos(clamp(dot, -1, 1))
	sin_theta := math.sin(theta)
	wa := math.sin((1 - t) * theta) / sin_theta
	wb := math.sin(t * theta) / sin_theta
	return {
		a.x * wa + end.x * wb,
		a.y * wa + end.y * wb,
		a.z * wa + end.z * wb,
		a.w * wa + end.w * wb,
	}
}

// Finds the segment containing time_s; returns (index, alpha) with the
// sample taken between keys index and index+1 (alpha 0 at/before the first
// key, 1 past the last).
@(private)
sampler_segment :: proc(sampler: ^Sampler, time_s: f32) -> (int, f32) {
	if len(sampler.times) <= 1 || time_s <= sampler.times[0] {
		return 0, 0
	}

	last := len(sampler.times) - 1
	if time_s >= sampler.times[last] {
		return last, 0
	}
	for i in 0 ..< last {
		if time_s < sampler.times[i + 1] {
			span := sampler.times[i + 1] - sampler.times[i]
			alpha := (time_s - sampler.times[i]) / span if span > 0 else 0
			return i, alpha
		}
	}
	return last, 0
}

// Cubic Hermite over [inTangent, value, outTangent] triplets per key.
// Returns components in x..w by index; untouched components are 1.
@(private)
sample_cubic :: proc(sampler: ^Sampler, time_s: f32) -> vmath.Vec4 {
	comps := sampler.components
	stride := comps * 3
	values := [4]f32{1, 1, 1, 1}
	index, u := sampler_segment(sampler, time_s)
	last := len(sampler.times) - 1
	if index >= last {
		for c in 0 ..< comps {
			values[c] = sampler.output[last * stride + comps + c]
		}
		return {values[0], values[1], values[2], values[3]}
	}

	dt := sampler.times[index + 1] - sampler.times[index]
	if dt == 0 {
		for c in 0 ..< comps {
			values[c] = sampler.output[index * stride + comps + c]
		}
		return {values[0], values[1], values[2], values[3]}
	}

	u2 := u * u
	u3 := u2 * u
	h00 := 2 * u3 - 3 * u2 + 1
	h10 := u3 - 2 * u2 + u
	h01 := -2 * u3 + 3 * u2
	h11 := u3 - u2
	for c in 0 ..< comps {
		v0 := sampler.output[index * stride + comps + c]
		m0 := sampler.output[index * stride + 2 * comps + c]
		v1 := sampler.output[(index + 1) * stride + comps + c]
		m1 := sampler.output[(index + 1) * stride + c]
		values[c] = h00 * v0 + dt * h10 * m0 + h01 * v1 + dt * h11 * m1
	}
	return {values[0], values[1], values[2], values[3]}
}

// Generic per-component sampling into out (morph weights: arbitrary
// component counts). Linear/Step/CUBICSPLINE per component.
@(private)
sample_all :: proc(sampler: ^Sampler, time_s: f32, out: []f32) {
	comps := min(len(out), sampler.components)
	if sampler.interpolation == .CubicSpline {
		stride := sampler.components * 3
		index, u := sampler_segment(sampler, time_s)
		last := len(sampler.times) - 1
		if index >= last {
			for c in 0 ..< comps {
				out[c] = sampler.output[last * stride + sampler.components + c]
			}
			return
		}

		dt := sampler.times[index + 1] - sampler.times[index]
		if dt == 0 {
			for c in 0 ..< comps {
				out[c] = sampler.output[index * stride + sampler.components + c]
			}
			return
		}

		u2 := u * u
		u3 := u2 * u
		h00 := 2 * u3 - 3 * u2 + 1
		h10 := u3 - 2 * u2 + u
		h01 := -2 * u3 + 3 * u2
		h11 := u3 - u2
		for c in 0 ..< comps {
			v0 := sampler.output[index * stride + sampler.components + c]
			m0 := sampler.output[index * stride + 2 * sampler.components + c]
			v1 := sampler.output[(index + 1) * stride + sampler.components + c]
			m1 := sampler.output[(index + 1) * stride + c]
			out[c] = h00 * v0 + dt * h10 * m0 + h01 * v1 + dt * h11 * m1
		}
		return
	}

	index, alpha := sampler_segment(sampler, time_s)
	base := index * sampler.components
	next := min(index + 1, len(sampler.times) - 1) * sampler.components
	factor := alpha
	if sampler.interpolation == .Step {
		factor = 0
	}
	for c in 0 ..< comps {
		out[c] = sampler.output[base + c] * (1 - factor) + sampler.output[next + c] * factor
	}
}

@(private)
sample_vec :: proc(sampler: ^Sampler, time_s: f32) -> vmath.Vec4 {
	if sampler.interpolation == .CubicSpline {
		return sample_cubic(sampler, time_s)
	}

	index, alpha := sampler_segment(sampler, time_s)
	comps := sampler.components
	base := index * comps
	next := min(index + 1, len(sampler.times) - 1) * comps
	factor := alpha
	if sampler.interpolation == .Step {
		factor = 0
	}

	out: vmath.Vec4
	values := [4]f32{1, 1, 1, 1}
	for c in 0 ..< comps {
		values[c] = sampler.output[base + c] * (1 - factor) + sampler.output[next + c] * factor
	}

	out = {values[0], values[1], values[2], values[3]}
	return out
}

@(private)
sample_rotation :: proc(sampler: ^Sampler, time_s: f32) -> vmath.Vec4 {
	if sampler.interpolation == .CubicSpline {
		raw := sample_cubic(sampler, time_s)
		len_sq := raw.x * raw.x + raw.y * raw.y + raw.z * raw.z + raw.w * raw.w
		if len_sq <= 0 {
			return {0, 0, 0, 1}
		}

		inv_len := 1 / math.sqrt(len_sq)
		return {raw.x * inv_len, raw.y * inv_len, raw.z * inv_len, raw.w * inv_len}
	}

	index, alpha := sampler_segment(sampler, time_s)
	comps := sampler.components
	base := index * comps
	next := min(index + 1, len(sampler.times) - 1) * comps
	a := vmath.Vec4 {
		sampler.output[base],
		sampler.output[base + 1],
		sampler.output[base + 2],
		sampler.output[base + 3],
	}
	if sampler.interpolation == .Step || alpha == 0 {
		return a
	}
	b := vmath.Vec4 {
		sampler.output[next],
		sampler.output[next + 1],
		sampler.output[next + 2],
		sampler.output[next + 3],
	}
	return slerp(a, b, alpha)
}
