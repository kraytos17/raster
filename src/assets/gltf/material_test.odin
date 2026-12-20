package gltf

import "core:strings"
import "core:testing"
import "src:assets"
import "src:memory"
import "src:pbr"
import "src:vmath"

@(test)
test_gltf_color0_vec3 :: proc(t: ^testing.T) {
	bin := color_triangle_bin(false)
	defer delete(bin)
	glb := build_glb(color_triangle_json(len(bin), false, 3), bin)
	defer delete(glb)

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.colors), 3)
	testing.expect_value(t, mesh.colors[0], vmath.Vec4{1, 0, 0, 1})
	testing.expect_value(t, mesh.colors[1], vmath.Vec4{0, 1, 0, 1})
	testing.expect_value(t, mesh.colors[2], vmath.Vec4{0, 0, 1, 1})
}

@(test)
test_gltf_color0_vec4_alpha_preserved :: proc(t: ^testing.T) {
	bin := color_triangle_bin(true)
	defer delete(bin)
	glb := build_glb(color_triangle_json(len(bin), true, 3), bin)
	defer delete(glb)

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.colors), 3)
	testing.expect_value(t, mesh.colors[0], vmath.Vec4{1, 0, 0, 0.5})
	testing.expect_value(t, mesh.colors[1], vmath.Vec4{0, 1, 0, 0.25})
	testing.expect_value(t, mesh.colors[2], vmath.Vec4{0, 0, 1, 0.75})
}

@(test)
test_gltf_color0_count_mismatch :: proc(t: ^testing.T) {
	bin := color_triangle_bin(false)
	defer delete(bin)
	glb := build_glb(color_triangle_json(len(bin), false, 2), bin)
	defer delete(glb)

	_, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 2)
	testing.expect_value(t, len(submeshes[0].mesh.colors), 3)
	testing.expect_value(t, submeshes[0].mesh.colors[1], vmath.Vec4{0, 1, 0, 1})
	testing.expect_value(t, len(submeshes[1].mesh.colors), 3)
	testing.expect_value(t, submeshes[1].mesh.colors[1], vmath.Vec4{0, 1, 0, 1})
}

@(test)
test_gltf_color0_absent_is_white :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	glb := build_glb(triangle_json(len(bin), len(png), "", ""), bin)
	defer delete(glb)

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	mesh := &submeshes[0].mesh
	testing.expect_value(t, len(mesh.colors), len(mesh.positions))
	for color in mesh.colors {
		testing.expect_value(t, color, vmath.Vec4{1, 1, 1, 1})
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.emissive, vmath.Vec3{0.5, 0.25, 0.125})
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.emissive, vmath.Vec3{0.5, 0.25, 0.125})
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

	_, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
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

	_, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
}

@(test)
test_gltf_image_pixels_rgba16 :: proc(t: ^testing.T) {
	// u16 LE samples: R=0xFF00 G=0x8000 B=0x1234 A=0xFFFF -> hi bytes FF 80 12 FF.
	pixels := []byte{0x00, 0xFF, 0x00, 0x80, 0x34, 0x12, 0xFF, 0xFF}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 4, 16)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF8012))
}

@(test)
test_gltf_image_pixels_rgb8 :: proc(t: ^testing.T) {
	pixels := []byte{255, 128, 0}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 3, 8)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF8000))
}

@(test)
test_gltf_image_pixels_rgb16 :: proc(t: ^testing.T) {
	// u16 LE samples: R=0xFFFF G=0x0000 B=0x8000 -> FF 00 80, alpha inserted.
	pixels := []byte{0xFF, 0xFF, 0x00, 0x00, 0x00, 0x80}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 3, 16)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF0080))
}

@(test)
test_gltf_image_pixels_gray8 :: proc(t: ^testing.T) {
	pixels := []byte{128}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 1, 8)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFF808080))
}

@(test)
test_gltf_image_pixels_gray16 :: proc(t: ^testing.T) {
	pixels := []byte{0x00, 0x80}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 1, 16)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFF808080))
}

@(test)
test_gltf_image_pixels_gray_alpha8 :: proc(t: ^testing.T) {
	pixels := []byte{200, 128}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 2, 8)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0x80C8C8C8))
}

@(test)
test_gltf_image_pixels_bad_format_rejected :: proc(t: ^testing.T) {
	pixels := []byte{1, 2, 3, 4, 5}
	result, err := gltf_image_pixels_to_u32(pixels, 1, 1, 5, 8)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.UnsupportedGltf)
	testing.expect(t, result == nil, "bad format rejected with nil result")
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
		assets.Asset_Error,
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
		submeshes, err := Parse_Bytes(glb, ".")
		if err != .None {
			return false, err
		}
		defer destroy_submeshes(&submeshes)
		testing.expect_value(t, len(submeshes), 1)
		return submeshes[0].material.factors.double_sided, .None
	}

	ds_true, err_true := parse_ds(t, bin, png, `"doubleSided":true`)
	testing.expect_value(t, err_true, assets.Asset_Error.None)
	testing.expect(t, ds_true, "doubleSided true parsed")

	ds_default, err_default := parse_ds(t, bin, png, "")
	testing.expect_value(t, err_default, assets.Asset_Error.None)
	testing.expect(t, !ds_default, "doubleSided defaults false")

	_, err_bad := parse_ds(t, bin, png, `"doubleSided":5`)
	testing.expect_value(t, err_bad, assets.Asset_Error.MalformedGltf)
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
		assets.Asset_Error,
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
		submeshes, err := Parse_Bytes(glb, ".")
		if err != .None {
			return {}, err
		}
		defer destroy_submeshes(&submeshes)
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
	testing.expect_value(t, mask_err, assets.Asset_Error.None)
	testing.expect_value(t, mask_factors.alpha_mode, pbr.Alpha_Mode.Mask)
	testing.expect_value(t, mask_factors.alpha_cutoff, f32(0.25))
	testing.expect_value(t, mask_factors.alpha, f32(0.75))

	blend_factors, blend_err := parse_alpha(t, bin, png, `"alphaMode":"BLEND"`, false)
	testing.expect_value(t, blend_err, assets.Asset_Error.None)
	testing.expect_value(t, blend_factors.alpha_mode, pbr.Alpha_Mode.Blend)

	_, water_err := parse_alpha(t, bin, png, `"alphaMode":"WATER"`, false)
	testing.expect_value(t, water_err, assets.Asset_Error.MalformedGltf)

	default_factors, default_err := parse_alpha(t, bin, png, "", false)
	testing.expect_value(t, default_err, assets.Asset_Error.None)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.specular_factor, f32(0.5))
	testing.expect_value(t, material.factors.specular_color_factor, vmath.Vec3{0.25, 0.5, 0.75})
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.sheen_color_factor, vmath.Vec3{0.75, 0.5, 0.25})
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.ior, f32(2))
	testing.expect_value(t, material.factors.emissive, vmath.Vec3{2, 1, 4})

	bad_json := strings_replace(json_text, `"ior":2`, `"ior":0.5`)
	bad_glb := build_glb(bad_json, bin)
	defer delete(bad_glb)
	_, bad_err := Parse_Bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, assets.Asset_Error.MalformedGltf)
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
	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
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
	_, bad_err := Parse_Bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, assets.Asset_Error.MalformedGltf)

	missing := strings_replace(plain, `"sampler":0`, `"sampler":5`)
	missing_glb := build_glb(missing, bin)
	defer delete(missing_glb)
	_, missing_err := Parse_Bytes(missing_glb, ".")
	testing.expect_value(t, missing_err, assets.Asset_Error.MalformedGltf)

	default_glb := build_glb(base_json, bin)
	defer delete(default_glb)
	default_subs, default_err := Parse_Bytes(default_glb, ".")
	testing.expect_value(t, default_err, assets.Asset_Error.None)
	defer destroy_submeshes(&default_subs)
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
	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, submeshes[0].material.base_color_texture.anisotropy, f32(8))

	clamped := strings_replace(plain, `"anisotropy":8`, `"anisotropy":99`)
	clamped_glb := build_glb(clamped, bin)
	defer delete(clamped_glb)
	clamped_subs, clamped_err := Parse_Bytes(clamped_glb, ".")
	testing.expect_value(t, clamped_err, assets.Asset_Error.None)
	defer destroy_submeshes(&clamped_subs)
	testing.expect_value(t, clamped_subs[0].material.base_color_texture.anisotropy, f32(16))

	default_glb := build_glb(base_json, bin)
	defer delete(default_glb)
	default_subs, default_err := Parse_Bytes(default_glb, ".")
	testing.expect_value(t, default_err, assets.Asset_Error.None)
	defer destroy_submeshes(&default_subs)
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
	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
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
	_, bad_err := Parse_Bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, assets.Asset_Error.MalformedGltf)

	default_glb := build_glb(base_json, bin)
	defer delete(default_glb)
	default_subs, default_err := Parse_Bytes(default_glb, ".")
	testing.expect_value(t, default_err, assets.Asset_Error.None)
	defer destroy_submeshes(&default_subs)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.transmission, f32(0.8))
	testing.expect(t, material.has_transmission_texture, "transmission texture loaded")
	testing.expect_value(t, material.factors.attenuation_color, vmath.Vec3{0.5, 0.25, 0.125})
	testing.expect_value(t, material.factors.attenuation_distance, f32(0.5))

	bad_dist := strings_replace(json_text, `"attenuationDistance":0.5`, `"attenuationDistance":0`)
	bad_glb := build_glb(bad_dist, bin)
	defer delete(bad_glb)
	_, bad_err := Parse_Bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, assets.Asset_Error.MalformedGltf)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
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
	_, bad_err := Parse_Bytes(bad_glb, ".")
	testing.expect_value(t, bad_err, assets.Asset_Error.MalformedGltf)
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

	submeshes, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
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

	_, err := Parse_Bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.UnsupportedGltf)
}
