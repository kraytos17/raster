package gltf

import "core:testing"
import "src:mesh"
import "src:vmath"

// A roof of two slopes faces up as a whole. With a floor it is closed.
@(test)
test_one_sided_models_are_told_from_closed_ones :: proc(t: ^testing.T) {
	roof: mesh.Mesh
	defer mesh.destroy(&roof)
	append(
		&roof.positions,
		vmath.Vec3{-1, 0, 0},
		vmath.Vec3{1, 0, 0},
		vmath.Vec3{0, 1, 1},
		vmath.Vec3{0, 1, -1},
	)
	append(&roof.indices, 0, 2, 3, 1, 3, 2)
	testing.expect(t, is_one_sided({{mesh = roof}}), "roof")
	append(&roof.indices, 0, 1, 2, 0, 3, 1)
	testing.expect(t, !is_one_sided({{mesh = roof}}), "closed")
	testing.expect(t, !is_one_sided({}), "nothing")
}
