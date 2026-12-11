package assets

import "core:slice"
import "core:testing"
import "src:vmath"

@(test)
test_grid_mesh_layout :: proc(t: ^testing.T) {
	mesh := make_grid_mesh(2, 3, 30, -0.5, -90, 8)
	defer mesh_destroy(&mesh)

	testing.expect_value(t, len(mesh.indices), 2 * 3 * 6) // 2 tris/cell, 3 indices each
	testing.expect_value(t, len(mesh.positions), 3 * 4)
	testing.expect_value(t, len(mesh.normals), 3 * 4)
	testing.expect_value(t, len(mesh.uvs), 3 * 4)
	testing.expect_value(t, len(mesh.tangents), 3 * 4)

	for position in mesh.positions {
		testing.expect_value(t, position.y, f32(0))
		testing.expect(t, position.x >= -30 && position.x <= 30, "x within extent")
	}
	for normal in mesh.normals {
		testing.expect_value(t, normal, vmath.Vec3f{0, 1, 0})
	}
	for tangent in mesh.tangents {
		testing.expect_value(t, tangent, vmath.Vec4f{1, 0, 0, -1})
	}

	// Corners: u/v extremes map to extent and repeat extremes.
	testing.expect_value(t, mesh.positions[0], vmath.Vec3f{-30, 0, -90})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3f{30, 0, -90})
	testing.expect_value(t, mesh.positions[9], vmath.Vec3f{-30, 0, -0.5})
	testing.expect_value(t, mesh.uvs[0], vmath.Vec2f{0, 0})
	testing.expect_value(t, mesh.uvs[2], vmath.Vec2f{8, 0})
	testing.expect_value(t, mesh.uvs[11], vmath.Vec2f{8, 8})

	// First cell winding mirrors the C++ oracle verbatim.
	testing.expect(
		t,
		slice.equal(mesh.indices[0:6], []u32{3, 4, 1, 3, 1, 0}),
		"first cell winding",
	)

	empty := make_grid_mesh(0, 3, 30, -0.5, -90, 8)
	defer mesh_destroy(&empty)
	testing.expect_value(t, len(empty.indices), 0)
	testing.expect_value(t, len(empty.positions), 0)
}
