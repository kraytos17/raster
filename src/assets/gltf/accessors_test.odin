package gltf

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "src:assets"
import "src:pbr"
import "src:vmath"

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

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	material := &submeshes[0].material
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{1, 0, 0})
	testing.expect_value(t, mesh.normals[2], vmath.Vec3{0, 0, 1})
	testing.expect_value(t, mesh.uvs[1], vmath.Vec2{0, 0})
	testing.expect_value(t, mesh.indices[2], u32(2))
	testing.expect_value(t, material.factors, pbr.material_default())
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
		[dynamic]vmath.Vec2,
		assets.Asset_Error,
	) {
		glb := build_glb(texcoord_triangle_json(len(bin), len(png), with_texcoord), bin)
		defer delete(glb)
		submeshes, err := parse_bytes(glb, ".")
		if err != .None {
			return {}, nil, err
		}
		defer destroy_submeshes(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		uv1s := make([dynamic]vmath.Vec2, 0, context.allocator)
		append(&uv1s, ..submeshes[0].mesh.uv1s[:])
		return submeshes[0].material.factors, uv1s, .None
	}

	factors, uv1s, err := parse_tc(t, bin, png, true)
	defer delete(uv1s)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, factors.base_texcoord, 1)
	testing.expect_value(t, len(uv1s), 3)
	testing.expect_value(t, uv1s[1], vmath.Vec2{0.5, 0.5})

	default_factors, default_uv1s, default_err := parse_tc(t, bin, png, false)
	defer delete(default_uv1s)
	testing.expect_value(t, default_err, assets.Asset_Error.None)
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

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	factors := &submeshes[0].material.factors
	testing.expect_value(t, factors.base_texcoord, 1)
	testing.expect_value(
		t,
		factors.base_transform,
		pbr.Uv_Transform{offset = {0.25, 0.5}, rotation = 0.5, scale = {2, 3}},
	)
}

@(test)
test_gltf_sparse_override_with_buffer :: proc(t: ^testing.T) {
	mesh, err := parse_sparse_triangle(t, 1, false)
	defer assets.mesh_destroy(&mesh)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, mesh.positions[0], vmath.Vec3{0, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{5, 5, 5})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{0, 0, 0})
}

@(test)
test_gltf_sparse_override_without_buffer :: proc(t: ^testing.T) {
	mesh, err := parse_sparse_triangle(t, 1, true)
	defer assets.mesh_destroy(&mesh)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, mesh.positions[0], vmath.Vec3{0, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{5, 5, 5})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{0, 0, 0})
}

@(test)
test_gltf_sparse_index_out_of_range :: proc(t: ^testing.T) {
	mesh, err := parse_sparse_triangle(t, 7, false)
	defer assets.mesh_destroy(&mesh)
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
}

@(test)
test_gltf_triangle_strip_decomposes :: proc(t: ^testing.T) {
	indices, err := parse_strip_triangle(t, 5)
	defer delete(indices)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect(t, slice.equal(indices[:], []u32{0, 1, 2, 2, 1, 3}), "strip decomposition")
}

@(test)
test_gltf_triangle_fan_decomposes :: proc(t: ^testing.T) {
	indices, err := parse_strip_triangle(t, 6)
	defer delete(indices)
	testing.expect_value(t, err, assets.Asset_Error.None)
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
	) -> assets.Asset_Error {
		glb := build_glb(triangle_json(len(bin), len(png), "", mode_extra), bin)
		defer delete(glb)
		submeshes, err := parse_bytes(glb, ".")
		if err != .None {
			return err
		}
		defer destroy_submeshes(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		testing.expect(
			t,
			slice.equal(submeshes[0].mesh.indices[:], []u32{0, 1, 2}),
			"mode 4 indices unchanged",
		)
		return .None
	}

	testing.expect_value(t, parse_mode(t, bin, png, `,"mode":4`), assets.Asset_Error.None)
	testing.expect_value(
		t,
		parse_mode(t, bin, png, `,"mode":0`),
		assets.Asset_Error.UnsupportedGltf,
	)
	testing.expect_value(
		t,
		parse_mode(t, bin, png, `,"mode":3`),
		assets.Asset_Error.UnsupportedGltf,
	)
}

@(test)
test_gltf_int32_normalized_positions :: proc(t: ^testing.T) {
	bin := int32_triangle_bin()
	defer delete(bin)
	glb := build_glb(int32_triangle_json(true), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3{-1, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{1, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{0, 1, 0})
}

@(test)
test_gltf_quantized_attributes_raw :: proc(t: ^testing.T) {
	bin := quantized_triangle_bin()
	defer delete(bin)
	glb := build_glb(quantized_triangle_json(), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3{-100, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{100, 0, 0})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{0, 100, 0})
	testing.expect_value(t, mesh.uvs[1], vmath.Vec2{255, 0})
	testing.expect_value(t, mesh.uvs[2], vmath.Vec2{0, 255})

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
	_, bad_err := parse_bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, assets.Asset_Error.UnsupportedGltf)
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

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, mesh.positions[0], vmath.Vec3{0, 0, 0})
	testing.expect_value(t, mesh.positions[1], vmath.Vec3{-1, -1, -1})
	testing.expect_value(t, mesh.positions[2], vmath.Vec3{0, 1, 0})
}

@(test)
test_gltf_int32_unnormalized_rejected :: proc(t: ^testing.T) {
	bin := int32_triangle_bin()
	defer delete(bin)
	glb := build_glb(int32_triangle_json(false), bin)
	defer delete(glb)

	_, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.UnsupportedGltf)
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
