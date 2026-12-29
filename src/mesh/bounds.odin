package mesh

import "src:vmath"

// The smallest box around a set of points.
Bounds :: struct {
	min, max: vmath.Vec3,
}

EMPTY_BOUNDS :: Bounds{{max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}}

grow :: proc(box: ^Bounds, positions: []vmath.Vec3) {
	for position in positions {
		for axis in 0 ..< 3 {
			box.min[axis] = min(box.min[axis], position[axis])
			box.max[axis] = max(box.max[axis], position[axis])
		}
	}
}
