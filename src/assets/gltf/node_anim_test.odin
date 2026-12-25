package gltf

import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import "src:assets"
import "src:vmath"

// One triangle and the keys that animate nodes over two seconds. Accessors:
// 0 positions, 1 normals, 2 tangents, 3 key times, 4 translation 0 to (4,0,0),
// 5 rotation identity to 180 degrees about +Y, 6 scale 0 to 1, 7 and 8 morph
// deltas of +1 and +3 in z, 9 joints, 10 weights.
@(private = "file")
node_anim_bin :: proc() -> []byte {
	bin := make([]byte, 340)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1})
	put_f32s(bin, 120, []f32{0, 2})
	put_f32s(bin, 128, []f32{0, 0, 0, 4, 0, 0})
	put_f32s(bin, 152, []f32{0, 0, 0, 1, 0, 1, 0, 0})
	put_f32s(bin, 184, []f32{0, 0, 0, 1, 1, 1})
	put_f32s(bin, 208, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 244, []f32{0, 0, 3, 0, 0, 3, 0, 0, 3})
	// Bytes 280 to 292 stay zero: every vertex follows joint 0.
	put_f32s(bin, 292, []f32{1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0})
	return bin
}

@(private = "file")
TRIANGLE :: `{"attributes":{"POSITION":0,"NORMAL":1,"TANGENT":2},"material":0}`

@(private = "file")
TRANSLATE :: 0
@(private = "file")
ROTATE :: 1
@(private = "file")
SCALE :: 2

@(private = "file")
Channel_Spec :: struct {
	node, sampler: int,
}

// Loads a document with the given nodes, scene roots and meshes, whose one
// animation targets the listed nodes.
@(private = "file")
load_scene :: proc(
	t: ^testing.T,
	nodes, roots, meshes: string,
	channels: []Channel_Spec,
	extra := "",
) -> [dynamic]Submesh {
	paths := [3]string{"translation", "rotation", "scale"}
	channel_json: [dynamic]u8
	defer delete(channel_json)
	for channel, i in channels {
		buffer: [128]byte
		entry := fmt.bprintf(
			buffer[:],
			`%s{{"sampler":%d,"target":{{"node":%d,"path":"%s"}}}}`,
			"," if i > 0 else "",
			channel.sampler,
			channel.node,
			paths[channel.sampler],
		)
		append(&channel_json, entry)
	}
	bin := node_anim_bin()
	defer delete(bin)
	json_text := fmt.aprintf(
		`{{"asset":{{"version":"2.0"}},"scene":0,"scenes":[{{"nodes":%s}}],"nodes":%s,` +
		`"meshes":%s,"materials":[{{}}],%s` +
		`"animations":[{{"samplers":[{{"input":3,"output":4}},{{"input":3,"output":5}},` +
		`{{"input":3,"output":6}}],"channels":[%s]}}],` +
		`"buffers":[{{"byteLength":340}}],"bufferViews":[` +
		`{{"buffer":0,"byteOffset":0,"byteLength":36}},` +
		`{{"buffer":0,"byteOffset":36,"byteLength":36}},` +
		`{{"buffer":0,"byteOffset":72,"byteLength":48}},` +
		`{{"buffer":0,"byteOffset":120,"byteLength":8}},` +
		`{{"buffer":0,"byteOffset":128,"byteLength":24}},` +
		`{{"buffer":0,"byteOffset":152,"byteLength":32}},` +
		`{{"buffer":0,"byteOffset":184,"byteLength":24}},` +
		`{{"buffer":0,"byteOffset":208,"byteLength":36}},` +
		`{{"buffer":0,"byteOffset":244,"byteLength":36}},` +
		`{{"buffer":0,"byteOffset":280,"byteLength":12}},` +
		`{{"buffer":0,"byteOffset":292,"byteLength":48}}],"accessors":[` +
		`{{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}},` +
		`{{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"}},` +
		`{{"bufferView":2,"componentType":5126,"count":3,"type":"VEC4"}},` +
		`{{"bufferView":3,"componentType":5126,"count":2,"type":"SCALAR"}},` +
		`{{"bufferView":4,"componentType":5126,"count":2,"type":"VEC3"}},` +
		`{{"bufferView":5,"componentType":5126,"count":2,"type":"VEC4"}},` +
		`{{"bufferView":6,"componentType":5126,"count":2,"type":"VEC3"}},` +
		`{{"bufferView":7,"componentType":5126,"count":3,"type":"VEC3"}},` +
		`{{"bufferView":8,"componentType":5126,"count":3,"type":"VEC3"}},` +
		`{{"bufferView":9,"componentType":5121,"count":3,"type":"VEC4"}},` +
		`{{"bufferView":10,"componentType":5126,"count":3,"type":"VEC4"}}]}}`,
		roots,
		nodes,
		meshes,
		extra,
		string(channel_json[:]),
	)
	defer delete(json_text)
	glb := build_glb(json_text, bin)
	defer delete(glb)
	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	return submeshes
}

@(private = "file")
expect_near :: proc(t: ^testing.T, got, want: vmath.Vec3, loc := #caller_location) {
	close :=
		math.abs(got.x - want.x) < 1e-6 &&
		math.abs(got.y - want.y) < 1e-6 &&
		math.abs(got.z - want.z) < 1e-6
	testing.expectf(t, close, "got %v, want %v", got, want, loc = loc)
}

@(test)
test_gltf_node_animation_moves_the_subtree_only :: proc(t: ^testing.T) {
	submeshes := load_scene(
		t,
		`[{"children":[1]},{"mesh":0,"translation":[1,0,0]},{"mesh":0,"translation":[10,0,0]}]`,
		`[0,2]`,
		`[{"primitives":[` + TRIANGLE + `]}]`,
		{{0, TRANSLATE}},
	)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect_value(t, len(sub.parts), 1)
	testing.expect_value(t, sub.parts[0].vertex_count, 3)

	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{3, 0, 0})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{4, 0, 0})
	testing.expect_value(t, sub.mesh.positions[3], vmath.Vec3{10, 0, 0})
	testing.expect_value(t, sub.mesh.positions[4], vmath.Vec3{11, 0, 0})
}

@(test)
test_gltf_node_animation_rotates_normals :: proc(t: ^testing.T) {
	// With authored normals, and with normals taken from the faces.
	for primitive in ([]string{TRIANGLE, `{"attributes":{"POSITION":0},"material":0}`}) {
		meshes := fmt.aprintf(`[{{"primitives":[%s]}}]`, primitive)
		defer delete(meshes)
		submeshes := load_scene(t, `[{"mesh":0}]`, `[0]`, meshes, {{0, ROTATE}})
		defer destroy_submeshes(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		sub := &submeshes[0]

		// Halfway to 180 degrees.
		apply_animation(sub, 1)
		expect_near(t, sub.mesh.positions[1], {0, 0, -1})
		for normal in sub.mesh.normals {
			expect_near(t, normal, {1, 0, 0})
		}
	}
}

@(test)
test_gltf_node_animation_rest_pose_equals_the_loaded_one :: proc(t: ^testing.T) {
	submeshes := load_scene(
		t,
		`[{"scale":[-1,2,1],"children":[1]},` +
		`{"mesh":0,"translation":[1,2,3],"rotation":[0,0,0.38268343,0.9238795]}]`,
		`[0]`,
		`[{"primitives":[` + TRIANGLE + `]}]`,
		{{0, TRANSLATE}},
	)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	positions := slice.clone(sub.mesh.positions[:], context.temp_allocator)
	normals := slice.clone(sub.mesh.normals[:], context.temp_allocator)
	tangents := slice.clone(sub.mesh.tangents[:], context.temp_allocator)

	apply_animation(sub, 1)
	apply_animation(sub, 0)
	testing.expect(t, slice.equal(sub.mesh.positions[:], positions), "positions")
	testing.expect(t, slice.equal(sub.mesh.normals[:], normals), "normals")
	testing.expect(t, slice.equal(sub.mesh.tangents[:], tangents), "tangents and handedness")
}

@(test)
test_gltf_node_animation_grows_from_zero_scale :: proc(t: ^testing.T) {
	submeshes := load_scene(
		t,
		`[{"mesh":0,"scale":[0,0,0]}]`,
		`[0]`,
		`[{"primitives":[` + TRIANGLE + `]}]`,
		{{0, SCALE}},
	)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{0.5, 0, 0})
	testing.expect_value(t, sub.mesh.normals[0], vmath.Vec3{0, 0, 1})
}

@(test)
test_gltf_static_vertices_of_a_skinned_submesh_stay :: proc(t: ^testing.T) {
	skinned :: `{"attributes":{"POSITION":0,"NORMAL":1,"TANGENT":2,"JOINTS_0":9,"WEIGHTS_0":10},"material":0}`
	submeshes := load_scene(
		t,
		`[{"mesh":0,"skin":0},{},{"mesh":1,"translation":[5,0,0]}]`,
		`[0,1,2]`,
		`[{"primitives":[` + skinned + `]},{"primitives":[` + TRIANGLE + `]}]`,
		{{1, TRANSLATE}},
		`"skins":[{"joints":[1]}],`,
	)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]

	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{3, 0, 0})
	testing.expect_value(t, sub.mesh.positions[3], vmath.Vec3{5, 0, 0})
	testing.expect_value(t, sub.mesh.positions[4], vmath.Vec3{6, 0, 0})
}

@(test)
test_gltf_each_morph_range_reads_its_own_deltas :: proc(t: ^testing.T) {
	submeshes := load_scene(
		t,
		`[{"mesh":0},{"mesh":1,"translation":[0,5,0]}]`,
		`[0,1]`,
		`[{"weights":[1],"primitives":[{"attributes":{"POSITION":0},"targets":[{"POSITION":7}],"material":0}]},` +
		`{"weights":[0.5],"primitives":[{"attributes":{"POSITION":0},"targets":[{"POSITION":8}],"material":0}]}]`,
		{{0, TRANSLATE}},
	)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]

	// Only the first node moves; the second keeps its loaded place.
	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{2, 0, 1})
	testing.expect_value(t, sub.mesh.positions[3], vmath.Vec3{0, 5, 1.5})
}
