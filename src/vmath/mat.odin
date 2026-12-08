package vmath

import cm "core:math"

// Column-major 4x4 matrix: m[col] is column `col`, so element (row, col) is
// m[col][row]. Same layout and multiply order as the C++ `Mat4f`.
Mat4f :: distinct [4]Vec4f

PI_F32 :: f32(cm.PI)

// Element (row, col) under the column-major convention above.
at :: proc(m: Mat4f, row, col: int) -> f32 {
	return m[col][row]
}

identity4f :: proc() -> Mat4f {
	return Mat4f{{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}, {0, 0, 0, 1}}
}

// Translation lives in the last column under the column-vector convention.
translation4f :: proc(offset: Vec3f) -> Mat4f {
	result := identity4f()
	result[3] = {offset.x, offset.y, offset.z, 1}
	return result
}

rotation_y4f :: proc(angle: f32) -> Mat4f {
	sine := cm.sin(angle)
	cosine := cm.cos(angle)
	return Mat4f{{cosine, 0, -sine, 0}, {0, 1, 0, 0}, {sine, 0, cosine, 0}, {0, 0, 0, 1}}
}

// Right-handed world/view space (+X right, +Y up, -Z forward into the
// screen): a point in front of the camera gets a negative view z.
look_at4f :: proc(eye, target, up: Vec3f) -> Mat4f {
	forward := normalize(target - eye)
	right := normalize(cross(forward, up))
	camera_up := cross(right, forward)
	return Mat4f {
		{right.x, camera_up.x, -forward.x, 0},
		{right.y, camera_up.y, -forward.y, 0},
		{right.z, camera_up.z, -forward.z, 0},
		{-dot(right, eye), -dot(camera_up, eye), dot(forward, eye), 1},
	}
}

// Reverse-Z perspective from a precomputed focal length (cot(fov_y / 2)).
// Near maps to z_ndc = 1, far to z_ndc = 0. Invalid parameters yield identity.
perspective_reverse_z_from_focal4f :: proc(focal, aspect, z_near, z_far: f32) -> Mat4f {
	if !(z_far > z_near) || !(z_near > 0) || !(aspect > 0) || !(focal > 0) {
		return identity4f()
	}

	depth_scale := z_near / (z_far - z_near)
	depth_offset := z_near * z_far / (z_far - z_near)
	return Mat4f {
		{focal / aspect, 0, 0, 0},
		{0, focal, 0, 0},
		{0, 0, depth_scale, -1},
		{0, 0, depth_offset, 0},
	}
}

// Runtime FOV wrapper; uses libm tan, the compile-time form above is exact.
perspective_reverse_z4f :: proc(fov_y, aspect, z_near, z_far: f32) -> Mat4f {
	if !(fov_y > 0) || !(fov_y < PI_F32) {
		return identity4f()
	}

	focal := 1 / cm.tan(fov_y * 0.5)
	return perspective_reverse_z_from_focal4f(focal, aspect, z_near, z_far)
}

// Reverse-Z orthographic: linear in view depth, w_c = 1. Invalid parameters
// yield identity.
ortho_reverse_z4f :: proc(left, right, bottom, top, z_near, z_far: f32) -> Mat4f {
	if !(right > left) || !(top > bottom) || !(z_far > z_near) || !(z_near > 0) {
		return identity4f()
	}

	width := right - left
	height := top - bottom
	depth := z_far - z_near
	return Mat4f {
		{2 / width, 0, 0, 0},
		{0, 2 / height, 0, 0},
		{0, 0, 1 / depth, 0},
		{-(right + left) / width, -(top + bottom) / height, z_far / depth, 1},
	}
}

mul_mat_vec :: proc(m: Mat4f, v: Vec4f) -> Vec4f {
	return m[0] * v.x + m[1] * v.y + m[2] * v.z + m[3] * v.w
}

mul_mat_mat :: proc(a, b: Mat4f) -> Mat4f {
	result: Mat4f
	for column in 0 ..< 4 {
		bc := b[column]
		result[column] = a[0] * bc.x + a[1] * bc.y + a[2] * bc.z + a[3] * bc.w
	}
	return result
}

mul :: proc {
	mul_mat_vec,
	mul_mat_mat,
}
