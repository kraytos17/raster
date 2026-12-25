package gltf

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "src:assets"

// Four positions drawn by the primitives of one mesh, all with one material.
@(private = "file")
load_primitives :: proc(primitives: string) -> ([dynamic]Submesh, assets.Asset_Error) {
	bin := make([]byte, 48)
	defer delete(bin)
	positions := [4][3]f32{{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}}
	copy(bin, slice.to_bytes(positions[:]))
	json_text := fmt.aprintf(
		`{{"asset":{{"version":"2.0"}},"scene":0,"scenes":[{{"nodes":[0]}}],"nodes":[{{"mesh":0}}],` +
		`"meshes":[{{"primitives":[%s]}}],"materials":[{{}}],` +
		`"accessors":[{{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3",` +
		`"min":[-1,-1,0],"max":[1,1,0]}}],` +
		`"bufferViews":[{{"buffer":0,"byteLength":48}}],"buffers":[{{"byteLength":48}}]}}`,
		primitives,
	)
	defer delete(json_text)
	glb := build_glb(json_text, bin)
	defer delete(glb)
	return parse_bytes(glb, ".")
}

@(test)
test_gltf_point_and_line_modes :: proc(t: ^testing.T) {
	Case :: struct {
		mode:     int,
		topology: assets.Mesh_Topology,
		indices:  []u32,
	}
	cases := []Case {
		{0, .Points, {0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3}},
		{1, .Lines, {0, 1, 1, 2, 3, 3}},
		{2, .Lines, {0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 0, 0}},
		{3, .Lines, {0, 1, 1, 1, 2, 2, 2, 3, 3}},
	}
	for c in cases {
		buffer: [128]byte
		primitive := fmt.bprintf(
			buffer[:],
			`{{"attributes":{{"POSITION":0}},"material":0,"mode":%d}}`,
			c.mode,
		)
		submeshes, err := load_primitives(primitive)
		testing.expect_value(t, err, assets.Asset_Error.None)
		defer destroy_submeshes(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		if len(submeshes) != 1 {
			continue
		}
		testing.expect_value(t, submeshes[0].mesh.topology, c.topology)
		testing.expectf(
			t,
			slice.equal(submeshes[0].mesh.indices[:], c.indices),
			"mode %d: %v",
			c.mode,
			submeshes[0].mesh.indices,
		)
		testing.expect(t, submeshes[0].material.factors.unlit, "no normals: unlit")
	}
}

@(test)
test_gltf_lines_do_not_share_a_submesh_with_triangles :: proc(t: ^testing.T) {
	primitives := strings.concatenate(
		{
			`{"attributes":{"POSITION":0},"material":0},`,
			`{"attributes":{"POSITION":0},"material":0,"mode":3}`,
		},
	)
	defer delete(primitives)
	submeshes, err := load_primitives(primitives)
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 2)
	if len(submeshes) != 2 {
		return
	}
	testing.expect_value(t, submeshes[0].mesh.topology, assets.Mesh_Topology.Triangles)
	testing.expect(t, !submeshes[0].material.factors.unlit, "triangles stay lit")
	testing.expect_value(t, submeshes[1].mesh.topology, assets.Mesh_Topology.Lines)
	testing.expect(t, submeshes[1].material.factors.unlit)
}
