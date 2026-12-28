package meshprep

import "base:runtime"
import "core:testing"
import meshes "src:mesh"
import "src:raster"
import "src:shade"
import "src:vmath"

@(private = "file")
SIZE :: 16

// Positions are clip coordinates, with w = z.
@(private = "file")
clip_vertex :: proc(
	user: ^int,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	return {pos = {position.x, position.y, 0.5 * position.z, position.z}}
}

// Prepares one index triple and marks the pixels it covers.
@(private = "file")
cover :: proc(
	t: ^testing.T,
	topology: meshes.Topology,
	a, b: vmath.Vec3,
) -> (
	covered: [SIZE][SIZE]bool,
	triangles: int,
) {
	mesh := meshes.Mesh {
		topology = topology,
	}
	append(&mesh.positions, a, b)
	append(&mesh.normals, vmath.Vec3{0, 0, 1}, vmath.Vec3{0, 0, 1})
	append(&mesh.uvs, vmath.Vec2{}, vmath.Vec2{})
	append(&mesh.indices, 0, 1, 1)
	defer {
		delete(mesh.positions)
		delete(mesh.normals)
		delete(mesh.uvs)
		delete(mesh.indices)
	}

	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)
	user := 0
	testing.expect(t, prepare_mesh(int, clip_vertex, &user, &mesh, SIZE, SIZE, 1, &prepared))
	depth: [SIZE * SIZE]f32
	Marks :: struct {
		covered: ^[SIZE][SIZE]bool,
	}
	marks := Marks{&covered}
	for &tri in prepared {
		raster.rasterize_triangle_quads(
			Marks,
			tri.setup,
			SIZE,
			SIZE,
			depth[:],
			&marks,
			proc(marks: ^Marks, x, y: int, quad: ^raster.Quad_Barycentrics) {
				for lane in 0 ..< 4 {
					if quad.visible_mask & (1 << uint(lane)) != 0 {
						marks.covered[y + lane / 2][x + lane % 2] = true
					}
				}
			},
		)
	}
	return covered, len(prepared)
}

@(private = "file")
transformed :: proc(
	mvp: ^vmath.Mat4,
	position: vmath.Vec3,
	uv: vmath.Vec2,
	normal: vmath.Vec3,
	tangent: vmath.Vec4,
) -> raster.Clip_Vertex {
	return {pos = vmath.mul(mvp^, vmath.Vec4{position.x, position.y, position.z, 1})}
}

// Seen from the origin down -Z: facing, facing away, cut by the left edge, cut by
// the near plane, out of sight and edge-on.
@(private = "file")
assorted_mesh :: proc() -> (mesh: meshes.Mesh) {
	append(
		&mesh.positions,
		..[]vmath.Vec3 {
			{-1, -1, -4},
			{1, -1, -4},
			{0, 1, -4},
			{-1, -1, -5},
			{0, 1, -5},
			{1, -1, -5},
			{-9, -1, -4},
			{0, -1, -4},
			{0, 0.5, -4},
			{-1, -1, -3},
			{1, -1, -3},
			{0, -1, 3},
			{50, 0, -4},
			{51, 0, -4},
			{50, 1, -4},
			{0, 0, -2},
			{0, 0.5, -2},
			{0, 1, -2},
		},
	)
	for i in 0 ..< len(mesh.positions) {
		append(&mesh.indices, u32(i))
		append(&mesh.normals, vmath.Vec3{0, 0, 1})
		append(&mesh.uvs, vmath.Vec2{})
	}
	return mesh
}

@(private = "file")
mesh_delete :: proc(mesh: ^meshes.Mesh) {
	delete(mesh.positions)
	delete(mesh.normals)
	delete(mesh.uvs)
	delete(mesh.indices)
}

// The depth pass and the chunked colour pass set up exactly what the plain colour
// pass does, so their depths agree bit for bit.
@(test)
test_depth_and_chunked_passes_match_the_plain_pass :: proc(t: ^testing.T) {
	mesh := assorted_mesh()
	defer mesh_delete(&mesh)
	mvp := vmath.perspective_reverse_z(1, 1.5, 0.5, 100)
	chunks := meshes.make_chunks(&mesh, 1)
	defer delete(chunks)

	for double_sided in ([2]bool{false, true}) {
		plain, chunked: [dynamic]shade.Prepared_Triangle
		depth: [dynamic]shade.Shadow_Triangle
		defer delete(plain)
		defer delete(chunked)
		defer delete(depth)
		stats: shade.Stats
		testing.expect(
			t,
			prepare_mesh(
				vmath.Mat4,
				transformed,
				&mvp,
				&mesh,
				64,
				48,
				1,
				&plain,
				nil,
				double_sided,
			),
		)
		testing.expect(t, prepare_depth_range(mvp, &mesh, 64, 48, 0, 99, &depth, double_sided))
		testing.expect(
			t,
			prepare_mesh_chunked(
				vmath.Mat4,
				transformed,
				&mvp,
				&mesh,
				64,
				48,
				1,
				mvp,
				chunks[:],
				&chunked,
				&stats,
				double_sided,
			),
		)

		// One for the facing triangle, more where clipping splits one.
		testing.expectf(t, len(plain) >= 3, "%d prepared", len(plain))
		testing.expect_value(t, len(depth), len(plain))
		testing.expect_value(t, len(chunked), len(plain))
		for tri, i in plain {
			want := tri.setup
			want.inv_w = 1 // the depth pass has no use for it
			testing.expectf(t, shade.shadow_setup(&depth[i]) == want, "depth triangle %d", i)
			testing.expect_value(t, depth[i].bounds, shade.setup_bounds(&want))
			testing.expectf(t, chunked[i].setup == tri.setup, "chunked triangle %d", i)
		}
		testing.expect_value(t, stats.source_chunks, 6)
		testing.expect_value(t, stats.frustum_rejected_chunks, 1)
		// The rejected chunk's triangle is never looked at.
		testing.expect_value(t, stats.source_triangles, 5)
		testing.expect_value(t, stats.prepared_triangles, u64(len(plain)))
	}
}

@(test)
test_back_faces_need_double_sided :: proc(t: ^testing.T) {
	mesh := assorted_mesh()
	defer mesh_delete(&mesh)
	mvp := vmath.perspective_reverse_z(1, 1.5, 0.5, 100)
	prepared: [dynamic]shade.Prepared_Triangle
	defer delete(prepared)
	// The second source triangle only.
	for double_sided in ([2]bool{false, true}) {
		testing.expect(
			t,
			prepare_mesh_range(
				vmath.Mat4,
				transformed,
				&mvp,
				&mesh,
				64,
				48,
				1,
				1,
				2,
				&prepared,
				nil,
				double_sided,
			),
		)
		testing.expect_value(t, len(prepared), 1 if double_sided else 0)
	}
}

@(test)
test_line_has_no_gaps :: proc(t: ^testing.T) {
	// Both directions, shallow and steep.
	for end in ([]vmath.Vec3{{0.75, 0.75, 1}, {0.75, -0.25, 1}}) {
		for swapped in ([2]bool{false, true}) {
			start := vmath.Vec3{-0.75, -0.6, 1}
			covered, _ := cover(t, .Lines, end if swapped else start, start if swapped else end)
			// Columns whose centers lie between the endpoints.
			for x in 2 ..< 14 {
				pixels := 0
				for y in 0 ..< SIZE {
					pixels += 1 if covered[y][x] else 0
				}
				testing.expectf(t, pixels >= 1, "column %d empty for %v", x, end)
				testing.expectf(t, pixels <= 2, "column %d has %d pixels", x, pixels)
			}
		}
	}
}

@(test)
test_point_covers_one_pixel :: proc(t: ^testing.T) {
	point := vmath.Vec3{0.3, -0.45, 1}
	covered, _ := cover(t, .Points, point, point)
	pixels := 0
	for row in covered {
		for pixel in row {
			pixels += 1 if pixel else 0
		}
	}
	testing.expect_value(t, pixels, 1)
}

@(test)
test_line_with_an_end_behind_the_eye_is_clipped :: proc(t: ^testing.T) {
	covered, triangles := cover(t, .Lines, {0, 0, 1}, {0.5, 0.25, -1})
	testing.expect(t, triangles > 0, "the visible part is prepared")
	// It leaves the center up and to the right.
	testing.expect(t, covered[SIZE / 2 - 1][SIZE / 2 + 1], "drawn towards the far end")
	testing.expect(t, !covered[SIZE / 2 + 1][SIZE / 2 - 3], "nothing on the other side")
}

// The camera pass puts off what the full preparation does at once: both must end
// up with the same triangles, bit for bit.
@(test)
test_pending_triangles_match_the_plain_pass :: proc(t: ^testing.T) {
	mesh := assorted_mesh()
	defer mesh_delete(&mesh)
	for &normal, i in mesh.normals {
		normal = {f32(i), 1, -f32(i)}
		mesh.uvs[i] = {f32(i) / 3, f32(i) / 7}
	}
	shader := shade.Shader {
		model_view_projection = vmath.perspective_reverse_z(1, 1.5, 0.5, 100),
		light_view_projection = vmath.perspective_reverse_z(0.5, 1, 1, 50),
	}
	for topology in ([2]meshes.Topology{.Triangles, .Lines}) {
		mesh.topology = topology
		for double_sided in ([2]bool{false, true}) {
			plain, scratch, clipped: [dynamic]shade.Prepared_Triangle
			pending: [dynamic]shade.Pending_Triangle
			defer delete(plain)
			defer delete(scratch)
			defer delete(clipped)
			defer delete(pending)
			plain_stats: shade.Stats
			local: shade.Stats_Local
			testing.expect(
				t,
				prepare_mesh(
					shade.Shader,
					shade.vertex,
					&shader,
					&mesh,
					64,
					48,
					1,
					&plain,
					&plain_stats,
					double_sided,
				),
			)
			testing.expect(
				t,
				prepare_pending_range(
					&shader,
					&mesh,
					0,
					64,
					48,
					0,
					99,
					0,
					&pending,
					&clipped,
					&scratch,
					&local,
					double_sided,
				),
			)
			pending_stats: shade.Stats
			shade.diagnostics_merge(&local, &pending_stats)
			testing.expect_value(t, pending_stats, plain_stats)
			testing.expect_value(t, len(pending), len(plain))

			unclipped := 0
			for &tri, i in pending {
				setup: raster.Screen_Triangle
				vertices: [3]raster.Clip_Vertex
				if tri.list < 0 {
					unclipped += 1
					setup, _ = raster.make_screen_triangle_fixed(tri.corners, tri.inverse_w, tri.z)
					shade.fetch_vertices(&vertices, &shader, &mesh, &tri)
				} else {
					setup, vertices = clipped[tri.source].setup, clipped[tri.source].vertices
				}
				testing.expectf(t, setup == plain[i].setup, "setup %d", i)
				testing.expectf(t, vertices == plain[i].vertices, "vertices %d", i)
				testing.expectf(t, tri.bounds == shade.setup_bounds(&setup), "bounds %d", i)
			}
			if topology == .Triangles {
				testing.expect(t, unclipped > 0 && unclipped < len(pending), "both kinds")
			}
		}
	}
}

// An allocator with no memory left.
@(private = "file")
exhausted :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	return nil, .Out_Of_Memory
}

// A triangle that cannot be kept whole must not leave a pointer to it behind.
@(test)
test_a_list_that_cannot_grow_fails_the_preparation :: proc(t: ^testing.T) {
	context.logger = {}
	mesh := assorted_mesh()
	defer mesh_delete(&mesh)
	// Lines are always listed whole.
	mesh.topology = .Lines
	shader := shade.Shader {
		model_view_projection = vmath.perspective_reverse_z(1, 1.5, 0.5, 100),
	}
	scratch: [dynamic]shade.Prepared_Triangle
	pending: [dynamic]shade.Pending_Triangle
	clipped := make([dynamic]shade.Prepared_Triangle, runtime.Allocator{procedure = exhausted})
	defer delete(scratch)
	defer delete(pending)
	local: shade.Stats_Local
	ok := prepare_pending_range(
		&shader,
		&mesh,
		0,
		64,
		48,
		0,
		99,
		0,
		&pending,
		&clipped,
		&scratch,
		&local,
		false,
	)
	testing.expect(t, !ok, "reported")
	testing.expect_value(t, len(pending), 0)
}
