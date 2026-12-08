package assets

import "core:testing"
import "src:vmath"

@(test)
test_obj_derives_axis_aligned_tangent_frames :: proc(t: ^testing.T) {
	// Right triangle in XY with matching UVs: tangent +X, handedness +1.
	src := `
v 0 0 0
v 1 0 0
v 0 1 0
vt 0 0
vt 1 0
vt 0 1
vn 0 0 1
vn 0 0 1
vn 0 0 1
f 1/1/1 2/2/2 3/3/3
`
	mesh, err := parse_obj_buffer(src)
	testing.expect_value(t, err, Asset_Error.None)
	defer mesh_destroy(&mesh)
	testing.expect_value(t, len(mesh.tangents), 3)
	for tangent in mesh.tangents {
		testing.expect_value(t, tangent, vmath.Vec4f{1, 0, 0, 1})
	}
}

@(test)
test_obj_falls_back_for_degenerate_uv_triangles :: proc(t: ^testing.T) {
	// All UVs coincide: frames come from the deterministic perpendicular
	// fallback; unit length, orthogonal to the normal, handedness +1.
	src := `
v 0 0 0
v 1 0 0
v 0 1 0
vt 0 0
vt 0 0
vt 0 0
vn 0 0 1
vn 0 0 1
vn 0 0 1
f 1/1/1 2/2/2 3/3/3
`
	mesh, err := parse_obj_buffer(src)
	testing.expect_value(t, err, Asset_Error.None)
	defer mesh_destroy(&mesh)
	testing.expect_value(t, len(mesh.tangents), 3)
	for tangent in mesh.tangents {
		testing.expect_value(t, tangent.w, f32(1))
		xyz := vmath.Vec3f{tangent.x, tangent.y, tangent.z}
		testing.expect_value(t, vmath.length_squared(xyz), f32(1))
		testing.expect_value(t, vmath.dot(xyz, vmath.Vec3f{0, 0, 1}), f32(0))
	}
}

@(test)
test_obj_parses_streams_and_triangulates_polygons :: proc(t: ^testing.T) {
	// Quad with a repeated tuple, then relative (negative) face indices.
	src := `
# quad with a repeated tuple and relative face indices
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
vt 0 0
vt 1 0
vt 1 1
vt 0 1
vn 0 0 1
f 1/1/1 2/2/1 3/3/1 4/4/1
f -4/-4/-1 -3/-3/-1 -2/-2/-1
`
	mesh, err := parse_obj_buffer(src)
	testing.expect_value(t, err, Asset_Error.None)
	defer mesh_destroy(&mesh)
	testing.expect_value(t, len(mesh.positions), 4)
	testing.expect_value(t, len(mesh.uvs), 4)
	testing.expect_value(t, len(mesh.normals), 4)
	testing.expect_value(t, len(mesh.indices) / 3, 3)
	expected := [9]u32{0, 1, 2, 0, 2, 3, 0, 1, 2}
	for index in 0 ..< 9 {
		testing.expect_value(t, mesh.indices[index], expected[index])
	}
	testing.expect_value(t, mesh.positions[2].x, f32(1))
	testing.expect_value(t, mesh.positions[2].y, f32(1))
	testing.expect_value(t, mesh.uvs[3].x, f32(0))
	testing.expect_value(t, mesh.normals[1].z, f32(1))
}

@(test)
test_obj_bundled_milestone_fixture_loads :: proc(t: ^testing.T) {
	// Run from the repository root (`just test`).
	mesh, err := load_obj("assets/models/raster_milestone.obj")
	testing.expect_value(t, err, Asset_Error.None)
	defer mesh_destroy(&mesh)
	if err != .None {
		return
	}
	testing.expect_value(t, len(mesh.indices) / 3, 384)
	testing.expect_value(t, len(mesh.positions), 225)
	testing.expect_value(t, len(mesh.uvs), 225)
	testing.expect_value(t, len(mesh.normals), 225)
	for index in mesh.indices {
		testing.expect(t, int(index) < len(mesh.positions), "index in range")
	}
	// Every face winds with a positive dot against the first vertex normal.
	for triangle in 0 ..< len(mesh.indices) / 3 {
		ia := mesh.indices[triangle * 3]
		ib := mesh.indices[triangle * 3 + 1]
		ic := mesh.indices[triangle * 3 + 2]
		face := vmath.cross(
			mesh.positions[ib] - mesh.positions[ia],
			mesh.positions[ic] - mesh.positions[ia],
		)
		testing.expect(t, vmath.dot(face, mesh.normals[0]) > 0, "face faces the first normal")
	}
}

@(test)
test_obj_reports_malformed_and_unsupported_data :: proc(t: ^testing.T) {
	_, err := parse_obj_buffer("v 0 nope 0\n")
	testing.expect_value(t, err, Asset_Error.MalformedVertex)

	// Position/UV only (no normal) is an unsupported face form.
	missing_normal := `
v 0 0 0
v 1 0 0
v 0 1 0
vt 0 0
vt 1 0
vt 0 1
f 1/1 2/2 3/3
`
	_, err = parse_obj_buffer(missing_normal)
	testing.expect_value(t, err, Asset_Error.UnsupportedFaceIndex)

	out_of_bounds := `
v 0 0 0
vt 0 0
vn 0 0 1
f 1/1/1 2/1/1 1/1/1
`
	_, err = parse_obj_buffer(out_of_bounds)
	testing.expect_value(t, err, Asset_Error.IndexOutOfBounds)

	_, err = parse_obj_buffer("# no geometry\n")
	testing.expect_value(t, err, Asset_Error.EmptyMesh)
}
