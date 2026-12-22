package gltf

import "core:strings"
import "core:testing"
import "src:assets"
import "src:pbr"
import "src:vmath"

@(test)
test_gltf_color0_vec3 :: proc(t: ^testing.T) {
	bin := color_triangle_bin(false)
	defer delete(bin)
	glb := build_glb(color_triangle_json(len(bin), false, 3), bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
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

	submeshes, err := parse_bytes(glb, ".")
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

	_, err := parse_bytes(glb, ".")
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

	submeshes, err := parse_bytes(glb, ".")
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

	submeshes, err := parse_bytes(glb, ".")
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

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect_value(t, material.factors.emissive, vmath.Vec3{0.5, 0.25, 0.125})
	testing.expect(t, material.has_emissive_texture, "emissive texture loaded")
	testing.expect_value(t, material.emissive_texture.levels[0].width, 1)
	testing.expect_value(t, material.emissive_texture.levels[0].height, 1)
}

// glTF puts normalTexture on the material itself, not under
// pbrMetallicRoughness.
@(test)
test_gltf_normal_texture_on_material :: proc(t: ^testing.T) {
	png := test_png_bytes(t)
	defer delete(png)
	bin := triangle_bin(png)
	defer delete(bin)
	json_text := strings_replace(
		triangle_json(len(bin), len(png), "", ""),
		`"baseColorTexture":{"index":0}}}]`,
		`"baseColorTexture":{"index":0}},"normalTexture":{"index":0}}]`,
	)
	glb := build_glb(json_text, bin)
	defer delete(glb)

	submeshes, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, len(submeshes), 1)
	material := &submeshes[0].material
	testing.expect(t, material.has_normal_map_texture, "normal map loaded")
	testing.expect_value(t, material.normal_map_texture.levels[0].width, 1)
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

	submeshes, err := parse_bytes(glb, ".")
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

	_, err := parse_bytes(glb, ".")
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

	submeshes, err := parse_bytes(glb, ".")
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

	submeshes, err := parse_bytes(glb, ".")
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

	_, err := parse_bytes(glb, ".")
	testing.expect_value(t, err, assets.Asset_Error.MalformedGltf)
}

@(test)
test_gltf_image_pixels_rgba16 :: proc(t: ^testing.T) {
	// u16 LE samples: R=0xFF00 G=0x8000 B=0x1234 A=0xFFFF -> hi bytes FF 80 12 FF.
	pixels := []byte{0x00, 0xFF, 0x00, 0x80, 0x34, 0x12, 0xFF, 0xFF}
	result, err := image_pixels_to_u32(pixels, 1, 1, 4, 16)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF8012))
}

@(test)
test_gltf_image_pixels_rgb8 :: proc(t: ^testing.T) {
	pixels := []byte{255, 128, 0}
	result, err := image_pixels_to_u32(pixels, 1, 1, 3, 8)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF8000))
}

@(test)
test_gltf_image_pixels_rgb16 :: proc(t: ^testing.T) {
	// u16 LE samples: R=0xFFFF G=0x0000 B=0x8000 -> FF 00 80, alpha inserted.
	pixels := []byte{0xFF, 0xFF, 0x00, 0x00, 0x00, 0x80}
	result, err := image_pixels_to_u32(pixels, 1, 1, 3, 16)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFFFF0080))
}

@(test)
test_gltf_image_pixels_gray8 :: proc(t: ^testing.T) {
	pixels := []byte{128}
	result, err := image_pixels_to_u32(pixels, 1, 1, 1, 8)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFF808080))
}

@(test)
test_gltf_image_pixels_gray16 :: proc(t: ^testing.T) {
	pixels := []byte{0x00, 0x80}
	result, err := image_pixels_to_u32(pixels, 1, 1, 1, 16)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0xFF808080))
}

@(test)
test_gltf_image_pixels_gray_alpha8 :: proc(t: ^testing.T) {
	pixels := []byte{200, 128}
	result, err := image_pixels_to_u32(pixels, 1, 1, 2, 8)
	defer delete(result)
	testing.expect_value(t, err, assets.Asset_Error.None)
	testing.expect_value(t, result[0], u32(0x80C8C8C8))
}

@(test)
test_gltf_image_pixels_bad_format_rejected :: proc(t: ^testing.T) {
	pixels := []byte{1, 2, 3, 4, 5}
	result, err := image_pixels_to_u32(pixels, 1, 1, 5, 8)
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
		submeshes, err := parse_bytes(glb, ".")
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
		submeshes, err := parse_bytes(glb, ".")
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
test_gltf_authored_camera_extracted :: proc(t: ^testing.T) {
	bin := authored_camera_bin()
	defer delete(bin)
	glb := build_glb(authored_camera_json(false), bin)
	defer delete(glb)

	cam: Authored_Camera
	submeshes, err := parse_bytes(glb, ".", authored_camera = &cam)
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, cam.position, vmath.Vec3{0, 0, 5})
	testing.expect_value(t, cam.forward, vmath.Vec3{0, 0, -1})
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

	cam: Authored_Camera
	submeshes, err := parse_bytes(glb, ".", authored_camera = &cam)
	testing.expect_value(t, err, assets.Asset_Error.None)
	defer destroy_submeshes(&submeshes)
	testing.expect_value(t, cam.fov_y, f32(0))
	testing.expect_value(t, cam.position, vmath.Vec3{0, 0, 0})
}
