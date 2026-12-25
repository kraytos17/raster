package gltf

import "core:strings"
import "core:testing"
import "src:assets"
import "src:memory/texture"

// Two materials that use two textures in opposite slots, so each texture is
// wanted in both color spaces. `second_extra` extends the second material.
@(private = "file")
two_material_json :: proc(bin_length, png_length: int, second_extra: string) -> string {
	json_text := triangle_json(
		bin_length,
		png_length,
		"",
		`},{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":1`,
	)
	json_text = strings_replace(
		json_text,
		`"baseColorTexture":{"index":0}}}]`,
		strings.concatenate(
			{
				`"baseColorTexture":{"index":0}},"normalTexture":{"index":1}},`,
				`{"pbrMetallicRoughness":{"baseColorTexture":{"index":1}},`,
				`"normalTexture":{"index":0}`,
				second_extra,
				`}]`,
			},
			context.temp_allocator,
		),
	)
	return strings_replace(
		json_text,
		`"textures":[{"source":0}],`,
		`"textures":[{"source":0,"sampler":0},{"source":0,"sampler":1},{"source":1}],` +
		`"samplers":[{"wrapS":33071},{"wrapS":33648}],`,
	)
}

@(test)
test_gltf_prebuilt_textures_reach_their_slots :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(two_material_json(len(bin), len(png), ""), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 2)
	if len(submeshes) != 2 {
		return
	}
	first, second := &submeshes[0].material, &submeshes[1].material
	for material, i in ([]^assets.Loaded_Pbr_Material{first, second}) {
		base_wrap: texture.Wrap = .Clamp_To_Edge if i == 0 else .Mirrored_Repeat
		normal_wrap: texture.Wrap = .Mirrored_Repeat if i == 0 else .Clamp_To_Edge
		testing.expect_value(t, material.base_color_texture.wrap_s, base_wrap)
		testing.expect_value(t, material.base_color_texture.color_space, texture.Color_Space.Srgb)
		testing.expect_value(t, material.normal_map_texture.wrap_s, normal_wrap)
		testing.expect_value(
			t,
			material.normal_map_texture.color_space,
			texture.Color_Space.Encoded_Bytes,
		)
	}
}

// Textures already built for earlier materials must be freed (the test runner
// reports leaks) and the broken one must still fail the load.
@(test)
test_gltf_prebuilt_textures_report_a_broken_image :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := two_material_json(len(bin), len(png), `,"emissiveTexture":{"index":2}`)
	// A second image that stops inside the PNG header.
	json_text = strings_replace(
		json_text,
		`{"buffer":0,"byteOffset":102,"byteLength":`,
		`{"buffer":0,"byteOffset":102,"byteLength":20},{"buffer":0,"byteOffset":102,"byteLength":`,
	)
	json_text = strings_replace(
		json_text,
		`"images":[{"bufferView":4,"mimeType":"image/png"}],`,
		`"images":[{"bufferView":5,"mimeType":"image/png"},` +
		`{"bufferView":4,"mimeType":"image/png"}],`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	_, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedImage)
}
