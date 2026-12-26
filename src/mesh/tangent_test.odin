package mesh

import "core:testing"
import "src:vmath"

// Posing recomputes tangents every frame: the new ones must replace the old.
@(test)
test_recomputed_tangents_replace_the_old :: proc(t: ^testing.T) {
	mesh: Mesh
	defer destroy(&mesh)
	append(&mesh.positions, vmath.Vec3{0, 0, 0}, vmath.Vec3{1, 0, 0}, vmath.Vec3{0, 1, 0})
	append(&mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&mesh.uvs, vmath.Vec2{0, 0}, vmath.Vec2{1, 0}, vmath.Vec2{0, 1})
	append(&mesh.indices, 0, 1, 2)
	compute_tangent_frames(&mesh)
	testing.expect_value(t, mesh.tangents[0], vmath.Vec4{1, 0, 0, 1})

	// Turned a quarter around the normal.
	mesh.positions[1], mesh.positions[2] = {0, 1, 0}, {-1, 0, 0}
	compute_tangent_frames(&mesh)
	testing.expect_value(t, len(mesh.tangents), 3)
	testing.expect_value(t, mesh.tangents[0], vmath.Vec4{0, 1, 0, 1})
}
