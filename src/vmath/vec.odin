package vmath

import cm "core:math"

Vec2f :: distinct [2]f32
Vec3f :: distinct [3]f32
Vec4f :: distinct [4]f32

dot :: proc {
	dot2,
	dot3,
	dot4,
}

dot2 :: proc(a, b: Vec2f) -> f32 {
	return a.x * b.x + a.y * b.y
}

dot3 :: proc(a, b: Vec3f) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

dot4 :: proc(a, b: Vec4f) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
}

cross :: proc(a, b: Vec3f) -> Vec3f {
	return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

length_squared :: proc(a: Vec3f) -> f32 {
	return dot(a, a)
}

length :: proc(a: Vec3f) -> f32 {
	return cm.sqrt(length_squared(a))
}

// Normalizes to unit length; the zero vector normalizes to the zero vector
// instead of producing NaNs (callers rely on well-defined output).
// NOTE: per-component division, not multiplication by a reciprocal:
// x * (1/len) rounds twice and is not bit-identical to x / len.
normalize :: proc(a: Vec3f) -> Vec3f {
	len := length(a)
	if len == 0 {
		return {}
	}
	return {a.x / len, a.y / len, a.z / len}
}

// Weighted sum a*w0 + b*w1 + c*w2, left-to-right like the C++ lerp3.
// Works for f32 and any Vec*f (element-wise).
lerp3 :: proc(a, b, c: $T, w0, w1, w2: f32) -> T {
	return a * w0 + b * w1 + c * w2
}

// a + (b - a) * t, element-wise for vectors and arrays (mirrors raster::lerp).
lerp :: proc(a, b: $T, t: f32) -> T {
	return a + (b - a) * t
}

xyz :: proc(v: Vec4f) -> Vec3f {
	return {v.x, v.y, v.z}
}

// Clamp to [0, 1]; mirrors raster::saturate.
saturate :: proc(value: f32) -> f32 {
	return clamp(value, 0, 1)
}
