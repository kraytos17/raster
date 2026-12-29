package gltf

import "core:testing"
import materials "src:material"
import "src:texture"

// Two materials that use two textures in opposite slots, so each texture is
// wanted in both color spaces. `second_extra` extends the second material.
@(private = "file")
two_material_glb :: proc(second_extra := "", images := "") -> []u8 {
	return triangle_glb(
		{
			primitive = `},{` + ATTRIBUTES + `,"material":1`,
			material = `,"normalTexture":{"index":1}`,
			materials = cat(
				`,{"pbrMetallicRoughness":{"baseColorTexture":{"index":1}},`,
				`"normalTexture":{"index":0}`,
				second_extra,
				`}`,
			),
			textures = `[{"source":0,"sampler":0},{"source":0,"sampler":1},{"source":1}]`,
			root = `,"samplers":[{"wrapS":33071},{"wrapS":33648}]`,
			images = images,
		},
	)
}

@(test)
test_prebuilt_textures_reach_their_slots :: proc(t: ^testing.T) {
	submeshes, ok := load_ok(t, two_material_glb(), 2)
	if !ok {
		return
	}
	defer destroy(&submeshes)
	first, second := &submeshes[0].material, &submeshes[1].material
	for material, i in ([]^materials.Loaded{first, second}) {
		base_wrap: texture.Wrap = .Clamp_To_Edge if i == 0 else .Mirrored_Repeat
		normal_wrap: texture.Wrap = .Mirrored_Repeat if i == 0 else .Clamp_To_Edge
		testing.expect_value(t, material.textures[.Base_Color].wrap_s, base_wrap)
		testing.expect_value(
			t,
			material.textures[.Base_Color].color_space,
			texture.Color_Space.Srgb,
		)
		testing.expect_value(t, material.textures[.Normal].wrap_s, normal_wrap)
		testing.expect_value(
			t,
			material.textures[.Normal].color_space,
			texture.Color_Space.Encoded_Bytes,
		)
	}

	// Both textures show the same image.
	testing.expect_value(
		t,
		raw_data(first.textures[.Base_Color].levels),
		raw_data(second.textures[.Base_Color].levels),
	)
	testing.expect(
		t,
		raw_data(first.textures[.Base_Color].levels) != raw_data(first.textures[.Normal].levels),
		"another colour space has other mip levels",
	)
}

// Textures already built for earlier materials must be freed (the runner
// reports leaks) and the broken one must still fail the load.
@(test)
test_prebuilt_textures_report_a_broken_image :: proc(t: ^testing.T) {
	// An image that stops inside the PNG header.
	glb := two_material_glb(
		`,"emissiveTexture":{"index":2}`,
		`,{"uri":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUg=="}`,
	)
	expect_rejected(t, glb, .MalformedImage, "truncated second image")
}
