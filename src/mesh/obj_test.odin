package mesh

import "core:testing"
import "src:asset"
import "src:vmath"

@(private = "file")
TRIANGLE :: "v 0 0 0\nv 1 0 0\nv 0 1 0\nvn 0 0 1\n"

// Right triangle in XY. Matching UVs give tangent +X, handedness +1; mirrored
// ones flip both; coincident ones fall back to a unit perpendicular.
@(test)
test_obj_derives_tangent_frames :: proc(t: ^testing.T) {
	cases := []struct {
		uvs:  string,
		want: vmath.Vec4,
	} {
		{"vt 0 0\nvt 1 0\nvt 0 1\n", {1, 0, 0, 1}},
		{"vt 1 0\nvt 0 0\nvt 1 1\n", {-1, 0, 0, -1}},
		{"vt 0 0\nvt 0 0\nvt 0 0\n", {1, 0, 0, 1}},
	}
	for c in cases {
		source := [?]string{TRIANGLE, c.uvs, "f 1/1/1 2/2/1 3/3/1\n"}
		text := concatenate(source[:])
		defer delete(text)
		mesh, err := parse_obj(text)
		testing.expect_value(t, err, asset.Error.None)
		defer destroy(&mesh)
		testing.expect_value(t, len(mesh.tangents), 3)
		for tangent in mesh.tangents {
			testing.expectf(t, tangent == c.want, "%q: %v", c.uvs, tangent)
		}
	}
}

@(private = "file")
concatenate :: proc(parts: []string) -> string {
	bytes: [dynamic]byte
	for part in parts {
		append(&bytes, part)
	}
	return string(bytes[:])
}

// Polygons fan from their first corner, repeated tuples share a vertex, and
// negative indices count back from the end. Comments and CRLF are ignored.
@(test)
test_obj_parses_streams_and_triangulates_polygons :: proc(t: ^testing.T) {
	src := "# quad\r\n" +
		"o quad\r\n" +
		"v 0 0 0\nv 1 0 0\nv 1 1 0 # corner\nv 0 1 0\n" +
		"vt 0 0\nvt 1 0\nvt 1 1\nvt 0 1\nvt 0.5 0.5\n" +
		"vn 0 0 1\n" +
		"f 1/1/1\t2/2/1 3/3/1 4/4/1\r\n" +
		"f -4/-5/-1 -3/-4/-1 -2/-3/-1\n" +
		// The same position with another UV is another vertex.
		"f 1/5/1 2/2/1 3/3/1\n"
	mesh, err := parse_obj(src)
	testing.expect_value(t, err, asset.Error.None)
	defer destroy(&mesh)
	testing.expect_value(t, len(mesh.positions), 5)
	testing.expect_value(t, len(mesh.uvs), 5)
	testing.expect_value(t, len(mesh.normals), 5)
	expected := []u32{0, 1, 2, 0, 2, 3, 0, 1, 2, 4, 1, 2}
	testing.expect_value(t, len(mesh.indices), len(expected))
	for index, i in mesh.indices {
		testing.expect_value(t, index, expected[i])
	}
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{1, 1, 0})
	testing.expect_value(t, mesh.positions[4], vmath.Vec3{0, 0, 0})
	testing.expect_value(t, mesh.uvs[3], vmath.Vec2{0, 1})
	testing.expect_value(t, mesh.uvs[4], vmath.Vec2{0.5, 0.5})
}

// Numbers are correctly rounded: the same text is the same bits on every build.
@(test)
test_obj_numbers_are_correctly_rounded :: proc(t: ^testing.T) {
	cases := []struct {
		text: string,
		bits: u32,
	} {
		{"0.65", 0x3F266666},
		{"0.1", 0x3DCCCCCD},
		{"0.3", 0x3E99999A},
		{"0.0000001", 0x33D6BF95},
		{"100000", 0x47C35000},
		{"-0.5", 0xBF000000},
		{"3.14159", 0x40490FD0},
		{"0.0425", 0x3D2E147B},
		{"16777216.0", 0x4B800000},
	}
	for c in cases {
		source := [?]string {
			"v ",
			c.text,
			" 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nvn 0 0 1\nf 1/1/1 2/1/1 3/1/1\n",
		}
		text := concatenate(source[:])
		defer delete(text)
		mesh, err := parse_obj(text)
		testing.expect_value(t, err, asset.Error.None)
		defer destroy(&mesh)
		testing.expectf(t, transmute(u32)mesh.positions[0].x == c.bits, "%s", c.text)
	}
}

@(test)
test_load_obj_reads_a_file :: proc(t: ^testing.T) {
	mesh, err := load_obj("assets/models/raster_milestone.obj")
	testing.expect_value(t, err, asset.Error.None)
	defer destroy(&mesh)
	testing.expect_value(t, len(mesh.indices) / 3, 384)
	for index in mesh.indices {
		testing.expect(t, int(index) < len(mesh.positions), "index in range")
	}

	_, missing := load_obj("assets/models/absent.obj")
	testing.expect_value(t, missing, asset.Error.FileNotFound)
}

@(test)
test_obj_reports_malformed_and_unsupported_data :: proc(t: ^testing.T) {
	BASE :: TRIANGLE + "vt 0 0\n"
	cases := []struct {
		source: string,
		want:   asset.Error,
	} {
		{"", .EmptyMesh},
		{"# no geometry\n", .EmptyMesh},
		{BASE, .EmptyMesh},
		{"v 0 0\n", .MalformedVertex},
		{"v 0 nope 0\n", .MalformedVertex},
		{"v nan 0 0\n", .MalformedVertex},
		{"v 0 0 inf\n", .MalformedVertex},
		{"v 1e99 0 0\n", .MalformedVertex},
		{"vt 0\n", .MalformedVertex},
		{"vt 0 nan\n", .MalformedVertex},
		{"vn 0 1\n", .MalformedVertex},
		{"vn 0 -inf 0\n", .MalformedVertex},
		{BASE + "f 1 2 3\n", .UnsupportedFaceIndex},
		{BASE + "f 1/1 2/1 3/1\n", .UnsupportedFaceIndex},
		{BASE + "f 1//1 2//1 3//1\n", .UnsupportedFaceIndex},
		{BASE + "f 1/1/ 2/1/ 3/1/\n", .UnsupportedFaceIndex},
		{BASE + "f 1/1/1/1 2/1/1 3/1/1\n", .UnsupportedFaceIndex},
		{BASE + "f 0/1/1 2/1/1 3/1/1\n", .MalformedFace},
		{BASE + "f a/1/1 2/1/1 3/1/1\n", .MalformedFace},
		{BASE + "f +1/1/1 2/1/1 3/1/1\n", .MalformedFace},
		{BASE + "f 99999999999/1/1 2/1/1 3/1/1\n", .MalformedFace},
		{BASE + "f 1/1/1 2/1/1\n", .MalformedFace},
		{BASE + "f 4/1/1 2/1/1 3/1/1\n", .IndexOutOfBounds},
		{BASE + "f -4/1/1 2/1/1 3/1/1\n", .IndexOutOfBounds},
		{BASE + "f 1/2/1 2/1/1 3/1/1\n", .IndexOutOfBounds},
		{BASE + "f 1/1/2 2/1/1 3/1/1\n", .IndexOutOfBounds},
		// A later bad line discards what was already built.
		{BASE + "f 1/1/1 2/1/1 3/1/1\nv bad\n", .MalformedVertex},
	}
	for c in cases {
		mesh, err := parse_obj(c.source)
		testing.expectf(t, err == c.want, "%q: %v, want %v", c.source, err, c.want)
		testing.expect(t, len(mesh.positions) == 0 && mesh.arena == nil, "partial mesh")
		if err == .None {
			destroy(&mesh)
		}
	}
}
