package gltf

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import "src:assets"
import "src:vmath"

@(test)
test_sampler_segment_edges :: proc(t: ^testing.T) {
	empty := Sampler {
		components    = 3,
		interpolation = .Linear,
	}
	index, alpha := sampler_segment(&empty, 1)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, alpha, f32(0))

	single := Sampler {
		times         = []f32{2},
		output        = []f32{1, 2, 3},
		components    = 3,
		interpolation = .Linear,
	}
	index, alpha = sampler_segment(&single, 99)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, alpha, f32(0))

	sampler := Sampler {
		times         = []f32{0, 1, 2, 4},
		output        = []f32{0, 0, 0, 1, 1, 1, 2, 2, 2, 4, 4, 4},
		components    = 3,
		interpolation = .Linear,
	}
	index, alpha = sampler_segment(&sampler, -5)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, alpha, f32(0))

	index, alpha = sampler_segment(&sampler, 3)
	testing.expect_value(t, index, 2)
	testing.expect_value(t, alpha, f32(0.5))

	index, alpha = sampler_segment(&sampler, 4)
	testing.expect_value(t, index, 3)
	testing.expect_value(t, alpha, f32(0))

	index, alpha = sampler_segment(&sampler, 99)
	testing.expect_value(t, index, 3)
	testing.expect_value(t, alpha, f32(0))

	dup := Sampler {
		times         = []f32{0, 1, 1, 2},
		output        = []f32{0, 1, 2, 3},
		components    = 1,
		interpolation = .Linear,
	}
	index, alpha = sampler_segment(&dup, 1)
	testing.expect_value(t, index, 2)
	testing.expect_value(t, alpha, f32(0))
}

@(test)
test_slerp_midpoint_and_sign_flip :: proc(t: ^testing.T) {
	a := vmath.Vec4{0, 0, 0, 1}
	testing.expect_value(t, slerp(a, a, 0.5), a)
	testing.expect_value(t, slerp(a, {0, 0, 0, -1}, 0.5), a)

	b := vmath.Vec4{0, 0, 0.7071068, 0.7071068}
	mid := slerp(a, b, 0.5)
	testing.expect(t, abs(mid.z - 0.3826834) < 1e-5, "slerp midpoint z is sin(pi/8)")
	testing.expect(t, abs(mid.w - 0.9238795) < 1e-5, "slerp midpoint w is cos(pi/8)")
}

@(test)
test_sample_all_linear_and_step :: proc(t: ^testing.T) {
	sampler := Sampler {
		times         = []f32{0, 2},
		output        = []f32{0, 0, 0, 2, 4, 6},
		components    = 3,
		interpolation = .Linear,
	}
	out: [3]f32
	sample_all(&sampler, 1, out[:])
	testing.expect_value(t, out, [3]f32{1, 2, 3})

	sampler.interpolation = .Step
	sample_all(&sampler, 1.9, out[:])
	testing.expect_value(t, out, [3]f32{0, 0, 0})

	sample_all(&sampler, 2, out[:])
	testing.expect_value(t, out, [3]f32{2, 4, 6})
}

@(test)
test_sample_cubic_smoothstep_midpoint :: proc(t: ^testing.T) {
	sampler := Sampler {
		times         = []f32{0, 1},
		// Per key: [inTangent, value, outTangent] with comps=1.
		output        = []f32{0, 0, 0, 0, 1, 0},
		components    = 1,
		interpolation = .CubicSpline,
	}
	testing.expect_value(t, sample_cubic(&sampler, 0).x, f32(0))
	mid := sample_cubic(&sampler, 0.5)
	testing.expect(t, abs(mid.x - 0.5) < 1e-6, "cubic midpoint is smoothstep(0.5)")
	testing.expect_value(t, sample_cubic(&sampler, 1).x, f32(1))
	testing.expect_value(t, sample_cubic(&sampler, 5).x, f32(1))
	testing.expect(
		t,
		!math.is_nan(mid.y) && !math.is_inf(mid.y) && !math.is_nan(mid.z) && !math.is_inf(mid.z),
		"untouched components stay default",
	)
}

@(test)
test_gltf_skinning_blends_positions :: proc(t: ^testing.T) {
	bin := skin_triangle_bin()
	defer delete(bin)
	glb := build_glb(skin_triangle_json(true), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect_value(t, mesh.positions[0], vmath.Vec3{10, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{6, 10, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{0, 21, 0})
	for normal in mesh.normals {
		testing.expect_value(t, normal, vmath.Vec3{0, 0, 1})
	}
}

@(test)
test_gltf_animation_reskins_at_time :: proc(t: ^testing.T) {
	bin := skin_anim_bin()
	defer delete(bin)
	glb := build_glb(skin_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect(t, sub.skin_rig != nil, "skin rig built")
	testing.expect(t, sub.skin_rig.has_anim, "animation parsed")
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{10, 0, 5})

	apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{15, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{8.5, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 5})

	apply_animation(sub, 0)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{6, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 5})

	apply_animation(sub, 3)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{15, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{8.5, 10, 5})
}

@(test)
test_gltf_animation_cache_shared_across_submeshes :: proc(t: ^testing.T) {
	bin := skin_anim_bin()
	defer delete(bin)
	glb := build_glb(skin_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	rig := submeshes[0].skin_rig
	testing.expect(t, rig != nil, "skin rig built")
	testing.expect_value(t, rig.eval_count, 0)

	// Shallow copies share the rig pointer and bind/mesh dynamics; the
	// copies are never destroyed individually (delete header only).
	subs := make([dynamic]Submesh, 0, context.allocator)
	defer delete(subs)
	append(&subs, submeshes[0])
	append(&subs, submeshes[0])

	apply_animation(&subs[0], 1)
	testing.expect_value(t, rig.eval_count, 1)
	apply_animation(&subs[1], 1)
	testing.expect_value(t, rig.eval_count, 1)
	testing.expect_value(t, subs[1].mesh.positions[0], vmath.Vec3{15, 0, 5})
	testing.expect_value(t, subs[1].mesh.positions[1], vmath.Vec3{8.5, 10, 5})
	testing.expect_value(t, subs[1].mesh.positions[2], vmath.Vec3{0, 21, 5})

	apply_animation(&subs[0], 1)
	testing.expect_value(t, rig.eval_count, 1)

	apply_animation(&subs[0], 0.5)
	testing.expect_value(t, rig.eval_count, 2)

	// 2.5 wraps to 0.5 (duration 2): cache key is the wrapped time.
	apply_animation(&subs[1], 2.5)
	testing.expect_value(t, rig.eval_count, 2)
}

@(test)
test_gltf_animation_cubicspline_reskins :: proc(t: ^testing.T) {
	bin := skin_cubic_bin()
	defer delete(bin)
	glb := build_glb(skin_cubic_json(6), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect(t, sub.skin_rig != nil, "skin rig built")
	testing.expect_value(
		t,
		sub.skin_rig.anims[0].samplers[0].interpolation,
		Anim_Interpolation.CubicSpline,
	)

	// t=0.5 is u=0.25 with zero tangents: x = 0.84375*10 + 0.15625*20
	// = 11.5625 (linear would give 12.5).
	apply_animation(sub, 0.5)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{11.5625, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{6.78125, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 5})
}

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
test_gltf_multi_animation_selection :: proc(t: ^testing.T) {
	bin := skin_multi_anim_bin()
	defer delete(bin)
	glb := build_glb(skin_multi_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect(t, sub.skin_rig != nil, "skin rig built")
	testing.expect_value(t, len(sub.skin_rig.anims), 2)

	apply_animation(sub, 1, 0)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{15, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{8.5, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 21, 5})
	testing.expect_value(t, sub.skin_rig.eval_count, 1)

	apply_animation(sub, 1, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{6, 15, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 31, 5})
	testing.expect_value(t, sub.skin_rig.eval_count, 2)

	apply_animation(sub, 1, 1)
	testing.expect_value(t, sub.skin_rig.eval_count, 2)

	apply_animation(sub, 1, 5)
	testing.expect_value(t, sub.skin_rig.eval_count, 2)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3{0, 31, 5})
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
skin_triangle_bin :: proc() -> []byte {
	bin := make([]byte, 266)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	joints := [12]u8{0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0}
	mem.copy(&bin[72], raw_data(joints[:]), len(joints))
	put_f32s(bin, 84, []f32{1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1, 0, 0})
	identity := [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
	put_f32s(bin, 132, identity[:])
	put_f32s(bin, 196, identity[:])
	put_u16s(bin, 260, []u16{0, 1, 2})
	return bin
}

@(private)
skin_triangle_json :: proc(with_weights: bool) -> string {
	weights_attr := `,"WEIGHTS_0":3` if with_weights else ""
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0,"skin":0,"children":[1,2]},{"translation":[10,0,0]},{"translation":[0,20,0]}],`,
			`"skins":[{"joints":[1,2],"inverseBindMatrices":5,"skeleton":1}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"JOINTS_0":2`,
			weights_attr,
			`},"indices":4}]}],`,
			`"buffers":[{"byteLength":266}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":12},` +
			`{"buffer":0,"byteOffset":84,"byteLength":48},` +
			`{"buffer":0,"byteOffset":132,"byteLength":128},` +
			`{"buffer":0,"byteOffset":260,"byteLength":6}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5121,"count":3,"type":"VEC4"},` +
			`{"bufferView":3,"componentType":5126,"count":3,"type":"VEC4"},` +
			`{"bufferView":5,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":2,"type":"MAT4"}]}`,
		},
		context.temp_allocator,
	)
}


@(private)
skin_anim_bin :: proc() -> []byte {
	bin := make([]byte, 298)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	joints := [12]u8{0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0}
	mem.copy(&bin[72], raw_data(joints[:]), len(joints))
	put_f32s(bin, 84, []f32{1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1, 0, 0})
	identity := [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
	put_f32s(bin, 132, identity[:])
	put_f32s(bin, 196, identity[:])
	put_u16s(bin, 260, []u16{0, 1, 2})
	put_f32s(bin, 266, []f32{0, 2})
	put_f32s(bin, 274, []f32{10, 0, 0, 20, 0, 0})
	return bin
}

@(private)
skin_anim_json :: proc() -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0,"skin":0,"children":[1,2],"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,5,1]},{"translation":[10,0,0]},{"translation":[0,20,0]}],`,
			`"skins":[{"joints":[1,2],"inverseBindMatrices":5,"skeleton":1}],`,
			`"animations":[{"samplers":[{"input":6,"interpolation":"LINEAR","output":7}],"channels":[{"sampler":0,"target":{"node":1,"path":"translation"}}]}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"JOINTS_0":2,"WEIGHTS_0":3},"indices":4}]}],`,
			`"buffers":[{"byteLength":298}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":12},` +
			`{"buffer":0,"byteOffset":84,"byteLength":48},` +
			`{"buffer":0,"byteOffset":132,"byteLength":128},` +
			`{"buffer":0,"byteOffset":260,"byteLength":6},` +
			`{"buffer":0,"byteOffset":266,"byteLength":8},` +
			`{"buffer":0,"byteOffset":274,"byteLength":24}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5121,"count":3,"type":"VEC4"},` +
			`{"bufferView":3,"componentType":5126,"count":3,"type":"VEC4"},` +
			`{"bufferView":5,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":2,"type":"MAT4"},` +
			`{"bufferView":6,"componentType":5126,"count":2,"type":"SCALAR"},` +
			`{"bufferView":7,"componentType":5126,"count":2,"type":"VEC3"}]}`,
		},
		context.temp_allocator,
	)
}


@(private)
skin_cubic_bin :: proc() -> []byte {
	bin := make([]byte, 346)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	joints := [12]u8{0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0}
	mem.copy(&bin[72], raw_data(joints[:]), len(joints))
	put_f32s(bin, 84, []f32{1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1, 0, 0})
	identity := [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
	put_f32s(bin, 132, identity[:])
	put_f32s(bin, 196, identity[:])
	put_u16s(bin, 260, []u16{0, 1, 2})
	put_f32s(bin, 266, []f32{0, 2})
	// Per key: [inTangent, value, outTangent], zero tangents.
	put_f32s(bin, 274, []f32{0, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 20, 0, 0, 0, 0, 0})
	return bin
}

@(private)
skin_cubic_json :: proc(output_count: int) -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0,"skin":0,"children":[1,2],"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,5,1]},{"translation":[10,0,0]},{"translation":[0,20,0]}],`,
			`"skins":[{"joints":[1,2],"inverseBindMatrices":5,"skeleton":1}],`,
			`"animations":[{"samplers":[{"input":6,"interpolation":"CUBICSPLINE","output":7}],"channels":[{"sampler":0,"target":{"node":1,"path":"translation"}}]}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"JOINTS_0":2,"WEIGHTS_0":3},"indices":4}]}],`,
			`"buffers":[{"byteLength":346}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":12},` +
			`{"buffer":0,"byteOffset":84,"byteLength":48},` +
			`{"buffer":0,"byteOffset":132,"byteLength":128},` +
			`{"buffer":0,"byteOffset":260,"byteLength":6},` +
			`{"buffer":0,"byteOffset":266,"byteLength":8},` +
			`{"buffer":0,"byteOffset":274,"byteLength":72}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5121,"count":3,"type":"VEC4"},` +
			`{"bufferView":3,"componentType":5126,"count":3,"type":"VEC4"},` +
			`{"bufferView":5,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":2,"type":"MAT4"},` +
			`{"bufferView":6,"componentType":5126,"count":2,"type":"SCALAR"},` +
			`{"bufferView":7,"componentType":5126,"count":`,
			fmt.tprintf("%d", output_count),
			`,"type":"VEC3"}]}`,
		},
		context.temp_allocator,
	)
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
skin_morph_anim_bin :: proc() -> []byte {
	bin := make([]byte, 342)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	joints := [12]u8{0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0}
	mem.copy(&bin[72], raw_data(joints[:]), len(joints))
	put_f32s(bin, 84, []f32{1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1, 0, 0})
	identity := [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
	put_f32s(bin, 132, identity[:])
	put_f32s(bin, 196, identity[:])
	put_u16s(bin, 260, []u16{0, 1, 2})
	put_f32s(bin, 266, []f32{0, 2})
	put_f32s(bin, 274, []f32{10, 0, 0, 20, 0, 0})
	put_f32s(bin, 298, []f32{0, 0, 5, 0, 0, 5, 0, 0, 5})
	put_f32s(bin, 334, []f32{0, 1})
	return bin
}

@(private)
skin_morph_anim_json :: proc() -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0,"skin":0,"weights":[0],"children":[1,2],"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,5,1]},{"translation":[10,0,0]},{"translation":[0,20,0]}],`,
			`"skins":[{"joints":[1,2],"inverseBindMatrices":5,"skeleton":1}],`,
			`"animations":[{"samplers":[{"input":6,"interpolation":"LINEAR","output":7},{"input":6,"interpolation":"LINEAR","output":9}],"channels":[{"sampler":0,"target":{"node":1,"path":"translation"}},{"sampler":1,"target":{"node":0,"path":"weights"}}]}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"JOINTS_0":2,"WEIGHTS_0":3},"indices":4,"targets":[{"POSITION":8}]}]}],`,
			`"buffers":[{"byteLength":342}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":12},` +
			`{"buffer":0,"byteOffset":84,"byteLength":48},` +
			`{"buffer":0,"byteOffset":132,"byteLength":128},` +
			`{"buffer":0,"byteOffset":260,"byteLength":6},` +
			`{"buffer":0,"byteOffset":266,"byteLength":8},` +
			`{"buffer":0,"byteOffset":274,"byteLength":24},` +
			`{"buffer":0,"byteOffset":298,"byteLength":36},` +
			`{"buffer":0,"byteOffset":334,"byteLength":8}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5121,"count":3,"type":"VEC4"},` +
			`{"bufferView":3,"componentType":5126,"count":3,"type":"VEC4"},` +
			`{"bufferView":5,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":2,"type":"MAT4"},` +
			`{"bufferView":6,"componentType":5126,"count":2,"type":"SCALAR"},` +
			`{"bufferView":7,"componentType":5126,"count":2,"type":"VEC3"},` +
			`{"bufferView":8,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":9,"componentType":5126,"count":2,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
}


@(private)
skin_multi_anim_bin :: proc() -> []byte {
	bin := make([]byte, 322)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	joints := [12]u8{0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0}
	mem.copy(&bin[72], raw_data(joints[:]), len(joints))
	put_f32s(bin, 84, []f32{1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1, 0, 0})
	identity := [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
	put_f32s(bin, 132, identity[:])
	put_f32s(bin, 196, identity[:])
	put_u16s(bin, 260, []u16{0, 1, 2})
	put_f32s(bin, 266, []f32{0, 2})
	put_f32s(bin, 274, []f32{10, 0, 0, 20, 0, 0})
	put_f32s(bin, 298, []f32{0, 20, 0, 0, 40, 0})
	return bin
}

@(private)
skin_multi_anim_json :: proc() -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0,"skin":0,"children":[1,2],"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,5,1]},{"translation":[10,0,0]},{"translation":[0,20,0]}],`,
			`"skins":[{"joints":[1,2],"inverseBindMatrices":5,"skeleton":1}],`,
			`"animations":[{"samplers":[{"input":6,"interpolation":"LINEAR","output":7}],"channels":[{"sampler":0,"target":{"node":1,"path":"translation"}}]},{"samplers":[{"input":6,"interpolation":"LINEAR","output":8}],"channels":[{"sampler":0,"target":{"node":2,"path":"translation"}}]}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"JOINTS_0":2,"WEIGHTS_0":3},"indices":4}]}],`,
			`"buffers":[{"byteLength":322}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":12},` +
			`{"buffer":0,"byteOffset":84,"byteLength":48},` +
			`{"buffer":0,"byteOffset":132,"byteLength":128},` +
			`{"buffer":0,"byteOffset":260,"byteLength":6},` +
			`{"buffer":0,"byteOffset":266,"byteLength":8},` +
			`{"buffer":0,"byteOffset":274,"byteLength":24},` +
			`{"buffer":0,"byteOffset":298,"byteLength":24}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5121,"count":3,"type":"VEC4"},` +
			`{"bufferView":3,"componentType":5126,"count":3,"type":"VEC4"},` +
			`{"bufferView":5,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":2,"type":"MAT4"},` +
			`{"bufferView":6,"componentType":5126,"count":2,"type":"SCALAR"},` +
			`{"bufferView":7,"componentType":5126,"count":2,"type":"VEC3"},` +
			`{"bufferView":8,"componentType":5126,"count":2,"type":"VEC3"}]}`,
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
