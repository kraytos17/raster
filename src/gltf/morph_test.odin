package gltf

import "core:testing"
import "src:vmath"

// The triangle with morph deltas: accessors 4 positions (+5 z), 5 normals
// (+2 x).
@(private = "file")
morph_geometry :: proc() -> Fixture {
	f := triangle_geometry()
	add_accessor(&f, []f32{0, 0, 5, 0, 0, 5, 0, 0, 5}, "VEC3")
	add_accessor(&f, []f32{2, 0, 0, 2, 0, 0, 2, 0, 0}, "VEC3")
	return f
}

@(private = "file")
morph_glb :: proc(node_extra, mesh_extra: string) -> []u8 {
	f := morph_geometry()
	return scene_glb(
		&f,
		cat(`{"mesh":0`, node_extra, `}`),
		cat(
			`{"primitives":[{`,
			ATTRIBUTES,
			`,"targets":[{"POSITION":4,"NORMAL":5}]}]`,
			mesh_extra,
			`}`,
		),
	)
}

@(test)
test_static_morph_weights :: proc(t: ^testing.T) {
	Case :: struct {
		node, mesh: string,
		weight:     f32,
	}
	cases := []Case {
		{`,"weights":[0.5]`, "", 0.5},
		{"", `,"weights":[1]`, 1},
		// The node's weights override the mesh's.
		{`,"weights":[0.5]`, `,"weights":[1]`, 0.5},
		{"", "", 0},
	}
	for c in cases {
		submeshes := load_ok(t, morph_glb(c.node, c.mesh)) or_continue
		defer destroy(&submeshes)
		mesh := &submeshes[0].mesh
		for position in mesh.positions {
			testing.expectf(t, position.z == 5 * c.weight, "%v: z %v", c, position.z)
		}
		expect_near(t, mesh.normals[0], vmath.normalize(vmath.Vec3{2 * c.weight, 0, 1}))
	}

	expect_rejected(t, morph_glb(`,"weights":[0.5,0.5]`, ""), .MalformedGltf, "weight count")
}

// Targets whose mesh and node give no default weights start at zero and animate.
// One sampler shared by a translation and a weights channel: the weights count
// overwrote the sampler's components, and sampling the translation then read
// past its four values.
@(test)
test_shared_sampler_weights_do_not_break_translation :: proc(t: ^testing.T) {
	f := morph_geometry()
	add_accessor(&f, []f32{0, 0, 0, 1, 1, 1, 0, 0, 0, 0, 0, 0}, "VEC3") // 6: output
	add_accessor(&f, []f32{0, 1}, "SCALAR") // 7: times
	glb := scene_glb(
		&f,
		`{"mesh":0}`,
		`{"primitives":[{"attributes":{"POSITION":0},"targets":[{"POSITION":4}]}]}`,
		`,"animations":[{"samplers":[{"input":7,"output":6}],` +
		`"channels":[{"sampler":0,"target":{"node":0,"path":"translation"}},` +
		`{"sampler":0,"target":{"node":0,"path":"weights"}}]}]`,
	)
	submeshes, ok := load_ok(t, glb)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	apply_animation(&submeshes[0], 0.5)
	testing.expectf(
		t,
		submeshes[0].mesh.positions[1].x > 1,
		"translated: %v",
		submeshes[0].mesh.positions[1],
	)
}

@(test)
test_morph_targets_without_default_weights :: proc(t: ^testing.T) {
	f := morph_geometry()
	add_accessor(&f, []f32{0, 1}, "SCALAR") // 6: times
	add_accessor(&f, []f32{0, 1}, "SCALAR") // 7: weights
	glb := scene_glb(
		&f,
		`{"mesh":0}`,
		`{"primitives":[{"attributes":{"POSITION":0},"targets":[{"POSITION":4}]}]}`,
		`,"animations":[{"samplers":[{"input":6,"output":7}],` +
		`"channels":[{"sampler":0,"target":{"node":0,"path":"weights"}}]}]`,
	)
	submeshes, ok := load_ok(t, glb)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]
	apply_animation(sub, 0)
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{1, 0, 0})
	apply_animation(sub, 0.5)
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{1, 0, 2.5})
}

// The weights of a key lie one after another, one for each target.
@(test)
test_several_morph_targets_animate :: proc(t: ^testing.T) {
	// Two targets over two keys, and the same with zero tangents around each value.
	linear := []f32{0, 1, 1, 0}
	cubic := []f32{0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0}
	for smooth in ([]bool{false, true}) {
		f := morph_geometry()
		add_accessor(&f, []f32{0, 0, 10, 0, 0, 10, 0, 0, 10}, "VEC3") // 6: the second target
		add_accessor(&f, []f32{0, 1}, "SCALAR") // 7: times
		add_accessor(&f, cubic if smooth else linear, "SCALAR") // 8: weights
		glb := scene_glb(
			&f,
			`{"mesh":0}`,
			`{"primitives":[{"attributes":{"POSITION":0},` +
			`"targets":[{"POSITION":4},{"POSITION":6}]}]}`,
			cat(
				`,"animations":[{"samplers":[{"input":7,"output":8,"interpolation":"`,
				"CUBICSPLINE" if smooth else "LINEAR",
				`"}],"channels":[{"sampler":0,"target":{"node":0,"path":"weights"}}]}]`,
			),
		)
		submeshes := load_ok(t, glb) or_continue
		defer destroy(&submeshes)
		sub := &submeshes[0]
		apply_animation(sub, 0)
		testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{1, 0, 10})
		// Halfway, both have half their weight either way.
		apply_animation(sub, 0.5)
		testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{1, 0, 7.5})
	}
}

@(test)
test_unskinned_morph_animation :: proc(t: ^testing.T) {
	f := morph_geometry()
	// 6 uv deltas, 7 colors, 8 color deltas, 9 times, 10 weights.
	add_accessor(&f, []f32{0.5, 0, 0.5, 0, 0.5, 0}, "VEC2")
	add_accessor(&f, []f32{0.5, 0.5, 0.5, 1, 0.5, 0.5, 0.5, 1, 0.5, 0.5, 0.5, 1}, "VEC4")
	add_accessor(&f, []f32{0.5, 0, 0, 0, 0.5, 0, 0, 0, 0.5, 0, 0, 0}, "VEC4")
	add_accessor(&f, []f32{0, 2}, "SCALAR")
	add_accessor(&f, []f32{0, 1}, "SCALAR")
	glb := scene_glb(
		&f,
		`{"mesh":0,"weights":[0]}`,
		`{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2,"COLOR_0":7},` +
		`"targets":[{"POSITION":4,"NORMAL":5,"TEXCOORD_0":6,"COLOR_0":8}]}]}`,
		`,"animations":[{"samplers":[{"input":9,"output":10}],` +
		`"channels":[{"sampler":0,"target":{"node":0,"path":"weights"}}]}]`,
	)
	submeshes, ok := load_ok(t, glb)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]

	Case :: struct {
		time, weight: f32,
	}
	for c in ([]Case{{0, 0}, {1, 0.5}, {1.5, 0.75}, {0, 0}}) {
		apply_animation(sub, c.time)
		testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{1, 0, 5 * c.weight})
		expect_near(t, sub.mesh.normals[1], vmath.normalize(vmath.Vec3{2 * c.weight, 0, 1}))
		testing.expect_value(t, sub.mesh.uvs[1], vmath.Vec2{1 + 0.5 * c.weight, 0})
		testing.expect_value(t, sub.mesh.colors[1], vmath.Vec4{0.5 + 0.5 * c.weight, 0.5, 0.5, 1})
	}
}

@(test)
test_skinned_morph_animation :: proc(t: ^testing.T) {
	f := skin_geometry()
	// 8 position deltas, 9 weights.
	add_accessor(&f, []f32{0, 0, 5, 0, 0, 5, 0, 0, 5}, "VEC3")
	add_accessor(&f, []f32{0, 1}, "SCALAR")
	animation := replaced(
		replaced(SLIDE_ANIMATION, `"output":7}`, `"output":7},{"input":6,"output":9}`),
		`"channels":[`,
		`"channels":[{"sampler":1,"target":{"node":0,"path":"weights"}},`,
	)
	glb := skinned_glb(
		&f,
		animation,
		node_extra = `,"weights":[0]`,
		primitive_extra = `,"targets":[{"POSITION":8}]`,
	)
	submeshes, ok := load_ok(t, glb)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	sub := &submeshes[0]

	Case :: struct {
		time, joint_x, blended_x, z: f32,
	}
	cases := []Case {
		{1, 15, 8.5, 7.5},
		{1.5, 17.5, 9.75, 8.75},
		// Wraps to the start.
		{2, 10, 6, 5},
	}
	for c in cases {
		apply_animation(sub, c.time)
		expect_positions(
			t,
			sub.mesh.positions[:],
			{{c.joint_x, 0, c.z}, {c.blended_x, 10, c.z}, {0, 21, c.z}},
			c.time,
		)
	}
}
