package assets

import cm "core:math"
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

@(test)
test_tiled_grid_and_chunks :: proc(t: ^testing.T) {
	mesh := make_grid_mesh(2, 3, 30, -0.5, -90, 8)
	defer mesh_destroy(&mesh)

	tiled := make_grid_mesh_tiled(2, 3, 30, -0.5, -90, 8, 8)
	defer mesh_destroy(&tiled)
	// Same vertices as the untiled grid, same triangle count, different order.
	testing.expect_value(t, len(tiled.indices), len(mesh.indices))
	testing.expect_value(t, len(tiled.positions), len(mesh.positions))
	for i in 0 ..< len(tiled.positions) {
		testing.expect_value(t, tiled.positions[i], mesh.positions[i])
	}

	// Degenerate requested sizes build nothing, mirroring the C++ early-out.
	zero_chunk := make_grid_mesh_tiled(0, 3, 30, -0.5, -90, 8, 8)
	defer mesh_destroy(&zero_chunk)
	testing.expect_value(t, len(zero_chunk.indices), 0)

	chunks := make_scene_chunks(&mesh, 4)
	defer delete(chunks)
	testing.expect_value(t, len(chunks), 3) // 12 tris in chunks of 4
	testing.expect(t, valid_scene_chunks(chunks[:], 12), "chunks cover the mesh exactly")
	for chunk, index in chunks {
		testing.expect_value(t, chunk.first_triangle, index * 4)
		testing.expect_value(t, chunk.triangle_count, 4)
		testing.expect(t, chunk.bounds_radius >= 0, "non-negative radius")
		testing.expect_value(t, chunk_distance_to(chunk, chunk.bounds_center), f32(0))
	}

	empty_chunks := make_scene_chunks(&mesh, 0)
	defer delete(empty_chunks)
	testing.expect_value(t, len(empty_chunks), 0)
	testing.expect(t, valid_scene_chunks(empty_chunks[:], 0), "empty is vacuously valid")
	testing.expect(t, !valid_scene_chunks(chunks[:1], 12), "partial coverage is invalid")

	// A small chunk around the origin survives identity; a far-away one is
	// rejected; NaN radius keeps the chunk conservatively.
	identity := vmath.Mat4f{{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}, {0, 0, 0, 1}}
	near_chunk := SceneChunk {
		first_triangle = 0,
		triangle_count = 1,
		bounds_center  = {0, 0, 0.5},
		bounds_radius  = 1,
	}
	testing.expect(t, !chunk_outside_clip_frustum(identity, near_chunk), "near chunk kept")

	far_chunk := SceneChunk {
		first_triangle = 0,
		triangle_count = 1,
		bounds_center  = {10000, 0, 0},
		bounds_radius  = 1,
	}
	testing.expect(t, chunk_outside_clip_frustum(identity, far_chunk), "far chunk rejected")

	bad := near_chunk
	bad.bounds_radius = cm.sqrt(f32(-1))
	testing.expect(t, !chunk_outside_clip_frustum(identity, bad), "NaN radius keeps chunk")
}
