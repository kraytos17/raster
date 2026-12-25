package gltf

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "src:assets"
import "src:pbr"
import "src:vmath"

@(test)
test_gltf_error_cases :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	expect_err :: proc(t: ^testing.T, glb: []u8, want: assets.Asset_Error, label: string) {
		_, err := parse_bytes(glb, ".")
		testing.expect(t, err == want, label)
	}

	// Bad magic: falls through to JSON parsing and fails there.
	bad_magic := build_glb(triangle_json(len(bin), len(png), "", ""), bin)
	defer delete(bad_magic)
	bad_magic[0] = 'X'
	expect_err(t, bad_magic, .MalformedGltf, "bad magic")

	mutated :: proc(
		t: ^testing.T,
		bin: []byte,
		png_length: int,
		json_text: string,
		want: assets.Asset_Error,
		label: string,
	) {
		glb := build_glb(json_text, bin)
		defer delete(glb)
		_, err := parse_bytes(glb, ".")
		testing.expect(t, err == want, label)
		_ = png_length
	}

	base := triangle_json(len(bin), len(png), "", "")
	mutated(
		t,
		bin,
		len(png),
		strings_replace(
			base,
			`"count":3,"type":"VEC3"},{"bufferView":1`,
			`"count":4,"type":"VEC3"},{"bufferView":1`,
		),
		.MalformedGltf,
		"accessor overrun",
	)
	mutated(
		t,
		bin,
		len(png),
		strings_replace(
			base,
			`"count":3,"type":"VEC3"},{"bufferView":1`,
			`"count":4000000000,"type":"VEC3"},{"bufferView":1`,
		),
		.MalformedGltf,
		"huge accessor count",
	)
	mutated(
		t,
		bin,
		len(png),
		triangle_json(len(bin), len(png), "", `,"mode":7`),
		.UnsupportedGltf,
		"unknown primitive mode",
	)
	mutated(
		t,
		bin,
		len(png),
		strings_replace(
			base,
			`"asset":{"version":"2.0"}`,
			`"asset":{"version":"2.0"},"extensionsRequired":["KHR_draco_mesh_compression"]`,
		),
		.UnsupportedGltf,
		"required extension",
	)
	mutated(
		t,
		bin,
		len(png),
		strings_replace(base, `"POSITION":0,`, ``),
		.MalformedGltf,
		"missing POSITION",
	)
	mutated(
		t,
		bin,
		len(png),
		`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[]}],"buffers":[{"byteLength":0}]}`,
		.EmptyMesh,
		"empty scene",
	)
	mutated(
		t,
		bin,
		len(png),
		`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"children":[1]},{"children":[0]}],"buffers":[{"byteLength":0}]}`,
		.MalformedGltf,
		"node cycle",
	)
	// Two primitives referencing different materials.
	two_materials := strings_replace(
		base,
		`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]`,
		`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0},{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":1}]`,
	)
	two_materials = strings_replace(
		two_materials,
		`"roughnessFactor":0.5,"baseColorTexture":{"index":0}}}],`,
		`"roughnessFactor":0.5,"baseColorTexture":{"index":0}}},{"pbrMetallicRoughness":{"metallicFactor":0.5}}],`,
	)
	two_glb := build_glb(two_materials, bin)
	defer delete(two_glb)
	multi_subs, multi_err := parse_bytes(two_glb, ".")
	testing.expect_value(t, multi_err, assets.Asset_Error.None)
	defer destroy_submeshes(&multi_subs)
	testing.expect_value(t, len(multi_subs), 2)
	testing.expect_value(t, multi_subs[0].material.factors.base_color, vmath.Vec3{1, 0.5, 0.25})
	testing.expect_value(t, multi_subs[1].material.factors.metallic, f32(0.5))
	testing.expect_value(t, len(multi_subs[0].mesh.indices) + len(multi_subs[1].mesh.indices), 6)
	testing.expect_value(t, multi_subs[1].mesh.positions[1], vmath.Vec3{1, 0, 0})

	// Mixed absent/present material: material-0 bucket plus default bucket.
	mixed_defaults := strings_replace(
		base,
		`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]`,
		`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0},{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]`,
	)
	mixed_glb := build_glb(mixed_defaults, bin)
	defer delete(mixed_glb)
	mixed_subs, mixed_err := parse_bytes(mixed_glb, ".")
	testing.expect_value(t, mixed_err, assets.Asset_Error.None)
	defer destroy_submeshes(&mixed_subs)
	testing.expect_value(t, len(mixed_subs), 2)
	testing.expect_value(t, mixed_subs[1].material.factors, pbr.material_default())
	testing.expect(
		t,
		!mixed_subs[1].material.has_base_color_texture,
		"default bucket has no textures",
	)
}

@(test)
test_gltf_external_files :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(nil)
	defer delete(bin)

	bin_path := "gltf_test_tmp.bin"
	png_path := "gltf_test_tmp.png"
	json_path := "gltf_test_tmp.gltf"
	defer os.remove(bin_path)
	defer os.remove(png_path)
	defer os.remove(json_path)
	testing.expect(t, os.write_entire_file(bin_path, bin) == nil, "write bin")
	testing.expect(t, os.write_entire_file(png_path, png) == nil, "write png")
	geometry_length := 102
	json_text := strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]}],`,
			`"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,0.5,0.25,1],"metallicFactor":0.25,"roughnessFactor":0.5,"baseColorTexture":{"index":0}}}],`,
			`"textures":[{"source":0}],`,
			`"images":[{"uri":"gltf_test_tmp.png","mimeType":"image/png"}],`,
			`"buffers":[{"uri":"gltf_test_tmp.bin","byteLength":`,
			fmt.tprintf("%d", geometry_length),
			`}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":96,"byteLength":6}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
	json_bytes := make([]byte, len(json_text))
	defer delete(json_bytes)
	copy(json_bytes, json_text)
	testing.expect(t, os.write_entire_file(json_path, json_bytes) == nil, "write json")

	submeshes, err := load(json_path)
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	material := &submeshes[0].material
	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect(t, material.has_base_color_texture, "external png texture loaded")
	testing.expect_value(t, material.factors.base_color, vmath.Vec3{1, 0.5, 0.25})
}

@(test)
test_gltf_cubicspline_output_count_mismatch :: proc(t: ^testing.T) {
	bin := skin_cubic_bin()
	defer delete(bin)
	glb := build_glb(skin_cubic_json(4), bin)
	defer delete(glb)

	_, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
}

@(test)
test_gltf_joints_without_weights_rejected :: proc(t: ^testing.T) {
	bin := skin_triangle_bin()
	defer delete(bin)
	glb := build_glb(skin_triangle_json(false), bin)
	defer delete(glb)

	_, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
}
