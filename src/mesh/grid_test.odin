package mesh

import cm "core:math"
import "core:slice"
import "core:testing"
import "src:vmath"

@(test)
test_grid_is_a_flat_upward_facing_sheet :: proc(t: ^testing.T) {
	mesh := make_grid(2, 3, 30, -0.5, -90, 8)
	defer destroy(&mesh)
	testing.expect_value(t, len(mesh.indices), 2 * 3 * 6)
	testing.expect_value(t, len(mesh.positions), 3 * 4)

	mins, maxs := mesh.positions[0], mesh.positions[0]
	for p in mesh.positions {
		for c in 0 ..< 3 {
			mins[c], maxs[c] = min(mins[c], p[c]), max(maxs[c], p[c])
		}
	}
	testing.expect_value(t, mins, vmath.Vec3{-30, 0, -90})
	testing.expect_value(t, maxs, vmath.Vec3{30, 0, -0.5})
	uv_max: vmath.Vec2
	for uv in mesh.uvs {
		uv_max = {max(uv_max.x, uv.x), max(uv_max.y, uv.y)}
	}
	testing.expect_value(t, uv_max, vmath.Vec2{8, 8})

	for i := 0; i < len(mesh.indices); i += 3 {
		a := mesh.positions[mesh.indices[i]]
		face := vmath.cross(
			mesh.positions[mesh.indices[i + 1]] - a,
			mesh.positions[mesh.indices[i + 2]] - a,
		)
		testing.expect(t, face.y > 0, "wound toward +Y")
	}

	// The written tangents are what the geometry and UVs imply.
	written := slice.clone(mesh.tangents[:])
	defer delete(written)
	compute_tangent_frames(&mesh)
	for tangent, i in mesh.tangents {
		testing.expect_value(t, written[i], tangent)
		testing.expect_value(t, mesh.normals[i], vmath.Vec3{0, 1, 0})
	}
}

// The tiled grid draws the same triangles in another order.
@(test)
test_tiled_grid_reorders_the_same_triangles :: proc(t: ^testing.T) {
	plain := make_grid(5, 4, 30, -0.5, -90, 8)
	defer destroy(&plain)
	tiled := make_grid_tiled(5, 4, 30, -0.5, -90, 8, 2)
	defer destroy(&tiled)
	testing.expect(t, slice.equal(tiled.positions[:], plain.positions[:]), "vertices")
	testing.expect_value(t, len(tiled.indices), len(plain.indices))

	triangles :: proc(mesh: ^Mesh) -> [][3]u32 {
		out := make([][3]u32, len(mesh.indices) / 3)
		for &tri, i in out {
			tri = {mesh.indices[i * 3], mesh.indices[i * 3 + 1], mesh.indices[i * 3 + 2]}
		}
		slice.sort_by(out, proc(a, b: [3]u32) -> bool {
			return a.x < b.x if a.x != b.x else (a.y < b.y if a.y != b.y else a.z < b.z)
		})
		return out
	}
	a, b := triangles(&plain), triangles(&tiled)
	defer delete(a)
	defer delete(b)
	testing.expect(t, slice.equal(a, b), "same triangle set")
	// The first tile is 2x2 quads: its second row starts before the first row ends.
	testing.expect(t, !slice.equal(tiled.indices[:], plain.indices[:]), "tile order")
}

@(test)
test_degenerate_grid_sizes_build_nothing :: proc(t: ^testing.T) {
	meshes := []Mesh {
		make_grid(0, 3, 1, 0, -1, 1),
		make_grid(3, 0, 1, 0, -1, 1),
		make_grid_tiled(0, 3, 1, 0, -1, 1, 8),
		make_grid_tiled(3, 0, 1, 0, -1, 1, 8),
		make_grid_tiled(3, 3, 1, 0, -1, 1, 0),
	}
	for &mesh in meshes {
		testing.expect_value(t, len(mesh.indices), 0)
		testing.expect_value(t, len(mesh.positions), 0)
		destroy(&mesh)
	}
}

// Consecutive ranges cover the mesh, the last one short, each inside its sphere.
@(test)
test_chunks_cover_the_mesh_within_their_bounds :: proc(t: ^testing.T) {
	mesh := make_grid(2, 3, 30, -0.5, -90, 8)
	defer destroy(&mesh)
	chunks := make_chunks(&mesh, 5)
	defer delete(chunks)
	testing.expect_value(t, len(chunks), 3)
	for chunk, index in chunks {
		testing.expect_value(t, chunk.first_triangle, index * 5)
		testing.expect_value(t, chunk.triangle_count, 5 if index < 2 else 2)
		for vertex in mesh.indices[chunk.first_triangle * 3:][:chunk.triangle_count * 3] {
			distance := vmath.length(mesh.positions[vertex] - chunk.bounds_center)
			testing.expect(t, distance <= chunk.bounds_radius * 1.000001, "vertex outside")
		}
		testing.expect(t, chunk.bounds_radius < 50, "sphere far larger than the range")
	}
	testing.expect(t, valid_chunks(chunks[:], 12), "chunks cover the mesh exactly")

	for bad in ([][2]int{{0, 0}, {12, 1}, {11, 2}}) {
		testing.expect_value(t, make_bounds(&mesh, bad.x, bad.y).triangle_count, 0)
	}
	none := make_chunks(&mesh, 0)
	defer delete(none)
	testing.expect_value(t, len(none), 0)
}

@(test)
test_valid_chunks_rejects_gaps_and_bad_bounds :: proc(t: ^testing.T) {
	good := Chunk {
		triangle_count = 4,
		bounds_radius  = 1,
	}
	second := good
	second.first_triangle = 4
	testing.expect(t, valid_chunks({}, 0), "no chunks")
	testing.expect(t, valid_chunks({}, 8), "no chunks draws unchunked")
	testing.expect(t, valid_chunks({good, second}, 8), "exact cover")
	testing.expect(t, !valid_chunks({good}, 8), "short")
	testing.expect(t, !valid_chunks({good, second}, 7), "long")
	testing.expect(t, !valid_chunks({second, good}, 8), "out of order")
	testing.expect(t, !valid_chunks({good, good}, 8), "overlap")

	empty, negative, nan, far := good, good, good, good
	empty.triangle_count = 0
	negative.bounds_radius = -1
	nan.bounds_radius = cm.nan_f32()
	far.bounds_center.z = cm.inf_f32(1)
	for bad, i in ([]Chunk{empty, negative, nan, far}) {
		testing.expectf(t, !valid_chunks({bad}, bad.triangle_count), "bad chunk %d", i)
	}
}

// Rejected only when the whole sphere is beyond one plane; anything doubtful is
// kept.
@(test)
test_chunk_frustum_rejection_is_conservative :: proc(t: ^testing.T) {
	sphere :: proc(center: vmath.Vec3, radius: f32 = 1) -> Chunk {
		return {triangle_count = 1, bounds_center = center, bounds_radius = radius}
	}
	// Under the identity the frustum is x, y in -1..1 and z in 0..1.
	cases := []struct {
		chunk:   Chunk,
		guard:   f32,
		outside: bool,
	} {
		{sphere({0, 0, 0.5}), 1, false},
		{sphere({-2.1, 0, 0.5}), 1, true},
		{sphere({2.1, 0, 0.5}), 1, true},
		{sphere({0, -2.1, 0.5}), 1, true},
		{sphere({0, 2.1, 0.5}), 1, true},
		{sphere({0, 0, -1.1}), 1, true},
		{sphere({0, 0, 2.1}), 1, true},
		// Still touching.
		{sphere({-1.9, 0, 0.5}), 1, false},
		{sphere({1.9, 0, 0.5}), 1, false},
		{sphere({0, -1.9, 0.5}), 1, false},
		{sphere({0, 1.9, 0.5}), 1, false},
		{sphere({0, 0, -0.9}), 1, false},
		{sphere({0, 0, 1.9}), 1, false},
		// The guard band widens the sides only.
		{sphere({2.1, 0, 0.5}), 2, false},
		{sphere({-2.1, 0, 0.5}), 2, false},
		{sphere({0, -2.1, 0.5}), 2, false},
		{sphere({0, 2.1, 0.5}), 2, false},
		{sphere({0, 0, 2.1}), 2, true},
		// Bad numbers keep the chunk.
		{sphere({100, 0, 0}, cm.nan_f32()), 1, false},
		{sphere({100, 0, 0}, -1), 1, false},
		{sphere({cm.inf_f32(1), 0, 0}), 1, false},
		{sphere({100, 0, 0}), 0.5, false},
		{sphere({100, 0, 0}), cm.nan_f32(), false},
	}
	for c in cases {
		got := chunk_outside_clip_frustum(vmath.IDENTITY, c.chunk, c.guard)
		testing.expectf(
			t,
			got == c.outside,
			"%v r%v guard %v: %v",
			c.chunk.bounds_center,
			c.chunk.bounds_radius,
			c.guard,
			got,
		)
	}

	// A scaled and moved model: the sphere is judged after the transform.
	move := vmath.translation({10, 0, 0})
	testing.expect(t, chunk_outside_clip_frustum(move, sphere({0, 0, 0.5})), "moved out")
	testing.expect(t, !chunk_outside_clip_frustum(move, sphere({-10, 0, 0.5})), "moved in")
}

@(test)
test_chunks_of_huge_coordinates_stay_usable :: proc(t: ^testing.T) {
	mesh := Mesh{}
	defer destroy(&mesh)
	append(&mesh.positions, vmath.Vec3{0, 0, 0}, vmath.Vec3{1, 0, 0}, vmath.Vec3{0, 1, 1e36})
	append(&mesh.indices, 0, 1, 2)
	chunks := make_chunks(&mesh, 4)
	defer delete(chunks)
	testing.expect(t, valid_chunks(chunks[:], 1))
}
