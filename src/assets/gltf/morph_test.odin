package gltf

import "core:strings"
import "core:testing"
import "src:assets"
import "src:vmath"


@(test)
test_gltf_morph_applies_node_weights :: proc(t: ^testing.T) {
	bin := morph_triangle_bin()
	defer delete(bin)
	glb := build_glb(morph_triangle_json("0.5", ""), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	for position in mesh.positions {
		testing.expect_value(t, position.z, f32(2.5))
	}
	for normal in mesh.normals {
		testing.expect(t, abs(normal.x - 0.70710678) < 1e-6, "morph normal x")
		testing.expect(t, abs(normal.y) < 1e-6, "morph normal y")
		testing.expect(t, abs(normal.z - 0.70710678) < 1e-6, "morph normal z")
	}
}

@(test)
test_gltf_morph_mesh_weights_fallback :: proc(t: ^testing.T) {
	bin := morph_triangle_bin()
	defer delete(bin)
	glb := build_glb(morph_triangle_json("", "1"), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	for position in submeshes[0].mesh.positions {
		testing.expect_value(t, position.z, f32(5))
	}
}

@(test)
test_gltf_morph_weight_count_mismatch :: proc(t: ^testing.T) {
	bin := morph_triangle_bin()
	defer delete(bin)
	glb := build_glb(morph_triangle_json("0.5,0.5", ""), bin)
	defer delete(glb)

	_, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
}

@(test)
test_gltf_morph_weights_animate :: proc(t: ^testing.T) {
	bin := skin_morph_anim_bin()
	defer delete(bin)
	glb := build_glb(skin_morph_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect_value(t, sub.morph_count, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{6, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 5})

	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{15, 0, 7.5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{8.5, 10, 7.5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 7.5})

	apply_animation(sub, 0)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{6, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 5})

	// t=2 wraps to t=0 (duration 2): static weights and rest translation.
	apply_animation(sub, 2)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{6, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 5})

	// t=1.5: translation x=17.5, weights 0.75 -> morph z += 3.75.
	apply_animation(sub, 1.5)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{17.5, 0, 8.75})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{9.75, 10, 8.75})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 8.75})
}

@(test)
test_gltf_unskinned_morph_weights_animate :: proc(t: ^testing.T) {
	bin := morph_unskinned_anim_bin()
	defer delete(bin)
	glb := build_glb(morph_unskinned_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect(t, sub.skin_rig != nil, "animation-only rig built")
	testing.expect_value(t, len(sub.skin_rig.joint_nodes), 0)
	testing.expect_value(t, sub.morph_count, 1)
	for position in sub.mesh.positions {
		testing.expect_value(t, position.z, f32(0))
	}

	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{0, 0, 2.5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{1, 0, 2.5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 1, 2.5})

	apply_animation(sub, 0)
	for position in sub.mesh.positions {
		testing.expect_value(t, position.z, f32(0))
	}
}

@(test)
test_gltf_morph_uv_color_animate :: proc(t: ^testing.T) {
	bin := morph_uv_color_bin()
	defer delete(bin)
	glb := build_glb(morph_uv_color_json(), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect_value(t, sub.mesh.uvs[0], vmath.Vec2{0, 0})
	testing.expect_value(t, sub.mesh.colors[0], vmath.Vec4{0.5, 0.5, 0.5, 1})
	for position in sub.mesh.positions {
		testing.expect_value(t, position.z, f32(0))
	}

	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.uvs[0], vmath.Vec2{0.25, 0})
	testing.expect_value(t, sub.mesh.colors[0], vmath.Vec4{0.75, 0.5, 0.5, 1})
	for position in sub.mesh.positions {
		testing.expect_value(t, position.z, f32(2.5))
	}

	apply_animation(sub, 0)
	testing.expect_value(t, sub.mesh.uvs[0], vmath.Vec2{0, 0})
	testing.expect_value(t, sub.mesh.colors[0], vmath.Vec4{0.5, 0.5, 0.5, 1})
}

@(private)
morph_triangle_bin :: proc() -> []byte {
	bin := make([]byte, 174)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_f32s(bin, 96, []f32{0, 0, 5, 0, 0, 5, 0, 0, 5})
	put_f32s(bin, 132, []f32{2, 0, 0, 2, 0, 0, 2, 0, 0})
	put_u16s(bin, 168, []u16{0, 1, 2})
	return bin
}

@(private)
morph_triangle_json :: proc(node_weights: string, mesh_weights: string) -> string {
	node_part := ""
	if node_weights != "" {
		node_part = strings.concatenate(
			[]string{`,"weights":[`, node_weights, `]`},
			context.temp_allocator,
		)
	}
	mesh_part := ""
	if mesh_weights != "" {
		mesh_part = strings.concatenate(
			[]string{`"weights":[`, mesh_weights, `],`},
			context.temp_allocator,
		)
	}
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0`,
			node_part,
			`}],`,
			`"meshes":[{`,
			mesh_part,
			`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"targets":[{"POSITION":4,"NORMAL":5}]}]}],`,
			`"buffers":[{"byteLength":174}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":168,"byteLength":6},` +
			`{"buffer":0,"byteOffset":96,"byteLength":36},` +
			`{"buffer":0,"byteOffset":132,"byteLength":36}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":5,"componentType":5126,"count":3,"type":"VEC3"}]}`,
		},
		context.temp_allocator,
	)
}

@(private)
morph_unskinned_anim_bin :: proc() -> []byte {
	bin := make([]byte, 190)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_f32s(bin, 96, []f32{0, 0, 5, 0, 0, 5, 0, 0, 5})
	put_f32s(bin, 132, []f32{2, 0, 0, 2, 0, 0, 2, 0, 0})
	put_u16s(bin, 168, []u16{0, 1, 2})
	put_f32s(bin, 174, []f32{0, 2})
	put_f32s(bin, 182, []f32{0, 1})
	return bin
}

@(private)
morph_unskinned_anim_json :: proc() -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0,"weights":[0]}],`,
			`"animations":[{"samplers":[{"input":6,"interpolation":"LINEAR","output":7}],"channels":[{"sampler":0,"target":{"node":0,"path":"weights"}}]}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"targets":[{"POSITION":4,"NORMAL":5}]}]}],`,
			`"buffers":[{"byteLength":190}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":168,"byteLength":6},` +
			`{"buffer":0,"byteOffset":96,"byteLength":36},` +
			`{"buffer":0,"byteOffset":132,"byteLength":36},` +
			`{"buffer":0,"byteOffset":174,"byteLength":8},` +
			`{"buffer":0,"byteOffset":182,"byteLength":8}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":5,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":6,"componentType":5126,"count":2,"type":"SCALAR"},` +
			`{"bufferView":7,"componentType":5126,"count":2,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
}

@(private)
morph_uv_color_bin :: proc() -> []byte {
	bin := make([]byte, 310)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_f32s(bin, 96, []f32{0, 0, 5, 0, 0, 5, 0, 0, 5})
	put_f32s(bin, 132, []f32{2, 0, 0, 2, 0, 0, 2, 0, 0})
	put_u16s(bin, 168, []u16{0, 1, 2})
	put_f32s(bin, 174, []f32{0.5, 0, 0.5, 0, 0.5, 0})
	put_f32s(bin, 198, []f32{0.5, 0.5, 0.5, 1, 0.5, 0.5, 0.5, 1, 0.5, 0.5, 0.5, 1})
	put_f32s(bin, 246, []f32{0.5, 0, 0, 0, 0.5, 0, 0, 0, 0.5, 0, 0, 0})
	put_f32s(bin, 294, []f32{0, 2})
	put_f32s(bin, 302, []f32{0, 1})
	return bin
}

@(private)
morph_uv_color_json :: proc() -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0,"weights":[0]}],`,
			`"animations":[{"samplers":[{"input":9,"interpolation":"LINEAR","output":10}],"channels":[{"sampler":0,"target":{"node":0,"path":"weights"}}]}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2,"COLOR_0":7},"indices":3,"targets":[{"POSITION":4,"NORMAL":5,"TEXCOORD_0":6,"COLOR_0":8}]}]}],`,
			`"buffers":[{"byteLength":310}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":168,"byteLength":6},` +
			`{"buffer":0,"byteOffset":96,"byteLength":36},` +
			`{"buffer":0,"byteOffset":132,"byteLength":36},` +
			`{"buffer":0,"byteOffset":174,"byteLength":24},` +
			`{"buffer":0,"byteOffset":198,"byteLength":48},` +
			`{"buffer":0,"byteOffset":246,"byteLength":48},` +
			`{"buffer":0,"byteOffset":294,"byteLength":8},` +
			`{"buffer":0,"byteOffset":302,"byteLength":8}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":5,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":6,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":7,"componentType":5126,"count":3,"type":"VEC4"},` +
			`{"bufferView":8,"componentType":5126,"count":3,"type":"VEC4"},` +
			`{"bufferView":9,"componentType":5126,"count":2,"type":"SCALAR"},` +
			`{"bufferView":10,"componentType":5126,"count":2,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
}
