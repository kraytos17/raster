package gltf

import base64 "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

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
