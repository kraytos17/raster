package assets

import base64 "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "src:memory"
import "src:pbr"
import "src:vmath"

@(private = "file")
TEST_PNG_1X1_B64 :: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNgYGBgAAAABQABeqhXUAAAAABJRU5ErkJggg=="

@(private = "file")
put_u32_le :: proc(dst: []byte, offset: int, value: u32) {
	dst[offset] = u8(value)
	dst[offset + 1] = u8(value >> 8)
	dst[offset + 2] = u8(value >> 16)
	dst[offset + 3] = u8(value >> 24)
}

@(private = "file")
put_f32s :: proc(dst: []byte, offset: int, values: []f32) {
	mem.copy(&dst[offset], raw_data(values), len(values) * size_of(f32))
}

@(private = "file")
put_u16s :: proc(dst: []byte, offset: int, values: []u16) {
	mem.copy(&dst[offset], raw_data(values), len(values) * size_of(u16))
}

@(private = "file")
build_glb :: proc(json_text: string, bin: []byte) -> []u8 {
	json_padded := (len(json_text) + 3) / 4 * 4
	bin_padded := (len(bin) + 3) / 4 * 4
	total := 12 + 8 + json_padded + 8 + bin_padded
	out := make([]u8, total)
	copy(out[0:4], "glTF")
	put_u32_le(out, 4, 2)
	put_u32_le(out, 8, u32(total))
	put_u32_le(out, 12, u32(json_padded))
	put_u32_le(out, 16, 0x4E4F534A)
	copy(out[20:20 + len(json_text)], json_text)
	for index in 20 + len(json_text) ..< 20 + json_padded {
		out[index] = ' '
	}
	bin_header := 20 + json_padded
	put_u32_le(out, bin_header, u32(bin_padded))
	put_u32_le(out, bin_header + 4, 0x004E4942)
	copy(out[bin_header + 8:bin_header + 8 + len(bin)], bin)
	return out
}

// Triangle geometry (36 B positions, 36 B normals, 24 B uvs, 6 B indices)
// followed by the optional PNG payload.
@(private = "file")
triangle_bin :: proc(png: []byte) -> []byte {
	bin := make([]byte, 102 + len(png))
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_u16s(bin, 96, []u16{0, 1, 2})
	copy(bin[102:], png)
	return bin
}

@(private = "file")
triangle_json :: proc(
	bin_length: int,
	png_length: int,
	node_extra: string,
	primitive_extra: string,
) -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,`,
			`"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0`,
			node_extra,
			`}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0`,
			primitive_extra,
			`}]}],`,
			`"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,0.5,0.25,1],"metallicFactor":0.25,"roughnessFactor":0.5,"baseColorTexture":{"index":0}}}],`,
			`"textures":[{"source":0}],`,
			`"images":[{"bufferView":4,"mimeType":"image/png"}],`,
			`"buffers":[{"byteLength":`,
			fmt.tprintf("%d", bin_length),
			`}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":96,"byteLength":6},` +
			`{"buffer":0,"byteOffset":102,"byteLength":`,
			fmt.tprintf("%d", png_length),
			`}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
}

@(private = "file")
test_png_bytes :: proc(t: ^testing.T) -> []byte {
	decoded, err := base64.decode(TEST_PNG_1X1_B64)
	testing.expect(t, err == nil, "1x1 png base64 decodes")
	return decoded
}

@(test)
test_gltf_glb_triangle_with_texture :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(triangle_json(len(bin), len(png), "", ""), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	material := &submeshes[0].material

	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect_value(t, len(mesh.indices), 3)
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{1, 0, 0})
	testing.expect_value(t, mesh.normals[0], vmath.Vec3f{0, 0, 1})
	testing.expect_value(t, mesh.uvs[2], vmath.Vec2f{0, 1})
	testing.expect_value(t, mesh.indices[2], u32(2))
	testing.expect_value(t, material.factors.base_color, vmath.Vec3f{1, 0.5, 0.25})
	testing.expect_value(t, material.factors.metallic, f32(0.25))
	testing.expect_value(t, material.factors.perceptual_roughness, f32(0.5))
	testing.expect(t, material.has_base_color_texture, "base texture loaded")
	testing.expect_value(t, material.base_color_texture.levels[0].width, 1)
	testing.expect_value(t, material.base_color_texture.levels[0].height, 1)
	testing.expect_value(t, len(mesh.tangents), 3)
	for tangent in mesh.tangents {
		testing.expect_value(t, tangent, vmath.Vec4f{1, 0, 0, 1})
	}
}

@(test)
test_gltf_node_translation_scale :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(
		triangle_json(len(bin), len(png), `,"translation":[10,0,0],"scale":[2,2,2]`, ""),
		bin,
	)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3f{10, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{12, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3f{10, 2, 0})
	testing.expect_value(t, mesh.normals[0], vmath.Vec3f{0, 0, 1})
}

@(test)
test_gltf_node_quaternion :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(
		triangle_json(len(bin), len(png), `,"rotation":[0,0,0.7071068,0.7071068]`, ""),
		bin,
	)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect(
		t,
		abs(mesh.positions[1].x) < 1e-5 && abs(mesh.positions[1].y - 1) < 1e-5,
		"+X rotates to +Y under 90 degree Z quaternion",
	)
}

@(test)
test_gltf_interleaved_accessors :: proc(t: ^testing.T) {
	// Per-vertex position+normal pairs, stride 24, no indices/material/uvs.
	bin := make([]byte, 72)
	interleaved := [18]f32{0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 1}
	put_f32s(bin, 0, interleaved[:])
	defer delete(bin)
	json_text :=
		`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],` +
		`"nodes":[{"mesh":0}],` +
		`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1}}]}],` +
		`"buffers":[{"byteLength":72}],` +
		`"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":72,"byteStride":24}],` +
		`"accessors":[` +
		`{"bufferView":0,"byteOffset":0,"componentType":5126,"count":3,"type":"VEC3"},` +
		`{"bufferView":0,"byteOffset":12,"componentType":5126,"count":3,"type":"VEC3"}]}`
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	material := &submeshes[0].material
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{1, 0, 0})
	testing.expect_value(t, mesh.normals[2], vmath.Vec3f{0, 0, 1})
	testing.expect_value(t, mesh.uvs[1], vmath.Vec2f{0, 0})
	testing.expect_value(t, mesh.indices[2], u32(2))
	testing.expect_value(t, material.factors, pbr.material_default())
}

@(test)
test_gltf_missing_normals_computed :: proc(t: ^testing.T) {
	bin := make([]byte, 36)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	defer delete(bin)
	json_text :=
		`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],` +
		`"nodes":[{"mesh":0}],` +
		`"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],` +
		`"buffers":[{"byteLength":36}],` +
		`"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36}],` +
		`"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}]}`
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	for normal in mesh.normals {
		testing.expect_value(t, normal, vmath.Vec3f{0, 0, 1})
	}
}

@(test)
test_gltf_error_cases :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	expect_err :: proc(t: ^testing.T, glb: []u8, want: Asset_Error, label: string) {
		_, err := parse_gltf_bytes(glb, ".")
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
		want: Asset_Error,
		label: string,
	) {
		glb := build_glb(json_text, bin)
		defer delete(glb)
		_, err := parse_gltf_bytes(glb, ".")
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
		triangle_json(len(bin), len(png), "", `,"mode":1`),
		.UnsupportedGltf,
		"line primitive mode",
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
	multi_subs, multi_err := parse_gltf_bytes(two_glb, ".")
	testing.expect_value(t, multi_err, Asset_Error.None)
	defer gltf_submeshes_destroy(&multi_subs)
	testing.expect_value(t, len(multi_subs), 2)
	testing.expect_value(t, multi_subs[0].material.factors.base_color, vmath.Vec3f{1, 0.5, 0.25})
	testing.expect_value(t, multi_subs[1].material.factors.metallic, f32(0.5))
	testing.expect_value(t, len(multi_subs[0].mesh.indices) + len(multi_subs[1].mesh.indices), 6)
	testing.expect_value(t, multi_subs[1].mesh.positions[1], vmath.Vec3f{1, 0, 0})

	// Mixed absent/present material: material-0 bucket plus default bucket.
	mixed_defaults := strings_replace(
		base,
		`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]`,
		`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0},{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]`,
	)
	mixed_glb := build_glb(mixed_defaults, bin)
	defer delete(mixed_glb)
	mixed_subs, mixed_err := parse_gltf_bytes(mixed_glb, ".")
	testing.expect_value(t, mixed_err, Asset_Error.None)
	defer gltf_submeshes_destroy(&mixed_subs)
	testing.expect_value(t, len(mixed_subs), 2)
	testing.expect_value(t, mixed_subs[1].material.factors, pbr.material_default())
	testing.expect(
		t,
		!mixed_subs[1].material.has_base_color_texture,
		"default bucket has no textures",
	)
}

@(private = "file")
strings_replace :: proc(source, old, new: string) -> string {
	parts := make([dynamic]string, 0, 4, context.temp_allocator)
	rest := source
	for {
		index := index_of(rest, old)
		if index < 0 {
			append(&parts, rest)
			break
		}
		append(&parts, rest[:index], new)
		rest = rest[index + len(old):]
	}
	return strings.concatenate(parts[:], context.temp_allocator)
}

@(private = "file")
index_of :: proc(text, needle: string) -> int {
	if len(needle) == 0 || len(text) < len(needle) {
		return -1
	}
	for index in 0 ..= len(text) - len(needle) {
		if text[index:index + len(needle)] == needle {
			return index
		}
	}
	return -1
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

	submeshes, err := load_gltf(json_path)
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	material := &submeshes[0].material
	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect(t, material.has_base_color_texture, "external png texture loaded")
	testing.expect_value(t, material.factors.base_color, vmath.Vec3f{1, 0.5, 0.25})
}

@(private = "file")
color_triangle_bin :: proc(vec4: bool) -> []byte {
	color_len := 48 if vec4 else 36
	bin := make([]byte, 96 + color_len + 6)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	if vec4 {
		put_f32s(bin, 96, []f32{1, 0, 0, 0.5, 0, 1, 0, 0.25, 0, 0, 1, 0.75})
	} else {
		put_f32s(bin, 96, []f32{1, 0, 0, 0, 1, 0, 0, 0, 1})
	}
	put_u16s(bin, 96 + color_len, []u16{0, 1, 2})
	return bin
}

@(private = "file")
color_triangle_json :: proc(bin_length: int, vec4: bool, color_count: int) -> string {
	color_len := 48 if vec4 else 36
	color_type := "VEC4" if vec4 else "VEC3"
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2,"COLOR_0":4},"indices":3,"material":0}]}],`,
			`"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,1,1,1]}}],`,
			`"buffers":[{"byteLength":`,
			fmt.tprintf("%d", bin_length),
			`}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":`,
			fmt.tprintf("%d", 96 + color_len),
			`,"byteLength":6},` + `{"buffer":0,"byteOffset":96,"byteLength":`,
			fmt.tprintf("%d", color_len),
			`}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":`,
			fmt.tprintf("%d", color_count),
			`,"type":"`,
			color_type,
			`"}]}`,
		},
		context.temp_allocator,
	)
}

@(test)
test_gltf_color0_vec3 :: proc(t: ^testing.T) {
	bin := color_triangle_bin(false)
	defer delete(bin)
	glb := build_glb(color_triangle_json(len(bin), false, 3), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.colors), 3)
	testing.expect_value(t, mesh.colors[0], vmath.Vec4f{1, 0, 0, 1})
	testing.expect_value(t, mesh.colors[1], vmath.Vec4f{0, 1, 0, 1})
	testing.expect_value(t, mesh.colors[2], vmath.Vec4f{0, 0, 1, 1})
}

@(test)
test_gltf_color0_vec4_alpha_preserved :: proc(t: ^testing.T) {
	bin := color_triangle_bin(true)
	defer delete(bin)
	glb := build_glb(color_triangle_json(len(bin), true, 3), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.colors), 3)
	testing.expect_value(t, mesh.colors[0], vmath.Vec4f{1, 0, 0, 0.5})
	testing.expect_value(t, mesh.colors[1], vmath.Vec4f{0, 1, 0, 0.25})
	testing.expect_value(t, mesh.colors[2], vmath.Vec4f{0, 0, 1, 0.75})
}

@(test)
test_gltf_color0_count_mismatch :: proc(t: ^testing.T) {
	bin := color_triangle_bin(false)
	defer delete(bin)
	glb := build_glb(color_triangle_json(len(bin), false, 2), bin)
	defer delete(glb)

	_, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.MalformedGltf)
}

@(test)
test_gltf_color0_grouped_buckets :: proc(t: ^testing.T) {
	bin := color_triangle_bin(false)
	defer delete(bin)
	base := color_triangle_json(len(bin), false, 3)
	two := strings_replace(
		base,
		`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2,"COLOR_0":4},"indices":3,"material":0}]`,
		`"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2,"COLOR_0":4},"indices":3,"material":0},{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2,"COLOR_0":4},"indices":3,"material":1}]`,
	)
	two = strings_replace(
		two,
		`"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,1,1,1]}}],`,
		`"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,1,1,1]}},{"pbrMetallicRoughness":{"metallicFactor":0.5}}],`,
	)
	glb := build_glb(two, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 2)
	testing.expect_value(t, len(submeshes[0].mesh.colors), 3)
	testing.expect_value(t, submeshes[0].mesh.colors[1], vmath.Vec4f{0, 1, 0, 1})
	testing.expect_value(t, len(submeshes[1].mesh.colors), 3)
	testing.expect_value(t, submeshes[1].mesh.colors[1], vmath.Vec4f{0, 1, 0, 1})
}

@(test)
test_gltf_color0_absent_is_white :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(triangle_json(len(bin), len(png), "", ""), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.colors), len(mesh.positions))
	for color in mesh.colors {
		testing.expect_value(t, color, vmath.Vec4f{1, 1, 1, 1})
	}
}

@(test)
test_gltf_emissive_factor_and_texture :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"emissiveFactor":[0.5,0.25,0.125],"emissiveTexture":{"index":0}}]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.emissive, vmath.Vec3f{0.5, 0.25, 0.125})
	testing.expect(t, material.has_emissive_texture, "emissive texture loaded")
	testing.expect_value(t, material.emissive_texture.levels[0].width, 1)
	testing.expect_value(t, material.emissive_texture.levels[0].height, 1)
}

@(test)
test_gltf_emissive_factor_only :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"emissiveFactor":[0.5,0.25,0.125]}]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.emissive, vmath.Vec3f{0.5, 0.25, 0.125})
	testing.expect(t, !material.has_emissive_texture, "no emissive texture")
}

@(test)
test_gltf_emissive_factor_too_many_components :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"emissiveFactor":[0.5,0.25,0.125,1]}]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	_, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.MalformedGltf)
}

@(test)
test_gltf_occlusion_texture_with_strength :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"occlusionTexture":{"index":0,"strength":0.5}}]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.occlusion_strength, f32(0.5))
	testing.expect(t, material.has_occlusion_texture, "occlusion texture loaded")
	testing.expect_value(t, material.occlusion_texture.levels[0].width, 1)
	testing.expect_value(t, material.occlusion_texture.levels[0].height, 1)
}

@(test)
test_gltf_occlusion_default_strength :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"occlusionTexture":{"index":0}}]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.occlusion_strength, f32(1))
	testing.expect(t, material.has_occlusion_texture, "occlusion texture loaded")
}

@(test)
test_gltf_occlusion_texture_not_object :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"occlusionTexture":5}]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	_, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.MalformedGltf)
}

@(private = "file")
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

@(private = "file")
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

@(test)
test_gltf_skinning_blends_positions :: proc(t: ^testing.T) {
	bin := skin_triangle_bin()
	defer delete(bin)
	glb := build_glb(skin_triangle_json(true), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect_value(t, mesh.positions[0], vmath.Vec3f{10, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{6, 10, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3f{0, 21, 0})
	for normal in mesh.normals {
		testing.expect_value(t, normal, vmath.Vec3f{0, 0, 1})
	}
}

@(private = "file")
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

@(private = "file")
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

@(test)
test_gltf_animation_reskins_at_time :: proc(t: ^testing.T) {
	bin := skin_anim_bin()
	defer delete(bin)
	glb := build_glb(skin_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect(t, sub.skin_rig != nil, "skin rig built")
	testing.expect(t, sub.skin_rig.has_anim, "animation parsed")
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{10, 0, 5})

	gltf_apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{15, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{8.5, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 5})

	gltf_apply_animation(sub, 0)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{6, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 5})

	gltf_apply_animation(sub, 3)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{15, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{8.5, 10, 5})
}

@(test)
test_gltf_animation_cache_shared_across_submeshes :: proc(t: ^testing.T) {
	bin := skin_anim_bin()
	defer delete(bin)
	glb := build_glb(skin_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	rig := submeshes[0].skin_rig
	testing.expect(t, rig != nil, "skin rig built")
	testing.expect_value(t, rig.eval_count, 0)

	// Shallow copies share the rig pointer and bind/mesh dynamics; the
	// copies are never destroyed individually (delete header only).
	subs := make([dynamic]Gltf_Submesh, 0, context.allocator)
	defer delete(subs)
	append(&subs, submeshes[0])
	append(&subs, submeshes[0])

	gltf_apply_animation(&subs[0], 1)
	testing.expect_value(t, rig.eval_count, 1)
	gltf_apply_animation(&subs[1], 1)
	testing.expect_value(t, rig.eval_count, 1)
	testing.expect_value(t, subs[1].mesh.positions[0], vmath.Vec3f{15, 0, 5})
	testing.expect_value(t, subs[1].mesh.positions[1], vmath.Vec3f{8.5, 10, 5})
	testing.expect_value(t, subs[1].mesh.positions[2], vmath.Vec3f{0, 21, 5})

	gltf_apply_animation(&subs[0], 1)
	testing.expect_value(t, rig.eval_count, 1)

	gltf_apply_animation(&subs[0], 0.5)
	testing.expect_value(t, rig.eval_count, 2)

	// 2.5 wraps to 0.5 (duration 2): cache key is the wrapped time.
	gltf_apply_animation(&subs[1], 2.5)
	testing.expect_value(t, rig.eval_count, 2)
}

@(private = "file")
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

@(private = "file")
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

@(test)
test_gltf_animation_cubicspline_reskins :: proc(t: ^testing.T) {
	bin := skin_cubic_bin()
	defer delete(bin)
	glb := build_glb(skin_cubic_json(6), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect(t, sub.skin_rig != nil, "skin rig built")
	testing.expect_value(
		t,
		sub.skin_rig.anims[0].samplers[0].interpolation,
		Gltf_Anim_Interpolation.CubicSpline,
	)

	// t=0.5 is u=0.25 with zero tangents: x = 0.84375*10 + 0.15625*20
	// = 11.5625 (linear would give 12.5).
	gltf_apply_animation(sub, 0.5)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{11.5625, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{6.78125, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 5})
}

@(test)
test_gltf_cubicspline_output_count_mismatch :: proc(t: ^testing.T) {
	bin := skin_cubic_bin()
	defer delete(bin)
	glb := build_glb(skin_cubic_json(4), bin)
	defer delete(glb)

	_, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.MalformedGltf)
}

@(private = "file")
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

@(private = "file")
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

@(test)
test_gltf_morph_applies_node_weights :: proc(t: ^testing.T) {
	bin := morph_triangle_bin()
	defer delete(bin)
	glb := build_glb(morph_triangle_json("0.5", ""), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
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

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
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

	_, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.MalformedGltf)
}

@(private = "file")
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

@(private = "file")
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

@(test)
test_gltf_morph_weights_animate :: proc(t: ^testing.T) {
	bin := skin_morph_anim_bin()
	defer delete(bin)
	glb := build_glb(skin_morph_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect_value(t, sub.morph_count, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{6, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 5})

	gltf_apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{15, 0, 7.5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{8.5, 10, 7.5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 7.5})

	gltf_apply_animation(sub, 0)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{6, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 5})

	// t=2 wraps to t=0 (duration 2): static weights and rest translation.
	gltf_apply_animation(sub, 2)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{6, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 5})

	// t=1.5: translation x=17.5, weights 0.75 -> morph z += 3.75.
	gltf_apply_animation(sub, 1.5)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{17.5, 0, 8.75})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{9.75, 10, 8.75})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 8.75})
}

@(private = "file")
texcoord_triangle_bin :: proc(png: []byte) -> []byte {
	bin := make([]byte, 126 + len(png))
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_f32s(bin, 96, []f32{0.25, 0.75, 0.5, 0.5, 1, 0})
	put_u16s(bin, 120, []u16{0, 1, 2})
	copy(bin[126:], png)
	return bin
}

@(private = "file")
texcoord_triangle_json :: proc(bin_length: int, png_length: int, with_texcoord: bool) -> string {
	texcoord_part := `,"texCoord":1` if with_texcoord else ""
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,`,
			`"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2,"TEXCOORD_1":4},"indices":3,"material":0}]}],`,
			`"materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0`,
			texcoord_part,
			`}}}],`,
			`"textures":[{"source":0}],`,
			`"images":[{"bufferView":5,"mimeType":"image/png"}],`,
			`"buffers":[{"byteLength":`,
			fmt.tprintf("%d", bin_length),
			`}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":120,"byteLength":6},` +
			`{"buffer":0,"byteOffset":96,"byteLength":24},` +
			`{"buffer":0,"byteOffset":126,"byteLength":`,
			fmt.tprintf("%d", png_length),
			`}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"},` +
			`{"bufferView":4,"componentType":5126,"count":3,"type":"VEC2"}]}`,
		},
		context.temp_allocator,
	)
}

@(test)
test_gltf_texcoord1_and_selection :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := texcoord_triangle_bin(png)
	defer delete(bin)

	parse_tc :: proc(
		t: ^testing.T,
		bin: []byte,
		png: []byte,
		with_texcoord: bool,
	) -> (
		pbr.Material,
		[dynamic]vmath.Vec2f,
		Asset_Error,
	) {
		glb := build_glb(texcoord_triangle_json(len(bin), len(png), with_texcoord), bin)
		defer delete(glb)
		submeshes, err := parse_gltf_bytes(glb, ".")
		if err != .None {
			return {}, nil, err
		}
		defer gltf_submeshes_destroy(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		uv1s := make([dynamic]vmath.Vec2f, 0, context.allocator)
		append(&uv1s, ..submeshes[0].mesh.uv1s[:])
		return submeshes[0].material.factors, uv1s, .None
	}

	factors, uv1s, err := parse_tc(t, bin, png, true)
	defer delete(uv1s)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, factors.base_texcoord, 1)
	testing.expect_value(t, len(uv1s), 3)
	testing.expect_value(t, uv1s[1], vmath.Vec2f{0.5, 0.5})

	default_factors, default_uv1s, default_err := parse_tc(t, bin, png, false)
	defer delete(default_uv1s)
	testing.expect_value(t, default_err, Asset_Error.None)
	testing.expect_value(t, default_factors.base_texcoord, 0)
}

@(test)
test_gltf_uv_transform_parse_and_precedence :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}`,
		`"baseColorTexture":{"index":0,"texCoord":0,"extensions":{"KHR_texture_transform":{"offset":[0.25,0.5],"rotation":0.5,"scale":[2,3],"texCoord":1}}}`,
	)
	json_text = strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_texture_transform"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	factors := &submeshes[0].material.factors
	testing.expect_value(t, factors.base_texcoord, 1)
	testing.expect_value(
		t,
		factors.base_transform,
		pbr.Uv_Transform{offset = {0.25, 0.5}, rotation = 0.5, scale = {2, 3}},
	)
}

@(private = "file")
sparse_triangle_bin :: proc(sparse_index: u16) -> []byte {
	bin := make([]byte, 118)
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_u16s(bin, 96, []u16{sparse_index})
	put_f32s(bin, 100, []f32{5, 5, 5})
	put_u16s(bin, 112, []u16{0, 1, 2})
	return bin
}

@(private = "file")
sparse_triangle_json :: proc(omit_base_view: bool) -> string {
	base_view_part := `"bufferView":0,` if !omit_base_view else ""
	sparse_part := `,"sparse":{"count":1,"indices":{"bufferView":3,"componentType":5123},"values":{"bufferView":4}}`
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]}],`,
			`"buffers":[{"byteLength":118}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":96,"byteLength":2},` +
			`{"buffer":0,"byteOffset":100,"byteLength":12},` +
			`{"buffer":0,"byteOffset":112,"byteLength":6}],`,
			`"accessors":[` + `{`,
			base_view_part,
			`"componentType":5126,"count":3,"type":"VEC3"`,
			sparse_part,
			`},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":5,"componentType":5123,"count":3,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
}

@(private = "file")
parse_sparse_triangle :: proc(
	t: ^testing.T,
	sparse_index: u16,
	omit_base_view: bool,
) -> (
	mesh: Mesh,
	err: Asset_Error,
) {
	bin := sparse_triangle_bin(sparse_index)
	defer delete(bin)
	glb := build_glb(sparse_triangle_json(omit_base_view), bin)
	defer delete(glb)
	submeshes, parse_err := parse_gltf_bytes(glb, ".")
	if parse_err != .None {
		return {}, parse_err
	}
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	result := submeshes[0].mesh
	submeshes[0].mesh = {}
	return result, .None
}

@(test)
test_gltf_sparse_override_with_buffer :: proc(t: ^testing.T) {
	mesh, err := parse_sparse_triangle(t, 1, false)
	defer mesh_destroy(&mesh)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, mesh.positions[0], vmath.Vec3f{0, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{5, 5, 5})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3f{0, 0, 0})
}

@(test)
test_gltf_sparse_override_without_buffer :: proc(t: ^testing.T) {
	mesh, err := parse_sparse_triangle(t, 1, true)
	defer mesh_destroy(&mesh)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, mesh.positions[0], vmath.Vec3f{0, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{5, 5, 5})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3f{0, 0, 0})
}

@(test)
test_gltf_sparse_index_out_of_range :: proc(t: ^testing.T) {
	mesh, err := parse_sparse_triangle(t, 7, false)
	defer mesh_destroy(&mesh)
	testing.expect_value(t, err, Asset_Error.MalformedGltf)
}

@(private = "file")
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

@(private = "file")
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

@(test)
test_gltf_multi_animation_selection :: proc(t: ^testing.T) {
	bin := skin_multi_anim_bin()
	defer delete(bin)
	glb := build_glb(skin_multi_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect(t, sub.skin_rig != nil, "skin rig built")
	testing.expect_value(t, len(sub.skin_rig.anims), 2)

	gltf_apply_animation(sub, 1, 0)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{15, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{8.5, 10, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 21, 5})
	testing.expect_value(t, sub.skin_rig.eval_count, 1)

	gltf_apply_animation(sub, 1, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{6, 15, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 31, 5})
	testing.expect_value(t, sub.skin_rig.eval_count, 2)

	gltf_apply_animation(sub, 1, 1)
	testing.expect_value(t, sub.skin_rig.eval_count, 2)

	gltf_apply_animation(sub, 1, 5)
	testing.expect_value(t, sub.skin_rig.eval_count, 2)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{10, 0, 5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 31, 5})
}

@(private = "file")
strip_triangle_bin :: proc() -> []byte {
	bin := make([]byte, 136)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 1, 0})
	put_f32s(bin, 48, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 96, []f32{0, 0, 1, 0, 0, 1, 1, 1})
	put_u16s(bin, 128, []u16{0, 1, 2, 3})
	return bin
}

@(private = "file")
strip_triangle_json :: proc(mode: int) -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"mode":`,
			fmt.tprintf("%d", mode),
			`}]}],`,
			`"buffers":[{"byteLength":136}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":48},` +
			`{"buffer":0,"byteOffset":48,"byteLength":48},` +
			`{"buffer":0,"byteOffset":96,"byteLength":32},` +
			`{"buffer":0,"byteOffset":128,"byteLength":8}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":4,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":4,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":4,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
}

@(private = "file")
parse_strip_triangle :: proc(
	t: ^testing.T,
	mode: int,
) -> (
	indices: [dynamic]u32,
	err: Asset_Error,
) {
	bin := strip_triangle_bin()
	defer delete(bin)
	glb := build_glb(strip_triangle_json(mode), bin)
	defer delete(glb)
	submeshes, parse_err := parse_gltf_bytes(glb, ".")
	if parse_err != .None {
		return nil, parse_err
	}
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	result := make([dynamic]u32, 0, context.allocator)
	append(&result, ..submeshes[0].mesh.indices[:])
	return result, .None
}

@(test)
test_gltf_triangle_strip_decomposes :: proc(t: ^testing.T) {
	indices, err := parse_strip_triangle(t, 5)
	defer delete(indices)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect(t, slice.equal(indices[:], []u32{0, 1, 2, 2, 1, 3}), "strip decomposition")
}

@(test)
test_gltf_triangle_fan_decomposes :: proc(t: ^testing.T) {
	indices, err := parse_strip_triangle(t, 6)
	defer delete(indices)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect(t, slice.equal(indices[:], []u32{0, 1, 2, 0, 2, 3}), "fan decomposition")
}

@(test)
test_gltf_explicit_triangle_mode_accepted :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	parse_mode :: proc(
		t: ^testing.T,
		bin: []byte,
		png: []byte,
		mode_extra: string,
	) -> Asset_Error {
		glb := build_glb(triangle_json(len(bin), len(png), "", mode_extra), bin)
		defer delete(glb)
		submeshes, err := parse_gltf_bytes(glb, ".")
		if err != .None {
			return err
		}
		defer gltf_submeshes_destroy(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		testing.expect(
			t,
			slice.equal(submeshes[0].mesh.indices[:], []u32{0, 1, 2}),
			"mode 4 indices unchanged",
		)
		return .None
	}

	testing.expect_value(t, parse_mode(t, bin, png, `,"mode":4`), Asset_Error.None)
	testing.expect_value(t, parse_mode(t, bin, png, `,"mode":0`), Asset_Error.UnsupportedGltf)
	testing.expect_value(t, parse_mode(t, bin, png, `,"mode":3`), Asset_Error.UnsupportedGltf)
}

@(private = "file")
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

@(private = "file")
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

@(test)
test_gltf_unskinned_morph_weights_animate :: proc(t: ^testing.T) {
	bin := morph_unskinned_anim_bin()
	defer delete(bin)
	glb := build_glb(morph_unskinned_anim_json(), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect(t, sub.skin_rig != nil, "animation-only rig built")
	testing.expect_value(t, len(sub.skin_rig.joint_nodes), 0)
	testing.expect_value(t, sub.morph_count, 1)
	for position in sub.mesh.positions {
		testing.expect_value(t, position.z, f32(0))
	}

	gltf_apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.positions[0], vmath.Vec3f{0, 0, 2.5})
	testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3f{1, 0, 2.5})
	testing.expect_value(t, sub.mesh.positions[2], vmath.Vec3f{0, 1, 2.5})

	gltf_apply_animation(sub, 0)
	for position in sub.mesh.positions {
		testing.expect_value(t, position.z, f32(0))
	}
}

@(private = "file")
int32_triangle_bin :: proc() -> []byte {
	bin := make([]byte, 102)
	values := [9]i32{-2147483648, 0, 0, 2147483647, 0, 0, 0, 2147483647, 0}
	for i in 0 ..< 9 {
		u := u32(values[i])
		bin[i * 4] = u8(u)
		bin[i * 4 + 1] = u8(u >> 8)
		bin[i * 4 + 2] = u8(u >> 16)
		bin[i * 4 + 3] = u8(u >> 24)
	}
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_u16s(bin, 96, []u16{0, 1, 2})
	return bin
}

@(private = "file")
int32_triangle_json :: proc(normalized: bool) -> string {
	normalized_part := `,"normalized":true` if normalized else ""
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]}],`,
			`"buffers":[{"byteLength":102}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":36},` +
			`{"buffer":0,"byteOffset":36,"byteLength":36},` +
			`{"buffer":0,"byteOffset":72,"byteLength":24},` +
			`{"buffer":0,"byteOffset":96,"byteLength":6}],`,
			`"accessors":[` + `{"bufferView":0,"componentType":5124,"count":3,"type":"VEC3"`,
			normalized_part,
			`},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
}

@(test)
test_gltf_int32_normalized_positions :: proc(t: ^testing.T) {
	bin := int32_triangle_bin()
	defer delete(bin)
	glb := build_glb(int32_triangle_json(true), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3f{-1, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{1, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3f{0, 1, 0})
}

@(private = "file")
quantized_triangle_bin :: proc() -> []byte {
	bin := make([]byte, 70)
	put_u16s(bin, 0, []u16{transmute(u16)i16(-100), 0, 0, 100, 0, 0, 0, 100, 0})
	put_f32s(bin, 20, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	bin[56] = 0
	bin[57] = 0
	bin[58] = 255
	bin[59] = 0
	bin[60] = 0
	bin[61] = 255
	put_u16s(bin, 64, []u16{0, 1, 2})
	return bin
}

@(private = "file")
quantized_triangle_json :: proc() -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"extensionsRequired":["KHR_mesh_quantization"],"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]}],`,
			`"buffers":[{"byteLength":70}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":18},` +
			`{"buffer":0,"byteOffset":20,"byteLength":36},` +
			`{"buffer":0,"byteOffset":56,"byteLength":6},` +
			`{"buffer":0,"byteOffset":64,"byteLength":6}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5122,"count":3,"type":"VEC3"},` +
			`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":2,"componentType":5121,"count":3,"type":"VEC2"},` +
			`{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
}

@(test)
test_gltf_quantized_attributes_raw :: proc(t: ^testing.T) {
	bin := quantized_triangle_bin()
	defer delete(bin)
	glb := build_glb(quantized_triangle_json(), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3f{-100, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{100, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3f{0, 100, 0})
	testing.expect_value(t, mesh.uvs[1], vmath.Vec2f{255, 0})
	testing.expect_value(t, mesh.uvs[2], vmath.Vec2f{0, 255})

	int_normals := strings_replace(
		quantized_triangle_json(),
		`{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"}`,
		`{"bufferView":1,"componentType":5120,"count":3,"type":"VEC3"}`,
	)
	int_normals = strings_replace(
		int_normals,
		`"byteLength":36},{"buffer":0,"byteOffset":56`,
		`"byteLength":9},{"buffer":0,"byteOffset":56`,
	)
	bad_glb := build_glb(int_normals, bin)
	defer delete(bad_glb)
	_, bad_err := parse_gltf_bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, Asset_Error.UnsupportedGltf)
}

@(test)
test_gltf_sparse_normalized_values :: proc(t: ^testing.T) {
	bin := make([]byte, 98)
	defer delete(bin)
	put_u16s(bin, 0, []u16{0, 0, 0, 32767, 0, 0, 0, 32767, 0})
	put_u16s(bin, 20, []u16{1})
	neg := transmute(u16)i16(-32767)
	put_u16s(bin, 24, []u16{neg, neg, neg})
	put_f32s(bin, 32, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 68, []f32{0, 0, 1, 0, 0, 1})
	put_u16s(bin, 92, []u16{0, 1, 2})

	json_text := strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]}],`,
			`"buffers":[{"byteLength":98}],`,
			`"bufferViews":[` +
			`{"buffer":0,"byteOffset":0,"byteLength":18},` +
			`{"buffer":0,"byteOffset":20,"byteLength":2},` +
			`{"buffer":0,"byteOffset":24,"byteLength":6},` +
			`{"buffer":0,"byteOffset":32,"byteLength":36},` +
			`{"buffer":0,"byteOffset":68,"byteLength":24},` +
			`{"buffer":0,"byteOffset":92,"byteLength":6}],`,
			`"accessors":[` +
			`{"bufferView":0,"componentType":5122,"normalized":true,"count":3,"type":"VEC3","sparse":{"count":1,"indices":{"bufferView":1,"componentType":5123},"values":{"bufferView":2}}},` +
			`{"bufferView":3,"componentType":5126,"count":3,"type":"VEC3"},` +
			`{"bufferView":4,"componentType":5126,"count":3,"type":"VEC2"},` +
			`{"bufferView":5,"componentType":5123,"count":3,"type":"SCALAR"}]}`,
		},
		context.temp_allocator,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3f{0, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3f{-1, -1, -1})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3f{0, 1, 0})
}

@(test)
test_gltf_int32_unnormalized_rejected :: proc(t: ^testing.T) {
	bin := int32_triangle_bin()
	defer delete(bin)
	glb := build_glb(int32_triangle_json(false), bin)
	defer delete(glb)

	_, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.UnsupportedGltf)
}

@(test)
test_gltf_image_pixels_rgba16 :: proc(t: ^testing.T) {
	// u16 LE samples: R=0xFF00 G=0x8000 B=0x1234 A=0xFFFF -> hi bytes FF 80 12 FF.
	pixels := []byte{0x00, 0xFF, 0x00, 0x80, 0x34, 0x12, 0xFF, 0xFF}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 4, 16)
	defer delete(result)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF8012))
}

@(test)
test_gltf_image_pixels_rgb8 :: proc(t: ^testing.T) {
	pixels := []byte{255, 128, 0}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 3, 8)
	defer delete(result)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF8000))
}

@(test)
test_gltf_image_pixels_rgb16 :: proc(t: ^testing.T) {
	// u16 LE samples: R=0xFFFF G=0x0000 B=0x8000 -> FF 00 80, alpha inserted.
	pixels := []byte{0xFF, 0xFF, 0x00, 0x00, 0x00, 0x80}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 3, 16)
	defer delete(result)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF0080))
}

@(test)
test_gltf_image_pixels_gray8 :: proc(t: ^testing.T) {
	pixels := []byte{128}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 1, 8)
	defer delete(result)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFF808080))
}

@(test)
test_gltf_image_pixels_gray16 :: proc(t: ^testing.T) {
	pixels := []byte{0x00, 0x80}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 1, 16)
	defer delete(result)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFF808080))
}

@(test)
test_gltf_image_pixels_gray_alpha8 :: proc(t: ^testing.T) {
	pixels := []byte{200, 128}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 2, 8)
	defer delete(result)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, result[0], u32(0x80C8C8C8))
}

@(test)
test_gltf_image_pixels_bad_format_rejected :: proc(t: ^testing.T) {
	pixels := []byte{1, 2, 3, 4, 5}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 5, 8)
	defer delete(result)
	testing.expect_value(t, err, Asset_Error.UnsupportedGltf)
	testing.expect(t, result == nil, "bad format rejected with nil result")
}

@(private = "file")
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

@(private = "file")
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

@(test)
test_gltf_morph_uv_color_animate :: proc(t: ^testing.T) {
	bin := morph_uv_color_bin()
	defer delete(bin)
	glb := build_glb(morph_uv_color_json(), bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	sub := &submeshes[0]
	testing.expect_value(t, sub.mesh.uvs[0], vmath.Vec2f{0, 0})
	testing.expect_value(t, sub.mesh.colors[0], vmath.Vec4f{0.5, 0.5, 0.5, 1})
	for position in sub.mesh.positions {
		testing.expect_value(t, position.z, f32(0))
	}

	gltf_apply_animation(sub, 1)
	testing.expect_value(t, sub.mesh.uvs[0], vmath.Vec2f{0.25, 0})
	testing.expect_value(t, sub.mesh.colors[0], vmath.Vec4f{0.75, 0.5, 0.5, 1})
	for position in sub.mesh.positions {
		testing.expect_value(t, position.z, f32(2.5))
	}

	gltf_apply_animation(sub, 0)
	testing.expect_value(t, sub.mesh.uvs[0], vmath.Vec2f{0, 0})
	testing.expect_value(t, sub.mesh.colors[0], vmath.Vec4f{0.5, 0.5, 0.5, 1})
}

@(private = "file")
authored_camera_bin :: proc() -> []byte {
	bin := make([]byte, 102)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_u16s(bin, 96, []u16{0, 1, 2})
	return bin
}

@(private = "file")
authored_camera_json :: proc(orthographic: bool) -> string {
	cam := `{"type":"orthographic","orthographic":{"xmag":1,"ymag":1,"znear":0.1,"zfar":50}}`
	if !orthographic {
		cam = `{"type":"perspective","perspective":{"yfov":0.5,"znear":0.1,"zfar":50}}`
	}
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0,1]}],`,
			`"nodes":[{"mesh":0},{"camera":0,"translation":[0,0,5]}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]}],`,
			`"cameras":[`,
			cam,
			`],`,
			`"buffers":[{"byteLength":102}],`,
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
}

@(private = "file")
punctual_lights_json :: proc() -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0,1,2,3]}],`,
			`"nodes":[{"mesh":0},{"extensions":{"KHR_lights_punctual":{"light":0}},"translation":[1,2,3]},{"extensions":{"KHR_lights_punctual":{"light":1}},"translation":[0,5,0]},{"extensions":{"KHR_lights_punctual":{"light":2}}}],`,
			`"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3}]}],`,
			`"extensions":{"KHR_lights_punctual":{"lights":[{"type":"directional","color":[1,0.5,0.25],"intensity":2},{"type":"point","color":[0,1,0],"intensity":3,"range":7},{"type":"spot","intensity":4,"spot":{"innerConeAngle":0.25,"outerConeAngle":1.0}}]}},`,
			`"extensionsRequired":["KHR_lights_punctual"],`,
			`"buffers":[{"byteLength":102}],`,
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
}

@(test)
test_gltf_punctual_lights :: proc(t: ^testing.T) {
	bin := authored_camera_bin()
	defer delete(bin)
	glb := build_glb(punctual_lights_json(), bin)
	defer delete(glb)

	lights: [dynamic]Gltf_Light
	defer delete(lights)
	submeshes, err := parse_gltf_bytes(glb, ".", lights = &lights)
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(lights), 3)
	testing.expect_value(t, lights[0].kind, Gltf_Light_Kind.Directional)
	testing.expect_value(t, lights[0].color, vmath.Vec3f{1, 0.5, 0.25})
	testing.expect_value(t, lights[0].intensity, f32(2))
	testing.expect_value(t, lights[0].direction, vmath.Vec3f{0, 0, -1})
	testing.expect_value(t, lights[0].position, vmath.Vec3f{1, 2, 3})
	testing.expect_value(t, lights[1].kind, Gltf_Light_Kind.Point)
	testing.expect_value(t, lights[1].position, vmath.Vec3f{0, 5, 0})
	testing.expect_value(t, lights[1].range, f32(7))
	testing.expect_value(t, lights[2].kind, Gltf_Light_Kind.Spot)
	testing.expect_value(t, lights[2].inner_cone, f32(0.25))
	testing.expect_value(t, lights[2].outer_cone, f32(1.0))

	bad_type := strings_replace(punctual_lights_json(), `"type":"directional"`, `"type":"laser"`)
	bad_type_glb := build_glb(bad_type, bin)
	defer delete(bad_type_glb)
	_, type_err := parse_gltf_bytes(bad_type_glb, ".", lights = &lights)
	testing.expect_value(t, type_err, Asset_Error.MalformedGltf)

	bad_index := strings_replace(punctual_lights_json(), `"light":0`, `"light":9`)
	bad_index_glb := build_glb(bad_index, bin)
	defer delete(bad_index_glb)
	_, index_err := parse_gltf_bytes(bad_index_glb, ".", lights = &lights)
	testing.expect_value(t, index_err, Asset_Error.MalformedGltf)

	bad_intensity := strings_replace(punctual_lights_json(), `"intensity":2`, `"intensity":-1`)
	bad_intensity_glb := build_glb(bad_intensity, bin)
	defer delete(bad_intensity_glb)
	_, intensity_err := parse_gltf_bytes(bad_intensity_glb, ".", lights = &lights)
	testing.expect_value(t, intensity_err, Asset_Error.MalformedGltf)
}

@(private = "file")
variants_json :: proc() -> string {
	return strings.concatenate(
		[]string {
			`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],`,
			`"nodes":[{"mesh":0}],`,
			`"meshes":[{"primitives":[` +
			`{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0,"extensions":{"KHR_materials_variants":{"mappings":[{"material":1,"variant":0},{"material":2,"variant":1}]}}},` +
			`{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]}` +
			`],`,
			`"materials":[{},{"pbrMetallicRoughness":{"baseColorFactor":[1,0,0,1]}},{"pbrMetallicRoughness":{"baseColorFactor":[0,1,0,1]}}],`,
			`"extensions":{"KHR_materials_variants":{"variants":[{"name":"A"},{"name":"B"}]}},`,
			`"extensionsRequired":["KHR_materials_variants"],`,
			`"buffers":[{"byteLength":102}],`,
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
}

@(test)
test_gltf_material_variants :: proc(t: ^testing.T) {
	bin := authored_camera_bin()
	defer delete(bin)
	glb := build_glb(variants_json(), bin)
	defer delete(glb)

	names: [dynamic]string
	defer {
		for name in names {
			delete(name)
		}
		delete(names)
	}
	submeshes, err := parse_gltf_bytes(glb, ".", variant_names = &names)
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 2)
	testing.expect_value(t, len(names), 2)
	testing.expect_value(t, names[0], "A")
	testing.expect_value(t, names[1], "B")

	mapped_index := -1
	plain_index := -1
	for i in 0 ..< len(submeshes) {
		if len(submeshes[i].variant_present) == 2 && submeshes[i].variant_present[0] {
			mapped_index = i
		} else {
			plain_index = i
		}
	}
	testing.expect(t, mapped_index >= 0 && plain_index >= 0, "both primitives bucketed")

	mapped := &submeshes[mapped_index]
	default_material, default_ok := gltf_submesh_variant_material(mapped, -1)
	testing.expect(
		t,
		default_ok && default_material == &mapped.material,
		"default variant material",
	)
	variant_a, a_ok := gltf_submesh_variant_material(mapped, 0)
	testing.expect(t, a_ok, "variant A present")
	testing.expect_value(t, variant_a.factors.base_color, vmath.Vec3f{1, 0, 0})
	variant_b, b_ok := gltf_submesh_variant_material(mapped, 1)
	testing.expect(t, b_ok, "variant B present")
	testing.expect_value(t, variant_b.factors.base_color, vmath.Vec3f{0, 1, 0})

	plain := &submeshes[plain_index]
	_, plain_ok := gltf_submesh_variant_material(plain, 0)
	testing.expect(t, !plain_ok, "unmapped primitive skipped for variant")

	duplicate := strings_replace(
		variants_json(),
		`{"material":2,"variant":1}`,
		`{"material":2,"variant":0}`,
	)
	dup_glb := build_glb(duplicate, bin)
	defer delete(dup_glb)
	_, dup_err := parse_gltf_bytes(dup_glb, ".")
	testing.expect_value(t, dup_err, Asset_Error.MalformedGltf)
}

@(test)
test_gltf_authored_camera_extracted :: proc(t: ^testing.T) {
	bin := authored_camera_bin()
	defer delete(bin)
	glb := build_glb(authored_camera_json(false), bin)
	defer delete(glb)

	cam: Gltf_Authored_Camera
	submeshes, err := parse_gltf_bytes(glb, ".", authored_camera = &cam)
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, cam.position, vmath.Vec3f{0, 0, 5})
	testing.expect_value(t, cam.forward, vmath.Vec3f{0, 0, -1})
	testing.expect_value(t, cam.fov_y, f32(0.5))
	testing.expect_value(t, cam.near, f32(0.1))
	testing.expect_value(t, cam.far, f32(50))
}

@(test)
test_gltf_authored_camera_orthographic_skipped :: proc(t: ^testing.T) {
	bin := authored_camera_bin()
	defer delete(bin)
	glb := build_glb(authored_camera_json(true), bin)
	defer delete(glb)

	cam: Gltf_Authored_Camera
	submeshes, err := parse_gltf_bytes(glb, ".", authored_camera = &cam)
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, cam.fov_y, f32(0))
	testing.expect_value(t, cam.position, vmath.Vec3f{0, 0, 0})
}

@(test)
test_gltf_joints_without_weights_rejected :: proc(t: ^testing.T) {
	bin := skin_triangle_bin()
	defer delete(bin)
	glb := build_glb(skin_triangle_json(false), bin)
	defer delete(glb)

	_, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.MalformedGltf)
}

@(test)
test_gltf_double_sided :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	parse_ds :: proc(
		t: ^testing.T,
		bin: []byte,
		png: []byte,
		extra: string,
	) -> (
		bool,
		Asset_Error,
	) {
		extra_part := strings.concatenate([]string{",", extra}, context.temp_allocator)
		if extra == "" {
			extra_part = ""
		}
		json_text := strings_replace(
			triangle_json(len(bin), len(png), "", ""),
			`"baseColorTexture":{"index":0}}}]`,
			strings.concatenate(
				[]string{`"baseColorTexture":{"index":0}}`, extra_part, `}]`},
				context.temp_allocator,
			),
		)
		glb := build_glb(json_text, bin)
		defer delete(glb)
		submeshes, err := parse_gltf_bytes(glb, ".")
		if err != .None {
			return false, err
		}
		defer gltf_submeshes_destroy(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		return submeshes[0].material.factors.double_sided, .None
	}

	ds_true, err_true := parse_ds(t, bin, png, `"doubleSided":true`)
	testing.expect_value(t, err_true, Asset_Error.None)
	testing.expect(t, ds_true, "doubleSided true parsed")

	ds_default, err_default := parse_ds(t, bin, png, "")
	testing.expect_value(t, err_default, Asset_Error.None)
	testing.expect(t, !ds_default, "doubleSided defaults false")

	_, err_bad := parse_ds(t, bin, png, `"doubleSided":5`)
	testing.expect_value(t, err_bad, Asset_Error.MalformedGltf)
}

@(test)
test_gltf_alpha_cutoff :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	parse_alpha :: proc(
		t: ^testing.T,
		bin: []byte,
		png: []byte,
		extra: string,
		factor_alpha: bool,
	) -> (
		pbr.Material,
		Asset_Error,
	) {
		extra_part := strings.concatenate([]string{",", extra}, context.temp_allocator)
		if extra == "" {
			extra_part = ""
		}
		json_text := strings_replace(
			triangle_json(len(bin), len(png), "", ""),
			`"baseColorTexture":{"index":0}}}]`,
			strings.concatenate(
				[]string{`"baseColorTexture":{"index":0}}`, extra_part, `}]`},
				context.temp_allocator,
			),
		)
		if factor_alpha {
			json_text = strings_replace(
				json_text,
				`"baseColorFactor":[1,0.5,0.25,1]`,
				`"baseColorFactor":[1,0.5,0.25,0.75]`,
			)
		}
		glb := build_glb(json_text, bin)
		defer delete(glb)
		submeshes, err := parse_gltf_bytes(glb, ".")
		if err != .None {
			return {}, err
		}
		defer gltf_submeshes_destroy(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		return submeshes[0].material.factors, .None
	}

	mask_factors, mask_err := parse_alpha(
		t,
		bin,
		png,
		`"alphaMode":"MASK","alphaCutoff":0.25`,
		true,
	)
	testing.expect_value(t, mask_err, Asset_Error.None)
	testing.expect_value(t, mask_factors.alpha_mode, pbr.Alpha_Mode.Mask)
	testing.expect_value(t, mask_factors.alpha_cutoff, f32(0.25))
	testing.expect_value(t, mask_factors.alpha, f32(0.75))

	blend_factors, blend_err := parse_alpha(t, bin, png, `"alphaMode":"BLEND"`, false)
	testing.expect_value(t, blend_err, Asset_Error.None)
	testing.expect_value(t, blend_factors.alpha_mode, pbr.Alpha_Mode.Blend)

	_, water_err := parse_alpha(t, bin, png, `"alphaMode":"WATER"`, false)
	testing.expect_value(t, water_err, Asset_Error.MalformedGltf)

	default_factors, default_err := parse_alpha(t, bin, png, "", false)
	testing.expect_value(t, default_err, Asset_Error.None)
	testing.expect_value(t, default_factors.alpha_mode, pbr.Alpha_Mode.Opaque)
	testing.expect_value(t, default_factors.alpha, f32(1))
}

@(test)
test_gltf_clearcoat_extension :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"extensions":{"KHR_materials_clearcoat":{"clearcoatFactor":0.75,"clearcoatRoughnessFactor":0.25,"clearcoatTexture":{"index":0},"clearcoatRoughnessTexture":{"index":0}}}}]`,
	)
	json_text = strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_clearcoat"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.clearcoat, f32(0.75))
	testing.expect_value(t, material.factors.clearcoat_roughness, f32(0.25))
	testing.expect(t, material.has_clearcoat_texture, "clearcoat texture loaded")
	testing.expect(
		t,
		material.has_clearcoat_roughness_texture,
		"clearcoat roughness texture loaded",
	)
	testing.expect_value(t, material.clearcoat_texture.levels[0].width, 1)
	testing.expect_value(t, material.clearcoat_roughness_texture.levels[0].height, 1)
}

@(test)
test_gltf_specular_extension :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"extensions":{"KHR_materials_specular":{"specularFactor":0.5,"specularColorFactor":[0.25,0.5,0.75],"specularTexture":{"index":0},"specularColorTexture":{"index":0}}}}]`,
	)
	json_text = strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_specular"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.specular_factor, f32(0.5))
	testing.expect_value(t, material.factors.specular_color_factor, vmath.Vec3f{0.25, 0.5, 0.75})
	testing.expect(t, material.has_specular_texture, "specular texture loaded")
	testing.expect(t, material.has_specular_color_texture, "specular color texture loaded")
	testing.expect_value(t, material.specular_texture.levels[0].width, 1)
	testing.expect_value(t, material.specular_color_texture.levels[0].height, 1)
}

@(test)
test_gltf_sheen_extension :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"extensions":{"KHR_materials_sheen":{"sheenColorFactor":[0.75,0.5,0.25],"sheenRoughnessFactor":0.5,"sheenColorTexture":{"index":0},"sheenRoughnessTexture":{"index":0}}}}]`,
	)
	json_text = strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_sheen"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.sheen_color_factor, vmath.Vec3f{0.75, 0.5, 0.25})
	testing.expect_value(t, material.factors.sheen_roughness_factor, f32(0.5))
	testing.expect(t, material.has_sheen_color_texture, "sheen color texture loaded")
	testing.expect(t, material.has_sheen_roughness_texture, "sheen roughness texture loaded")
	testing.expect_value(t, material.sheen_color_texture.levels[0].width, 1)
	testing.expect_value(t, material.sheen_roughness_texture.levels[0].height, 1)
}

@(test)
test_gltf_ior_and_emissive_strength :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"emissiveFactor":[0.5,0.25,1],"extensions":{"KHR_materials_ior":{"ior":2},"KHR_materials_emissive_strength":{"emissiveStrength":4}}}]`,
	)
	required := strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_ior","KHR_materials_emissive_strength"]`,
	)
	glb := build_glb(required, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.ior, f32(2))
	testing.expect_value(t, material.factors.emissive, vmath.Vec3f{2, 1, 4})

	bad_json := strings_replace(json_text, `"ior":2`, `"ior":0.5`)
	bad_glb := build_glb(bad_json, bin)
	defer delete(bad_glb)
	_, bad_err := parse_gltf_bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, Asset_Error.MalformedGltf)
}

@(test)
test_gltf_sampler_wrap_modes :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	base_json := triangle_json(len(bin), len(png), "", "")
	plain := strings_replace(
		base_json,
		`"textures":[{"source":0}],`,
		`"textures":[{"source":0,"sampler":0}],"samplers":[{"wrapS":33071,"wrapT":33648}],`,
	)
	glb := build_glb(plain, bin)
	defer delete(glb)
	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	testing.expect_value(
		t,
		submeshes[0].material.base_color_texture.wrap_s,
		memory.Texture_Wrap.Clamp_To_Edge,
	)
	testing.expect_value(
		t,
		submeshes[0].material.base_color_texture.wrap_t,
		memory.Texture_Wrap.Mirrored_Repeat,
	)

	bad_mode := strings_replace(plain, `"wrapS":33071`, `"wrapS":9999`)
	bad_glb := build_glb(bad_mode, bin)
	defer delete(bad_glb)
	_, bad_err := parse_gltf_bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, Asset_Error.MalformedGltf)

	missing := strings_replace(plain, `"sampler":0`, `"sampler":5`)
	missing_glb := build_glb(missing, bin)
	defer delete(missing_glb)
	_, missing_err := parse_gltf_bytes(missing_glb, ".")
	testing.expect_value(t, missing_err, Asset_Error.MalformedGltf)

	default_glb := build_glb(base_json, bin)
	defer delete(default_glb)
	default_subs, default_err := parse_gltf_bytes(default_glb, ".")
	testing.expect_value(t, default_err, Asset_Error.None)
	defer gltf_submeshes_destroy(&default_subs)
	testing.expect_value(
		t,
		default_subs[0].material.base_color_texture.wrap_s,
		memory.Texture_Wrap.Repeat,
	)
	testing.expect_value(
		t,
		default_subs[0].material.base_color_texture.wrap_t,
		memory.Texture_Wrap.Repeat,
	)
}

@(test)
test_gltf_sampler_anisotropy :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	base_json := triangle_json(len(bin), len(png), "", "")
	plain := strings_replace(
		base_json,
		`"textures":[{"source":0}],`,
		`"textures":[{"source":0,"sampler":0}],"samplers":[{"anisotropy":8}],`,
	)
	glb := build_glb(plain, bin)
	defer delete(glb)
	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, submeshes[0].material.base_color_texture.anisotropy, f32(8))

	clamped := strings_replace(plain, `"anisotropy":8`, `"anisotropy":99`)
	clamped_glb := build_glb(clamped, bin)
	defer delete(clamped_glb)
	clamped_subs, clamped_err := parse_gltf_bytes(clamped_glb, ".")
	testing.expect_value(t, clamped_err, Asset_Error.None)
	defer gltf_submeshes_destroy(&clamped_subs)
	testing.expect_value(t, clamped_subs[0].material.base_color_texture.anisotropy, f32(16))

	default_glb := build_glb(base_json, bin)
	defer delete(default_glb)
	default_subs, default_err := parse_gltf_bytes(default_glb, ".")
	testing.expect_value(t, default_err, Asset_Error.None)
	defer gltf_submeshes_destroy(&default_subs)
	testing.expect_value(t, default_subs[0].material.base_color_texture.anisotropy, f32(1))
}

@(test)
test_gltf_sampler_filter_modes :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	base_json := triangle_json(len(bin), len(png), "", "")
	plain := strings_replace(
		base_json,
		`"textures":[{"source":0}],`,
		`"textures":[{"source":0,"sampler":0}],"samplers":[{"magFilter":9728,"minFilter":9984}],`,
	)
	glb := build_glb(plain, bin)
	defer delete(glb)
	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	testing.expect_value(
		t,
		submeshes[0].material.base_color_texture.mag_filter,
		memory.Texture_Filter.Nearest,
	)
	testing.expect_value(
		t,
		submeshes[0].material.base_color_texture.min_filter,
		memory.Texture_Min_Filter.Nearest_Mipmap_Nearest,
	)

	bad_mag := strings_replace(plain, `"magFilter":9728`, `"magFilter":9999`)
	bad_glb := build_glb(bad_mag, bin)
	defer delete(bad_glb)
	_, bad_err := parse_gltf_bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, Asset_Error.MalformedGltf)

	default_glb := build_glb(base_json, bin)
	defer delete(default_glb)
	default_subs, default_err := parse_gltf_bytes(default_glb, ".")
	testing.expect_value(t, default_err, Asset_Error.None)
	defer gltf_submeshes_destroy(&default_subs)
	testing.expect_value(
		t,
		default_subs[0].material.base_color_texture.mag_filter,
		memory.Texture_Filter.Linear,
	)
	testing.expect_value(
		t,
		default_subs[0].material.base_color_texture.min_filter,
		memory.Texture_Min_Filter.Linear_Mipmap_Linear,
	)
}

@(test)
test_gltf_unlit_extension :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"extensions":{"KHR_materials_unlit":{}}}]`,
	)
	json_text = strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_unlit"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	testing.expect(t, submeshes[0].material.factors.unlit, "unlit flag set")
}

@(test)
test_gltf_transmission_extension :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"extensions":{"KHR_materials_transmission":{"transmissionFactor":0.8,"transmissionTexture":{"index":0}},"KHR_materials_volume":{"attenuationColor":[0.5,0.25,0.125],"attenuationDistance":0.5}}}]`,
	)
	json_text = strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_transmission","KHR_materials_volume"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.transmission, f32(0.8))
	testing.expect(t, material.has_transmission_texture, "transmission texture loaded")
	testing.expect_value(t, material.factors.attenuation_color, vmath.Vec3f{0.5, 0.25, 0.125})
	testing.expect_value(t, material.factors.attenuation_distance, f32(0.5))

	bad_dist := strings_replace(json_text, `"attenuationDistance":0.5`, `"attenuationDistance":0`)
	bad_glb := build_glb(bad_dist, bin)
	defer delete(bad_glb)
	_, bad_err := parse_gltf_bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, Asset_Error.MalformedGltf)
}

@(test)
test_gltf_iridescence_extension :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"extensions":{"KHR_materials_iridescence":{"iridescenceFactor":0.75,"iridescenceIor":1.6,"iridescenceThicknessMinimum":200,"iridescenceThicknessMaximum":600,"iridescenceTexture":{"index":0},"iridescenceThicknessTexture":{"index":0}}}}]`,
	)
	json_text = strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_iridescence"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.iridescence, f32(0.75))
	testing.expect_value(t, material.factors.iridescence_ior, f32(1.6))
	testing.expect_value(t, material.factors.iridescence_thickness_minimum, f32(200))
	testing.expect_value(t, material.factors.iridescence_thickness_maximum, f32(600))
	testing.expect(t, material.has_iridescence_texture, "iridescence texture loaded")
	testing.expect(
		t,
		material.has_iridescence_thickness_texture,
		"iridescence thickness texture loaded",
	)

	bad_ior := strings_replace(json_text, `"iridescenceIor":1.6`, `"iridescenceIor":0.5`)
	bad_glb := build_glb(bad_ior, bin)
	defer delete(bad_glb)
	_, bad_err := parse_gltf_bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, Asset_Error.MalformedGltf)
}

@(test)
test_gltf_anisotropy_extension :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)

	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"extensions":{"KHR_materials_anisotropy":{"anisotropyStrength":0.5,"anisotropyRotation":1.25,"anisotropyTexture":{"index":0}}}}]`,
	)
	json_text = strings_replace(
		json_text,
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_anisotropy"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.None)
	defer gltf_submeshes_destroy(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.anisotropy, f32(0.5))
	testing.expect_value(t, material.factors.anisotropy_rotation, f32(1.25))
	testing.expect(t, material.has_anisotropy_texture, "anisotropy texture loaded")
	testing.expect_value(t, material.anisotropy_texture.levels[0].width, 1)
}

@(test)
test_gltf_other_required_extension_rejected :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"asset":{"version":"2.0"}`,
		`"asset":{"version":"2.0"},"extensionsRequired":["KHR_draco_mesh_compression"]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	_, err := parse_gltf_bytes(glb, ".")
	testing.expect_value(t, err, Asset_Error.UnsupportedGltf)
}
