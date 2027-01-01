package gltf

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:testing"
import "src:asset"
import "src:pbr"
import "src:vmath"

@(test)
test_loads_textured_triangle :: proc(t: ^testing.T) {
	submeshes := load_ok(t, triangle_glb()) or_else nil
	if submeshes == nil {
		return
	}
	defer destroy(&submeshes)
	mesh := &submeshes[0].mesh
	material := &submeshes[0].material

	expect_positions(t, mesh.positions[:], {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}}, "positions")
	testing.expect_value(t, mesh.normals[0], vmath.Vec3{0, 0, 1})
	testing.expect_value(t, mesh.uvs[2], vmath.Vec2{0, 1})
	testing.expect(t, slice.equal(mesh.indices[:], []u32{0, 1, 2}))
	testing.expect_value(t, material.factors.base_color, vmath.Vec3{1, 0.5, 0.25})
	testing.expect_value(t, material.factors.metallic, 0.25)
	testing.expect_value(t, material.factors.perceptual_roughness, 0.5)
	testing.expect(t, .Base_Color in material.present)
	testing.expect_value(t, material.textures[.Base_Color].levels[0].width, 1)
	// Tangents are derived from the uvs when the file has none.
	testing.expect_value(t, len(mesh.tangents), 3)
	for tangent in mesh.tangents {
		testing.expect_value(t, tangent, vmath.Vec4{1, 0, 0, 1})
	}
}

// Node transforms reach positions, normals and authored tangents.
@(test)
test_node_transforms_are_baked :: proc(t: ^testing.T) {
	Case :: struct {
		nodes:     string,
		positions: [3]vmath.Vec3,
		normal:    vmath.Vec3,
		tangent:   vmath.Vec4,
	}
	cases := []Case {
		{
			`{"mesh":0,"translation":[10,0,0],"scale":[2,2,2]}`,
			{{10, 0, 0}, {12, 0, 0}, {10, 2, 0}},
			{0, 0, 1},
			{1, 0, 0, 1},
		},
		{
			`{"mesh":0,"rotation":[0,0,0.7071068,0.7071068]}`,
			{{0, 0, 0}, {0, 1, 0}, {-1, 0, 0}},
			{0, 0, 1},
			{0, 1, 0, 1},
		},
		{
			`{"mesh":0,"matrix":[0,1,0,0,-1,0,0,0,0,0,1,0,3,4,5,1]}`,
			{{3, 4, 5}, {3, 5, 5}, {2, 4, 5}},
			{0, 0, 1},
			{0, 1, 0, 1},
		},
		// Parent applies after child.
		{
			`{"children":[1],"translation":[0,0,3],"scale":[2,2,2]},` +
			`{"mesh":0,"translation":[1,0,0]}`,
			{{2, 0, 3}, {4, 0, 3}, {2, 2, 3}},
			{0, 0, 1},
			{1, 0, 0, 1},
		},
		// A mirrored node flips the tangent handedness, not the authored normal.
		{
			`{"mesh":0,"scale":[-1,1,1]}`,
			{{0, 0, 0}, {-1, 0, 0}, {0, 1, 0}},
			{0, 0, 1},
			{-1, 0, 0, -1},
		},
	}
	for c in cases {
		f := triangle_geometry()
		tangents := add_accessor(&f, []f32{1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1}, "VEC4")
		primitive := fmt.tprintf(
			`{{"primitives":[{{"attributes":{{"POSITION":0,"NORMAL":1,"TANGENT":%d}}}}]}}`,
			tangents,
		)
		submeshes, ok := load_ok(t, scene_glb(&f, c.nodes, primitive))
		if !ok {
			continue
		}
		defer destroy(&submeshes)
		mesh := &submeshes[0].mesh
		for position, i in c.positions {
			expect_near(t, mesh.positions[i], position)
		}
		expect_near(t, mesh.normals[0], c.normal)
		expect_near(t, front(mesh), c.normal)
		got := mesh.tangents[0]
		expect_near(t, got.xyz, c.tangent.xyz)
		testing.expectf(t, got.w == c.tangent.w, "%s: handedness %v", c.nodes, got.w)
	}
}

@(test)
test_missing_normals_come_from_faces :: proc(t: ^testing.T) {
	f := triangle_geometry()
	glb := scene_glb(&f, `{"mesh":0}`, `{"primitives":[{"attributes":{"POSITION":0}}]}`)
	submeshes, ok := load_ok(t, glb)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.normals), 3)
	for normal in mesh.normals {
		testing.expect_value(t, normal, vmath.Vec3{0, 0, 1})
	}
	testing.expect_value(t, submeshes[0].material.factors, pbr.material_default())
}

@(test)
test_primitives_split_by_material :: proc(t: ^testing.T) {
	// Material 0, material 1 and no material.
	glb := triangle_glb(
		{
			primitive = `},{` + ATTRIBUTES + `,"material":1},{` + ATTRIBUTES,
			materials = `,{"pbrMetallicRoughness":{"metallicFactor":0.5}}`,
		},
	)
	submeshes, ok := load_ok(t, glb, 3)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	testing.expect_value(t, submeshes[0].material.factors.metallic, 0.25)
	testing.expect_value(t, submeshes[1].material.factors.metallic, 0.5)
	testing.expect_value(t, submeshes[2].material.factors, pbr.material_default())
	testing.expect(t, .Base_Color not_in submeshes[2].material.present)
	for &sub in submeshes {
		testing.expect_value(t, len(sub.mesh.indices), 3)
		testing.expect_value(t, sub.mesh.positions[1], vmath.Vec3{1, 0, 0})
	}
}

@(private = "file")
data_uri :: proc(mime: string, data: []byte) -> string {
	encoded, _ := base64.encode(data, allocator = context.temp_allocator)
	return cat("data:", mime, ";base64,", encoded)
}

// A plain .gltf JSON whose buffer and image are the given URIs.
@(private = "file")
uri_document :: proc(buffer_uri, image_uri: string, extra_length := 0) -> string {
	f := triangle_geometry()
	json_text := scene_json(
		&f,
		`{"mesh":0}`,
		`{"primitives":[{` + ATTRIBUTES + `,"material":0}]}`,
		cat(
			`,"materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}],`,
			`"textures":[{"source":0}],"images":[{"uri":"`,
			image_uri,
			`"}]`,
		),
	)
	return replaced(
		json_text,
		fmt.tprintf(`"buffers":[{{"byteLength":%d}}]`, len(f.bin)),
		fmt.tprintf(
			`"buffers":[{{"uri":"%s","byteLength":%d}}]`,
			buffer_uri,
			len(f.bin) + extra_length,
		),
	)
}

@(private = "file")
triangle_uri :: proc() -> string {
	f := triangle_geometry()
	return data_uri("application/octet-stream", f.bin[:])
}

@(test)
test_loads_gltf_with_data_uris :: proc(t: ^testing.T) {
	json_text := uri_document(triangle_uri(), data_uri("image/png", png_bytes()))
	submeshes, ok := load_ok(t, transmute([]u8)json_text)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	testing.expect_value(t, submeshes[0].mesh.positions[2], vmath.Vec3{0, 1, 0})
	testing.expect(t, .Base_Color in submeshes[0].material.present)
}

@(test)
test_loads_gltf_with_external_files :: proc(t: ^testing.T) {
	directory, dir_err := os.make_directory_temp("", "raster-gltf-*", context.temp_allocator)
	if !testing.expect(t, dir_err == nil) {
		return
	}
	defer os.remove_all(directory)

	f := triangle_geometry()
	path := cat(directory, "/model.gltf")
	json_text := uri_document("model.bin", "image.png")
	testing.expect(t, os.write_entire_file(cat(directory, "/model.bin"), f.bin[:]) == nil)
	testing.expect(t, os.write_entire_file(path, transmute([]u8)json_text) == nil)

	// The image is still missing.
	_, missing_err := load(path)
	testing.expect_value(t, missing_err, asset.Error.FileNotFound)

	testing.expect(t, os.write_entire_file(cat(directory, "/image.png"), png_bytes()) == nil)
	submeshes, err := load(path)
	testing.expect_value(t, err, asset.Error.None)
	if err != .None {
		return
	}
	defer destroy(&submeshes)
	testing.expect_value(t, submeshes[0].mesh.positions[2], vmath.Vec3{0, 1, 0})
	testing.expect(t, .Base_Color in submeshes[0].material.present)

	_, absent_err := load(cat(directory, "/absent.gltf"))
	testing.expect_value(t, absent_err, asset.Error.FileNotFound)
}

@(test)
test_rejects_bad_uris :: proc(t: ^testing.T) {
	image := data_uri("image/png", png_bytes())
	buffer := triangle_uri()
	Case :: struct {
		label:        string,
		buffer:       string,
		image:        string,
		extra_length: int,
		want:         asset.Error,
	}
	cases := []Case {
		{"absent buffer file", "no-such.bin", image, 0, .FileNotFound},
		{"absolute buffer path", "/dev/null", image, 0, .UnsupportedGltf},
		{"remote buffer", "https://example.com/a.bin", image, 0, .UnsupportedGltf},
		{"absolute image path", buffer, "/dev/null", 0, .UnsupportedGltf},
		{"data URI without a comma", "data:abc", image, 0, .MalformedGltf},
		{"buffer shorter than byteLength", buffer, image, 1, .MalformedGltf},
	}
	for c in cases {
		json_text := uri_document(c.buffer, c.image, c.extra_length)
		expect_rejected(t, transmute([]u8)json_text, c.want, c.label)
	}
}

@(test)
test_rejects_malformed_containers :: proc(t: ^testing.T) {
	put :: proc(glb: []u8, offset: int, value: u32) -> []u8 {
		out := slice.clone(glb, context.temp_allocator)
		(^u32le)(&out[offset])^ = u32le(value)
		return out
	}
	good := triangle_glb()
	Case :: struct {
		label: string,
		data:  []u8,
	}
	cases := []Case {
		{"empty", nil},
		{"magic only", good[:4]},
		{"bad magic", put(good, 0, 0)},
		{"version 1", put(good, 4, 1)},
		{"length past the data", put(good, 8, u32(len(good) + 4))},
		{"length shorter than the header", put(good, 8, 8)},
		{"truncated file", good[:len(good) - 4]},
		{"truncated chunk header", put(good, 8, 16)},
		{"chunk past the end", put(good, 12, u32(len(good)))},
		{"first chunk is not JSON", put(good, 16, 0x004E4942)},
		{"no chunks", put(good, 8, 12)},
		{"invalid JSON", build_glb(`{"asset":`, nil)},
		{"root is an array", build_glb(`[1]`, nil)},
	}
	for c in cases {
		expect_rejected(t, c.data, .MalformedGltf, c.label)
	}
}

@(test)
test_view_into_empty_buffer_is_out_of_bounds :: proc(t: ^testing.T) {
	// No BIN chunk: buffer 0 has no bytes, which is not the same as no view.
	glb := build_glb(
		`{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],` +
		`"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"buffers":[{}],` +
		`"bufferViews":[{"buffer":0,"byteLength":36}],` +
		`"accessors":[{"componentType":5126,"type":"VEC3","bufferView":0,"count":4000000000}]}`,
		nil,
	)
	submeshes, err := parse(glb, ".")
	defer destroy(&submeshes)
	testing.expect_value(t, err, asset.Error.MalformedGltf)
}
