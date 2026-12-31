package gltf

import "core:testing"
import "src:asset"

// The plain triangle with TEXCOORD_1.
@(private = "file")
second_uvs_glb :: proc(uvs: []f32) -> []u8 {
	f := triangle_geometry()
	add_accessor(&f, uvs, "VEC2")
	mesh := replaced(MESH, `"TEXCOORD_0":2`, `"TEXCOORD_0":2,"TEXCOORD_1":4`)
	return scene_glb(&f, `{"mesh":0}`, mesh)
}

// Repeated children would otherwise be walked exponentially many times.
@(test)
test_repeated_children_are_rejected :: proc(t: ^testing.T) {
	f := triangle_geometry()
	glb := scene_glb(
		&f,
		`{"children":[1,1]},{"children":[2,2]},{"children":[3,3]},{"mesh":0}`,
		MESH,
	)
	expect_rejected(t, glb, .MalformedGltf, "node visited again")
}

@(test)
test_rejects_malformed_documents :: proc(t: ^testing.T) {
	Case :: struct {
		label: string,
		glb:   []u8,
		want:  asset.Error,
	}
	// The plain triangle with one piece of its JSON replaced.
	edited :: proc(old, new: string) -> []u8 {
		f := triangle_geometry()
		json_text := scene_json(&f, `{"mesh":0}`, MESH)
		changed := replaced(json_text, old, new)
		assert(changed != json_text, old)
		return build_glb(changed, f.bin[:])
	}
	skin := skin_geometry()
	// Two keys: 8 translates to one place, 9 has weights for one and a half.
	short := skin_geometry()
	add_accessor(&short, []f32{10, 0, 0}, "VEC3")
	add_accessor(&short, []f32{0, 1, 0}, "SCALAR")
	cases := []Case {
		{"mesh index out of range", edited(`{"mesh":0}`, `{"mesh":1}`), .MalformedGltf},
		{"node index out of range", edited(`[{"nodes":[0]}]`, `[{"nodes":[1]}]`), .MalformedGltf},
		{"scene index out of range", edited(`"scene":0`, `"scene":1`), .MalformedGltf},
		{"no scenes", edited(`[{"nodes":[0]}]`, `[]`), .MalformedGltf},
		{"empty scene", edited(`[{"nodes":[0]}]`, `[{"nodes":[]}]`), .EmptyMesh},
		{"node cycle", edited(`{"mesh":0}`, `{"children":[1]},{"children":[0]}`), .MalformedGltf},
		{"short matrix", edited(`{"mesh":0}`, `{"mesh":0,"matrix":[1]}`), .MalformedGltf},
		{"zero scale", edited(`{"mesh":0}`, `{"mesh":0,"scale":[0,1,1]}`), .UnsupportedGltf},
		{"no POSITION", edited(`"POSITION":0,`, ``), .MalformedGltf},
		{"attribute counts differ", edited(`"NORMAL":1`, `"NORMAL":2`), .MalformedGltf},
		{
			"fewer second texture coordinates than vertices",
			second_uvs_glb({0, 0, 1, 0}),
			.MalformedGltf,
		},
		{
			"fewer animation outputs than keys",
			skinned_glb(&short, replaced(SLIDE_ANIMATION, `"output":7`, `"output":8`)),
			.MalformedGltf,
		},
		{
			"weights for a part of a key",
			skinned_glb(
				&short,
				replaced(
					replaced(SLIDE_ANIMATION, `"output":7`, `"output":9`),
					"translation",
					"weights",
				),
			),
			.MalformedGltf,
		},
		{
			"material index out of range",
			edited(`"indices":3`, `"indices":3,"material":0`),
			.MalformedGltf,
		},
		{"unknown mode", edited(`"indices":3`, `"indices":3,"mode":7`), .UnsupportedGltf},
		{
			"unsupported required extension",
			edited(`"scene":0`, `"extensionsRequired":["EXT_unknown_for_test"],"scene":0`),
			.UnsupportedGltf,
		},
		{
			"extensionsRequired is not an array",
			edited(`"scene":0`, `"extensionsRequired":1,"scene":0`),
			.MalformedGltf,
		},
		{
			"required extension is not a string",
			edited(`"scene":0`, `"extensionsRequired":[1],"scene":0`),
			.MalformedGltf,
		},
		{
			"JOINTS_0 without WEIGHTS_0",
			skinned_glb(&skin, attributes = `"POSITION":0,"NORMAL":1,"JOINTS_0":2`),
			.MalformedGltf,
		},
		{
			// Two keys need six cubic outputs; accessor 7 has two.
			"cubic spline output count",
			skinned_glb(
				&skin,
				replaced(
					SLIDE_ANIMATION,
					`"output":7`,
					`"output":7,"interpolation":"CUBICSPLINE"`,
				),
			),
			.MalformedGltf,
		},
	}
	for c in cases {
		expect_rejected(t, c.glb, c.want, c.label)
	}
}

@(test)
test_uri_to_an_endless_device_is_not_read :: proc(t: ^testing.T) {
	glb := build_glb(
		`{"asset":{"version":"2.0"},"buffers":[{"byteLength":4,"uri":"../../../../../../../../../../dev/zero"}]}`,
		{},
	)
	_, err := parse(glb, ".")
	testing.expect_value(t, err, asset.Error.FileNotFound)
}
