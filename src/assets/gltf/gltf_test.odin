package gltf

import base64 "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "src:assets"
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

@(private)
put_f32s :: proc(dst: []byte, offset: int, values: []f32) {
	mem.copy(&dst[offset], raw_data(values), len(values) * size_of(f32))
}

@(private)
put_u16s :: proc(dst: []byte, offset: int, values: []u16) {
	mem.copy(&dst[offset], raw_data(values), len(values) * size_of(u16))
}

@(private)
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
@(private)
triangle_bin :: proc(png: []byte) -> []byte {
	bin := make([]byte, 102 + len(png))
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_u16s(bin, 96, []u16{0, 1, 2})
	copy(bin[102:], png)
	return bin
}

@(private)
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

@(private)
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

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	material := &submeshes[0].material

	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect_value(t, len(mesh.indices), 3)
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{1, 0, 0})
	testing.expect_value(t, mesh.normals[0], vmath.Vec3{0, 0, 1})
	testing.expect_value(t, mesh.uvs[2], vmath.Vec2{0, 1})
	testing.expect_value(t, mesh.indices[2], u32(2))
	testing.expect_value(t, material.factors.base_color, vmath.Vec3{1, 0.5, 0.25})
	testing.expect_value(t, material.factors.metallic, f32(0.25))
	testing.expect_value(t, material.factors.perceptual_roughness, f32(0.5))
	testing.expect(t, material.has_base_color_texture, "base texture loaded")
	testing.expect_value(t, material.base_color_texture.levels[0].width, 1)
	testing.expect_value(t, material.base_color_texture.levels[0].height, 1)
	testing.expect_value(t, len(mesh.tangents), 3)
	for tangent in mesh.tangents {
		testing.expect_value(t, tangent, vmath.Vec4{1, 0, 0, 1})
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

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3{10, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{12, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{10, 2, 0})
	testing.expect_value(t, mesh.normals[0], vmath.Vec3{0, 0, 1})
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

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect(
		t,
		abs(mesh.positions[1].x) < 1e-5 && abs(mesh.positions[1].y - 1) < 1e-5,
		"+X rotates to +Y under 90 degree Z quaternion",
	)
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

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	for normal in mesh.normals {
		testing.expect_value(t, normal, vmath.Vec3{0, 0, 1})
	}
}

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

@(private)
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

@(private)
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

@(private)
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


@(test)
test_gltf_cubicspline_output_count_mismatch :: proc(t: ^testing.T) {
	bin := skin_cubic_bin()
	defer delete(bin)
	glb := build_glb(skin_cubic_json(4), bin)
	defer delete(glb)

	_, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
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

@(private)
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

@(private)
parse_sparse_triangle :: proc(
	t: ^testing.T,
	sparse_index: u16,
	omit_base_view: bool,
) -> (
	mesh: assets.Mesh,
	err: assets.Asset_Error,
) {
	bin := sparse_triangle_bin(sparse_index)
	defer delete(bin)
	glb := build_glb(sparse_triangle_json(omit_base_view), bin)
	defer delete(glb)
	submeshes, parse_err := parse_bytes(glb, ".")
	if parse_err != .None {
		return {}, parse_err
	}
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	result := submeshes[0].mesh
	submeshes[0].mesh = {}
	return result, .None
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

@(private)
parse_strip_triangle :: proc(
	t: ^testing.T,
	mode: int,
) -> (
	indices: [dynamic]u32,
	err: assets.Asset_Error,
) {
	bin := strip_triangle_bin()
	defer delete(bin)
	glb := build_glb(strip_triangle_json(mode), bin)
	defer delete(glb)
	submeshes, parse_err := parse_bytes(glb, ".")
	if parse_err != .None {
		return nil, parse_err
	}
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	result := make([dynamic]u32, 0, context.allocator)
	append(&result, ..submeshes[0].mesh.indices[:])
	return result, .None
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

@(private)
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


@(private)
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

@(private)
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


@(private)
authored_camera_bin :: proc() -> []byte {
	bin := make([]byte, 102)
	put_f32s(bin, 0, []f32{0, 0, 0, 1, 0, 0, 0, 1, 0})
	put_f32s(bin, 36, []f32{0, 0, 1, 0, 0, 1, 0, 0, 1})
	put_f32s(bin, 72, []f32{0, 0, 1, 0, 0, 1})
	put_u16s(bin, 96, []u16{0, 1, 2})
	return bin
}

@(private)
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

@(private)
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


@(private)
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
test_gltf_joints_without_weights_rejected :: proc(t: ^testing.T) {
	bin := skin_triangle_bin()
	defer delete(bin)
	glb := build_glb(skin_triangle_json(false), bin)
	defer delete(glb)

	_, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
}
