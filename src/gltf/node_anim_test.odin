package gltf

import "core:fmt"
import "core:slice"
import "core:testing"
import "src:vmath"

// One triangle and the keys that animate nodes over two seconds. Accessors:
// 0 positions, 1 normals, 2 tangents, 3 key times, 4 translation 0 to (4,0,0),
// 5 rotation identity to 180 degrees about +Y, 6 scale 0 to 1, 7 and 8 morph
// deltas of +1 and +3 in z, 9 joints, 10 weights, 11 uvs.
@(private = "file")
node_anim_geometry :: proc() -> Fixture {
	f := fixture()
	add_accessor(&f, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0}, "VEC3")
	add_accessor(&f, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1}, "VEC3")
	add_accessor(&f, []f32{1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1}, "VEC4")
	add_accessor(&f, []f32{0, 2}, "SCALAR")
	add_accessor(&f, []f32{0, 0, 0, 4, 0, 0}, "VEC3")
	add_accessor(&f, []f32{0, 0, 0, 1, 0, 1, 0, 0}, "VEC4")
	add_accessor(&f, []f32{0, 0, 0, 1, 1, 1}, "VEC3")
	add_accessor(&f, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1}, "VEC3")
	add_accessor(&f, []f32{0, 0, 3, 0, 0, 3, 0, 0, 3}, "VEC3")
	// Every vertex follows joint 0.
	add_accessor(&f, []u8{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, "VEC4")
	add_accessor(&f, []f32{1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0}, "VEC4")
	add_accessor(&f, []f32{0, 0, 1, 0, 0, 1}, "VEC2")
	return f
}

@(private = "file")
TRIANGLE :: `{"attributes":{"POSITION":0,"NORMAL":1,"TANGENT":2},"material":0}`

@(private = "file")
Path :: enum {
	translation,
	rotation,
	scale,
}

// Loads a one-submesh document whose animation drives `path` of one node.
@(private = "file")
load_animated :: proc(
	t: ^testing.T,
	nodes, roots, meshes: string,
	node: int,
	path: Path,
	extra := "",
	material := "",
) -> (
	[dynamic]Submesh,
	bool,
) {
	f := node_anim_geometry()
	// Accessor 4, 5 or 6 holds the keys of the path.
	animation := fmt.tprintf(
		`,"materials":[{{%s}}],"animations":[{{"samplers":[{{"input":3,"output":%d}}],` +
		`"channels":[{{"sampler":0,"target":{{"node":%d,"path":"%v"}}}}]}}]%s`,
		material,
		4 + int(path),
		node,
		path,
		extra,
	)
	return load_ok(t, scene_glb(&f, nodes, meshes, animation, roots))
}

@(test)
test_node_animation_moves_the_subtree_only :: proc(t: ^testing.T) {
	submeshes, ok := load_animated(
		t,
		`{"children":[1]},{"mesh":0,"translation":[1,0,0]},{"mesh":0,"translation":[10,0,0]}`,
		`0,2`,
		`{"primitives":[` + TRIANGLE + `]}`,
		0,
		.translation,
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{3, 0, 0})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{4, 0, 0})
	testing.expect_value(t, sub.mesh.positions[3], vmath.Vec3{10, 0, 0})
	testing.expect_value(t, sub.mesh.positions[4], vmath.Vec3{11, 0, 0})
}

@(test)
test_node_animation_rotates_normals :: proc(t: ^testing.T) {
	// With authored normals, and with normals taken from the faces.
	for primitive in ([]string{TRIANGLE, `{"attributes":{"POSITION":0},"material":0}`}) {
		mesh := cat(`{"primitives":[`, primitive, `]}`)
		submeshes := load_animated(t, `{"mesh":0}`, `0`, mesh, 0, .rotation) or_continue
		defer destroy(&submeshes)
		sub := &submeshes[0]

		// Halfway to 180 degrees.
		apply_animation(sub, 1)
		expect_near(t, sub.mesh.positions[1], {0, 0, -1})
		for normal in sub.mesh.normals {
			expect_near(t, normal, {1, 0, 0})
		}
	}
}

// A material that reads tangents gets them rebuilt when the file has none.
@(test)
test_node_animation_rebuilds_missing_tangents :: proc(t: ^testing.T) {
	submeshes, ok := load_animated(
		t,
		`{"mesh":0}`,
		`0`,
		`{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":11},"material":0}]}`,
		0,
		.rotation,
		material = `"extensions":{"KHR_materials_anisotropy":{"anisotropyStrength":0.5}}`,
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	expect_near(t, sub.mesh.tangents[0].xyz, {1, 0, 0})
	apply_animation(sub, 1)
	expect_near(t, sub.mesh.tangents[0].xyz, {0, 0, -1})
}

@(test)
test_node_animation_rest_pose_equals_the_loaded_one :: proc(t: ^testing.T) {
	submeshes, ok := load_animated(
		t,
		`{"scale":[-1,2,1],"children":[1]},` +
		`{"mesh":0,"translation":[1,2,3],"rotation":[0,0,0.38268343,0.9238795]}`,
		`0`,
		`{"primitives":[` + TRIANGLE + `]}`,
		0,
		.translation,
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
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
test_node_animation_grows_from_zero_scale :: proc(t: ^testing.T) {
	submeshes, ok := load_animated(
		t,
		`{"mesh":0,"scale":[0,0,0]}`,
		`0`,
		`{"primitives":[` + TRIANGLE + `]}`,
		0,
		.scale,
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{0.5, 0, 0})
	testing.expect_value(t, sub.mesh.normals[0], vmath.Vec3{0, 0, 1})
}

// Turned inside out and back again by its scale, it keeps its front.
@(test)
test_node_animation_that_mirrors_keeps_the_front :: proc(t: ^testing.T) {
	submeshes, ok := load_animated(
		t,
		`{"children":[1],"scale":[0,0,0]},{"mesh":0,"scale":[-1,1,1]}`,
		`0`,
		`{"primitives":[` + TRIANGLE + `]}`,
		0,
		.scale,
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	for time in ([]f32{1, 0, 1.5}) {
		apply_animation(sub, time)
		if time > 0 {
			expect_near(t, front(&sub.mesh), {0, 0, 1})
		}
	}
}

@(test)
test_static_vertices_of_a_skinned_submesh_stay :: proc(t: ^testing.T) {
	skinned ::
		`{"attributes":{"POSITION":0,"NORMAL":1,"TANGENT":2,"JOINTS_0":9,"WEIGHTS_0":10},` +
		`"material":0}`
	submeshes, ok := load_animated(
		t,
		`{"mesh":0,"skin":0},{},{"mesh":1,"translation":[5,0,0]}`,
		`0,1,2`,
		`{"primitives":[` + skinned + `]},{"primitives":[` + TRIANGLE + `]}`,
		1,
		.translation,
		`,"skins":[{"joints":[1]}]`,
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{3, 0, 0})
	testing.expect_value(t, sub.mesh.positions[3], vmath.Vec3{5, 0, 0})
	testing.expect_value(t, sub.mesh.positions[4], vmath.Vec3{6, 0, 0})
}

@(test)
test_each_morph_range_reads_its_own_deltas :: proc(t: ^testing.T) {
	submeshes, ok := load_animated(
		t,
		`{"mesh":0},{"mesh":1,"translation":[0,5,0]}`,
		`0,1`,
		`{"weights":[1],"primitives":[{"attributes":{"POSITION":0},` +
		`"targets":[{"POSITION":7}],"material":0}]},` +
		`{"weights":[0.5],"primitives":[{"attributes":{"POSITION":0},` +
		`"targets":[{"POSITION":8}],"material":0}]}`,
		0,
		.translation,
	)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]

	// Only the first node moves; the second keeps its loaded place.
	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{2, 0, 1})
	testing.expect_value(t, sub.mesh.positions[3], vmath.Vec3{0, 5, 1.5})
}
