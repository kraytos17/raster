package vmath

import "core:math/linalg"

Vec2 :: distinct [2]f32

Vec3 :: distinct [3]f32

Vec4 :: distinct [4]f32

dot :: proc {
	dot2,
	dot3,
	dot4,
}

dot2 :: proc(a, b: Vec2) -> f32 {
	return linalg.dot(a, b)
}

dot3 :: proc(a, b: Vec3) -> f32 {
	return linalg.dot(a, b)
}

dot4 :: proc(a, b: Vec4) -> f32 {
	return linalg.dot(a, b)
}

cross :: proc(a, b: Vec3) -> Vec3 {
	return linalg.cross(a, b)
}

length_squared :: proc(a: Vec3) -> f32 {
	return linalg.length2(a)
}

length :: proc(a: Vec3) -> f32 {
	return linalg.length(a)
}

// Normalizes to unit length; the zero vector normalizes to the zero vector
// instead of producing NaNs (callers rely on well-defined output).
// NOTE: per-component division, not multiplication by a reciprocal:
// x * (1/len) rounds twice and is not bit-identical to x / len.
normalize :: proc(a: Vec3) -> Vec3 {
	return linalg.normalize(a)
}

// a + (b - a) * t, element-wise for vectors and arrays.
lerp :: proc(a, b: $T, t: f32) -> T {
	return a + (b - a) * t
}

// Clamp to [0, 1].
saturate :: proc(value: f32) -> f32 {
	return linalg.saturate(value)
}
