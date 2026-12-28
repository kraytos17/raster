package gltf

import "core:fmt"
import "core:slice"
import "core:testing"
import "src:mesh"

// Four corner positions drawn by the primitives of one mesh, all with one
// material. Accessor 1 lists the corners in the order 3, 0, 1, 2.
@(private = "file")
corners_glb :: proc(primitives: string) -> []u8 {
	f := fixture()
	add_accessor(&f, []f32{-1, -1, 0, 1, -1, 0, 1, 1, 0, -1, 1, 0}, "VEC3")
	add_accessor(&f, []u16{3, 0, 1, 2}, "SCALAR")
	add_accessor(&f, []u16{0, 1}, "SCALAR")
	return scene_glb(
		&f,
		`{"mesh":0}`,
		cat(`{"primitives":[`, primitives, `]}`),
		`,"materials":[{}]`,
	)
}

// Every mode becomes a triangle list; points and lines as degenerate triangles.
@(test)
test_primitive_modes_become_triangle_lists :: proc(t: ^testing.T) {
	Case :: struct {
		mode:     int,
		topology: mesh.Topology,
		indices:  []u32,
		indexed:  []u32,
	}
	cases := []Case {
		{0, .Points, {0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3}, {3, 3, 3, 0, 0, 0, 1, 1, 1, 2, 2, 2}},
		{1, .Lines, {0, 1, 1, 2, 3, 3}, {3, 0, 0, 1, 2, 2}},
		{2, .Lines, {0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 0, 0}, {3, 0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3}},
		{3, .Lines, {0, 1, 1, 1, 2, 2, 2, 3, 3}, {3, 0, 0, 0, 1, 1, 1, 2, 2}},
		// Odd strip triangles swap their first two vertices to keep the winding.
		{5, .Triangles, {0, 1, 2, 2, 1, 3}, {3, 0, 1, 1, 0, 2}},
		{6, .Triangles, {0, 1, 2, 0, 2, 3}, {3, 0, 1, 3, 1, 2}},
	}
	for c in cases {
		for indexed in ([]bool{false, true}) {
			want := c.indexed if indexed else c.indices
			primitive := fmt.tprintf(
				`{{"attributes":{{"POSITION":0}},"material":0,"mode":%d%s}}`,
				c.mode,
				`,"indices":1` if indexed else "",
			)
			submeshes, ok := load_ok(t, corners_glb(primitive))
			if !ok {
				continue
			}
			defer destroy(&submeshes)
			testing.expect_value(t, submeshes[0].mesh.topology, c.topology)
			got := submeshes[0].mesh.indices[:]
			testing.expectf(
				t,
				slice.equal(got, want),
				"mode %d indexed %v: %v",
				c.mode,
				indexed,
				got,
			)
			// Lines and points without normals are unlit.
			testing.expect_value(t, submeshes[0].material.factors.unlit, c.topology != .Triangles)
		}
	}
}

// Vertices or indices past the last whole triangle leave the next primitive alone.
@(test)
test_an_incomplete_triangle_is_dropped :: proc(t: ^testing.T) {
	for indices in ([]string{"", `,"indices":1`}) {
		glb := corners_glb(
			cat(
				`{"attributes":{"POSITION":0},"material":0`,
				indices,
				`},{"attributes":{"POSITION":0},"material":0,"mode":5}`,
			),
		)
		submeshes := load_ok(t, glb) or_continue
		defer destroy(&submeshes)
		got := submeshes[0].mesh.indices[:]
		testing.expectf(t, len(got) == 9, "whole triangles: %v", got)
		testing.expectf(t, slice.equal(got[3:], []u32{4, 5, 6, 6, 5, 7}), "the strip: %v", got)
	}
}

@(test)
test_primitives_too_short_to_draw_are_empty :: proc(t: ^testing.T) {
	for mode in ([]int{1, 2, 3, 5, 6}) {
		// Two indices for the triangle modes, one for lines.
		f := fixture()
		add_accessor(&f, []f32{0, 0, 0, 1, 0, 0}, "VEC3")
		add_accessor(&f, []u16{0, 1}, "SCALAR")
		add_accessor(&f, []u16{0}, "SCALAR")
		primitive := fmt.tprintf(
			`{{"primitives":[{{"attributes":{{"POSITION":0}},"mode":%d,"indices":%d}}]}}`,
			mode,
			1 if mode >= 5 else 2,
		)
		glb := scene_glb(&f, `{"mesh":0}`, primitive)
		expect_rejected(t, glb, .EmptyMesh, fmt.tprintf("mode %d", mode))
	}
}

@(test)
test_lines_do_not_share_a_submesh_with_triangles :: proc(t: ^testing.T) {
	glb := corners_glb(
		`{"attributes":{"POSITION":0},"material":0,"mode":5},` +
		`{"attributes":{"POSITION":0},"material":0,"mode":3}`,
	)
	submeshes, ok := load_ok(t, glb, 2)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	testing.expect_value(t, submeshes[0].mesh.topology, mesh.Topology.Triangles)
	testing.expect(t, !submeshes[0].material.factors.unlit, "triangles stay lit")
	testing.expect_value(t, submeshes[1].mesh.topology, mesh.Topology.Lines)
	testing.expect(t, submeshes[1].material.factors.unlit)
}
