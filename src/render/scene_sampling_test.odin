package render

import "core:slice"
import "core:testing"
import "src:assets"
import "src:memory"
import tx "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/floor"
import "src:render/tiled"

@(test)
test_pbr_mr_texture_modulates_per_texel :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer tx.destroy(&base)
	// G = roughness, B = metallic; R/A ignored.
	rough_dielectric := make_pbr_test_texture(t, 0xFF00FF00, .Encoded_Bytes)
	defer tx.destroy(&rough_dielectric)
	smooth_metal := make_pbr_test_texture(t, 0xFF0000FF, .Encoded_Bytes)
	defer tx.destroy(&smooth_metal)
	factors := pbr.Material {
		base_color           = {1, 1, 1},
		metallic             = 1,
		perceptual_roughness = 1,
	}

	rough_textures := tiled.Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &rough_dielectric,
	}
	metal_textures := tiled.Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &smooth_metal,
	}
	serial_rough := render_pbr_anchor(
		t,
		&mesh,
		&rough_textures,
		factors,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&serial_rough)
	serial_metal := render_pbr_anchor(
		t,
		&mesh,
		&metal_textures,
		factors,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&serial_metal)
	testing.expect(t, !slice.equal(serial_rough.color, serial_metal.color), "mr must modulate")

	// G=0 selects zero roughness: factors with roughness 0 and no map agree.
	equivalent := factors
	equivalent.perceptual_roughness = 0
	bare := tiled.Pbr_Scene_Textures {
		base = &base,
	}
	reference := render_pbr_anchor(
		t,
		&mesh,
		&bare,
		equivalent,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&reference)
	testing.expect(
		t,
		slice.equal(reference.color, serial_metal.color),
		"rough 0 matches smooth metal",
	)
	testing.expect(
		t,
		slice.equal(reference.depth, serial_metal.depth),
		"rough 0 matches smooth metal",
	)

	expect_tiled_matches_serial(
		t,
		&mesh,
		&metal_textures,
		factors,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
		&serial_metal,
	)
	// Data textures must stay linear: an sRGB or empty mr map is rejected.
	srgb_mr := make_pbr_test_texture(t, 0xFF0000FF, .Srgb)
	defer tx.destroy(&srgb_mr)
	srgb_textures := tiled.Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &srgb_mr,
	}
	fb, fb_err := memory.framebuffer_init(96, 80)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	testing.expect(
		t,
		!scene_pbr(
			&fb,
			&mesh,
			&srgb_textures,
			factors,
			PBR_ANCHOR_CAMERA,
			&shadow,
			&prepared,
			true,
			.Pbr,
		),
		"sRGB mr must be rejected",
	)
	empty := tx.Texture2D{}
	empty_textures := tiled.Pbr_Scene_Textures {
		base               = &base,
		metallic_roughness = &empty,
	}
	testing.expect(
		t,
		!scene_pbr(
			&fb,
			&mesh,
			&empty_textures,
			factors,
			PBR_ANCHOR_CAMERA,
			&shadow,
			&prepared,
			true,
			.Pbr,
		),
		"empty mr must be rejected",
	)
}

@(test)
test_pbr_normal_map_perturbs_shaded_result :: proc(t: ^testing.T) {
	base := make_pbr_test_texture(t, 0xFF336699, .Srgb)
	defer tx.destroy(&base)
	normal_map := make_pbr_test_texture(t, 0xFFFF8080, .Encoded_Bytes)
	defer tx.destroy(&normal_map)
	factors := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)
	cam := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain_textures := tiled.Pbr_Scene_Textures {
		base = &base,
	}
	plain := render_pbr_anchor(t, &mesh, &plain_textures, factors, 64, 64, cam, true, .Pbr)
	defer memory.framebuffer_destroy(&plain)
	mapped_textures := tiled.Pbr_Scene_Textures {
		base       = &base,
		normal_map = &normal_map,
	}
	mapped := render_pbr_anchor(t, &mesh, &mapped_textures, factors, 64, 64, cam, true, .Pbr)
	defer memory.framebuffer_destroy(&mapped)
	testing.expect(t, !slice.equal(mapped.color, plain.color), "tilted map must steer light")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&mapped_textures,
		factors,
		64,
		64,
		cam,
		true,
		.Pbr,
		&mapped,
	)

	// An sRGB or empty normal map is rejected, mirroring the mr contract.
	srgb_normal := make_pbr_test_texture(t, 0xFFFF8080, .Srgb)
	defer tx.destroy(&srgb_normal)
	srgb_textures := tiled.Pbr_Scene_Textures {
		base       = &base,
		normal_map = &srgb_normal,
	}
	fb, fb_err := memory.framebuffer_init(64, 64)
	testing.expect_value(t, fb_err, memory.Framebuffer_Error.None)
	defer memory.framebuffer_destroy(&fb)
	shadow := floor.shadow_map_init()
	defer floor.shadow_map_destroy(&shadow)
	prepared: [dynamic]floor.Prepared_Triangle
	defer delete(prepared)
	testing.expect(
		t,
		!scene_pbr(&fb, &mesh, &srgb_textures, factors, cam, &shadow, &prepared, true, .Pbr),
		"sRGB normal map must be rejected",
	)
	empty := tx.Texture2D{}
	empty_textures := tiled.Pbr_Scene_Textures {
		base       = &base,
		normal_map = &empty,
	}
	testing.expect(
		t,
		!scene_pbr(&fb, &mesh, &empty_textures, factors, cam, &shadow, &prepared, true, .Pbr),
		"empty normal map must be rejected",
	)
}

@(test)
test_pbr_flat_environment_reproduces_unmapped :: proc(t: ^testing.T) {
	// A uniform 102-gray map decodes to exactly 0.4, so with specular
	// disabled the diffuse irradiance term matches the legacy ambient fill
	// bit-for-bit.
	base := make_pbr_test_texture(t, 0xFF336699, .Srgb)
	defer tx.destroy(&base)
	irradiance := make_pbr_test_texture(t, 0xFF666666, .Encoded_Bytes)
	defer tx.destroy(&irradiance)
	spec_storage := [1]u32{0xFF000000}
	specular_image := tx.Authored_Image {
		width  = 1,
		height = 1,
		pixels = spec_storage[:],
	}
	specular, specular_err := tx.init_authored(
		[]tx.Authored_Image{specular_image},
		.Tiled_4x4,
		.Encoded_Bytes,
	)
	testing.expect_value(t, specular_err, tx.Error.None)
	defer tx.destroy(&specular)
	environment: assets.Ibl_Environment
	map_errs: [2]tx.Error
	environment.irradiance, map_errs[0] = tx.environment_map_init(&irradiance)
	environment.specular, map_errs[1] = tx.environment_map_init(&specular)
	testing.expect_value(t, map_errs, [2]tx.Error{})
	defer assets.ibl_environment_destroy(&environment)
	factors := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	mesh := make_test_triangle({0, 0.6, 0.8})
	defer assets.mesh_destroy(&mesh)
	cam := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain_textures := tiled.Pbr_Scene_Textures {
		base = &base,
	}
	plain := render_pbr_anchor(t, &mesh, &plain_textures, factors, 64, 64, cam, true, .Pbr)
	defer memory.framebuffer_destroy(&plain)
	mapped_textures := tiled.Pbr_Scene_Textures {
		base        = &base,
		environment = &environment,
	}
	mapped := render_pbr_anchor(t, &mesh, &mapped_textures, factors, 64, 64, cam, true, .Pbr)
	defer memory.framebuffer_destroy(&mapped)
	testing.expect(t, slice.equal(mapped.color, plain.color), "flat env matches ambient fill")
	testing.expect(t, slice.equal(mapped.depth, plain.depth), "flat env matches ambient fill")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&mapped_textures,
		factors,
		64,
		64,
		cam,
		true,
		.Pbr,
		&plain,
	)
}

@(test)
test_flat_normal_map_reproduces_unmapped :: proc(t: ^testing.T) {
	// A (128, 128, 255) map decodes to (0.0039, 0.0039, 1.0), so the
	// perturbed normal rounds exactly as without the map: bit-for-bit.
	texture := make_pbr_test_texture(t, 0xFF336699, .Encoded_Bytes)
	defer tx.destroy(&texture)
	normal_map := make_pbr_test_texture(t, 0xFF8080FF, .Encoded_Bytes)
	defer tx.destroy(&normal_map)
	mesh := make_test_triangle({0, 0.6, 0.8})
	defer assets.mesh_destroy(&mesh)
	cam := camera.FREE_LOOK_CAMERA {
		position = {0, 0, 3},
	}

	plain := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture},
		{},
		64,
		64,
		cam,
		true,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&plain)
	mapped := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture, normal_map = &normal_map},
		{},
		64,
		64,
		cam,
		true,
		.Diffuse,
	)
	defer memory.framebuffer_destroy(&mapped)
	testing.expect(t, slice.equal(mapped.color, plain.color), "flat map matches unmapped")
	testing.expect(t, slice.equal(mapped.depth, plain.depth), "flat map matches unmapped")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture, normal_map = &normal_map},
		{},
		64,
		64,
		cam,
		true,
		.Diffuse,
		&plain,
	)
}

@(test)
test_texcoord_selects_uv1_for_base :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)
	for &uv in mesh.uvs {
		uv = {0.25, 0}
	}

	append(&mesh.uv1s, {0.75, 0}, {0.75, 0}, {0.75, 0})
	texture, texture_err := tx.init(2, 1, []u32{0xFFFFFFFF, 0xFF000000}, .Row_Major, .Srgb)
	testing.expect_value(t, texture_err, tx.Error.None)
	defer tx.destroy(&texture)
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}

	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	uv1_material := plain
	uv1_material.base_texcoord = 1

	uv0_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&uv0_frame)
	uv1_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		uv1_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&uv1_frame)

	uv0_red := int((uv0_frame.color[32 * 64 + 32] >> 16) & 0xFF)
	uv1_red := int((uv1_frame.color[32 * 64 + 32] >> 16) & 0xFF)
	testing.expect(t, uv1_red < uv0_red, "texcoord 1 samples the black texel")
}

@(test)
test_uv_transform_offsets_base_sampling :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)
	for &uv in mesh.uvs {
		uv = {0.25, 0}
	}

	texture, texture_err := tx.init(2, 1, []u32{0xFFFFFFFF, 0xFF000000}, .Row_Major, .Srgb)
	testing.expect_value(t, texture_err, tx.Error.None)
	defer tx.destroy(&texture)
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}

	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	transformed := plain
	transformed.base_transform = {
		offset   = {0.5, 0},
		rotation = 0,
		scale    = {1, 1},
	}

	identity_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&identity_frame)
	offset_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		transformed,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&offset_frame)

	identity_red := int((identity_frame.color[32 * 64 + 32] >> 16) & 0xFF)
	offset_red := int((offset_frame.color[32 * 64 + 32] >> 16) & 0xFF)
	testing.expect(t, offset_red < identity_red, "uv offset moves sampling to the black texel")
}

@(test)
test_clearcoat_texture_modulates_direct :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)

	base := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer tx.destroy(&base)
	coat_black := make_pbr_test_texture(t, 0xFF000000, .Encoded_Bytes)
	defer tx.destroy(&coat_black)
	coat_blue := make_pbr_test_texture(t, 0xFF0000FF, .Encoded_Bytes)
	defer tx.destroy(&coat_blue)

	coat_material := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
		clearcoat            = 1,
		clearcoat_roughness  = 0.5,
	}
	control_material := coat_material
	control_material.clearcoat = 0

	control := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &base},
		control_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&control)
	black_frame := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &base, clearcoat = &coat_black},
		coat_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&black_frame)
	blue_frame := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &base, clearcoat = &coat_blue},
		coat_material,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&blue_frame)

	testing.expect_value(t, black_frame.color[32 * 64 + 32], control.color[32 * 64 + 32])
	differs := false
	for i in 0 ..< len(control.color) {
		if blue_frame.color[i] != control.color[i] {
			differs = true
			break
		}
	}
	testing.expect(t, differs, "clearcoat texture B=255 adds coat specular")
}
