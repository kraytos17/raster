package vmath

import cm "core:math"

// Octahedral direction encoding to [0, 1]^2 with lower-hemisphere fold.
// sign(0) is +1; a zero vector maps to the center.
octahedral_encode :: proc(direction: Vec3) -> Vec2 {
	extent := abs(direction.x) + abs(direction.y) + abs(direction.z)
	scale: f32 = extent > 0 ? 1 / extent : 0
	folded_x := direction.x * scale
	folded_y := direction.y * scale
	folded_z := direction.z * scale
	sign_x: f32 = folded_x < 0 ? -1 : 1
	sign_y: f32 = folded_y < 0 ? -1 : 1
	if folded_z >= 0 {
		return {folded_x * 0.5 + 0.5, folded_y * 0.5 + 0.5}
	}
	return {(1 - abs(folded_y)) * sign_x * 0.5 + 0.5, (1 - abs(folded_x)) * sign_y * 0.5 + 0.5}
}

// Folds the lower hemisphere of the octahedron over the upper one.
@(private = "file")
octahedron_fold :: proc(x, y: f64) -> (f64, f64) {
	sx: f64 = 1.0 if x >= 0 else -1.0
	sy: f64 = 1.0 if y >= 0 else -1.0
	return (1.0 - abs(y)) * sx, (1.0 - abs(x)) * sy
}

@(private = "file")
normalize_or_zero :: proc(v: [3]f64) -> [3]f64 {
	length := cm.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
	return {} if length == 0 else v / length
}

// Unit direction of the octahedral map at `u`, `v`.
octahedral_decode :: proc(u, v: f64) -> [3]f64 {
	x := u * 2.0 - 1.0
	y := v * 2.0 - 1.0
	z := 1.0 - abs(x) - abs(y)
	if z < 0 {
		x, y = octahedron_fold(x, y)
	}
	return normalize_or_zero({x, y, z})
}

// Octahedral coordinates of a direction, in f64.
octahedral_uv :: proc(direction: [3]f64) -> (u, v: f64) {
	n := normalize_or_zero(direction)
	n /= abs(n.x) + abs(n.y) + abs(n.z)
	x, y := n.x, n.y
	if n.z < 0 {
		x, y = octahedron_fold(x, y)
	}
	return x * 0.5 + 0.5, y * 0.5 + 0.5
}

// Texel holding (x, y), which may be one texel outside an octahedral map.
octahedral_fold :: proc(x, y, width, height: int) -> (folded_x, folded_y: int) {
	folded_x, folded_y = x, y
	if folded_x < 0 || folded_x >= width {
		folded_x = clamp(folded_x, 0, width - 1)
		folded_y = height - 1 - folded_y
	}
	if folded_y < 0 || folded_y >= height {
		folded_y = clamp(folded_y, 0, height - 1)
		folded_x = width - 1 - folded_x
	}
	return
}
