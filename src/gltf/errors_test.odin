package gltf

import "core:testing"
import "src:asset"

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
