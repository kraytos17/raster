package render

import "core:math"
import "core:slice"
import "core:testing"
import "src:assets"
import "src:memory"
import tx "src:memory/texture"
import "src:pbr"
import "src:render/camera"
import "src:render/tiled"

@(test)
test_pbr_coat_ibl_responds_to_coat_roughness :: proc(t: ^testing.T) {
	mesh, mesh_err := assets.load_obj("assets/models/clipping_sphere.obj")
	testing.expect_value(t, mesh_err, assets.Asset_Error.None)
	defer assets.mesh_destroy(&mesh)

	loaded, load_err := assets.load_pbr_material("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, load_err, assets.Asset_Error.None)
	defer assets.loaded_pbr_material_destroy(&loaded)
	testing.expect(t, loaded.has_environment, "demo material must bundle an environment")

	base := make_pbr_test_texture(t, 0xFFB08050, .Srgb)
	defer tx.destroy(&base)
	textures := tiled.Pbr_Scene_Textures {
		base        = &base,
		environment = &loaded.environment,
	}
	uncoated := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.55,
		env_specular_scale   = 1,
	}
	coated := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.55,
		env_specular_scale   = 1,
		clearcoat            = 1,
		clearcoat_roughness  = 0.3,
	}

	plain := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		uncoated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&plain)
	coated_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		coated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&coated_frame)
	testing.expect(t, !slice.equal(coated_frame.color, plain.color), "coat IBL must move pixels")

	again := render_pbr_anchor(t, &mesh, &textures, coated, 96, 80, PBR_ANCHOR_CAMERA, true, .Pbr)
	defer memory.framebuffer_destroy(&again)
	testing.expect(t, slice.equal(again.color, coated_frame.color), "coat must be deterministic")
	expect_tiled_matches_serial(
		t,
		&mesh,
		&textures,
		coated,
		96,
		80,
		PBR_ANCHOR_CAMERA,
		true,
		.Pbr,
		&coated_frame,
	)
}


@(test)
test_pbr_preserves_fill_under_shadows :: proc(t: ^testing.T) {
	texture := make_pbr_test_texture(t, 0xFF808080, .Srgb)
	defer tx.destroy(&texture)
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}
	white_dielectric := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 1,
	}
	face_cam := camera.FREE_LOOK_CAMERA {
		position = {0, 3, 4},
	}
	face_cam.pitch = -math.atan2(f32(3), f32(4))

	face_on := make_test_triangle({0, 0.6, 0.8})
	defer assets.mesh_destroy(&face_on)
	face_frame := render_pbr_anchor(
		t,
		&face_on,
		&textures,
		white_dielectric,
		64,
		64,
		face_cam,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&face_frame)
	testing.expect_value(t, face_frame.color[32 * 64 + 32], u32(0xFF646464))

	shadow_scene := make_test_shadow_scene()
	defer assets.mesh_destroy(&shadow_scene)
	with_shadows := render_pbr_anchor(
		t,
		&shadow_scene,
		&textures,
		white_dielectric,
		64,
		64,
		face_cam,
		true,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&with_shadows)
	without_shadows := render_pbr_anchor(
		t,
		&shadow_scene,
		&textures,
		white_dielectric,
		64,
		64,
		face_cam,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&without_shadows)
	changed := 0
	for y in 0 ..< 64 {
		for x in 0 ..< 64 {
			if with_shadows.depth[y * 64 + x] > 0 &&
			   with_shadows.color[y * 64 + x] != without_shadows.color[y * 64 + x] {
				changed += 1
				testing.expect(
					t,
					with_shadows.color[y * 64 + x] < without_shadows.color[y * 64 + x],
					"shadow must darken",
				)
			}
		}
	}
	testing.expect(t, changed > 20, "shadows must cover pixels")
	expect_tiled_matches_serial(
		t,
		&shadow_scene,
		&textures,
		white_dielectric,
		64,
		64,
		face_cam,
		true,
		.Pbr,
		&with_shadows,
	)
}

@(test)
test_emissive_factor_adds_red :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer tx.destroy(&texture)
	textures := tiled.Pbr_Scene_Textures {
		base = &texture,
	}
	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	glowing := plain
	glowing.emissive = {1, 0, 0}

	control := render_pbr_anchor(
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
	defer memory.framebuffer_destroy(&control)
	emissive_frame := render_pbr_anchor(
		t,
		&mesh,
		&textures,
		glowing,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&emissive_frame)

	control_pixel := control.color[32 * 64 + 32]
	emissive_pixel := emissive_frame.color[32 * 64 + 32]
	testing.expect(
		t,
		((emissive_pixel >> 16) & 0xFF) > ((control_pixel >> 16) & 0xFF),
		"emissive raises red channel",
	)
	testing.expect_value(t, (emissive_pixel >> 8) & 0xFF, (control_pixel >> 8) & 0xFF)
	testing.expect_value(t, emissive_pixel & 0xFF, control_pixel & 0xFF)
}

@(test)
test_occlusion_darkens_indirect :: proc(t: ^testing.T) {
	mesh := make_test_triangle({0, 0, 1})
	defer assets.mesh_destroy(&mesh)

	texture := make_pbr_test_texture(t, 0xFFFFFFFF, .Srgb)
	defer tx.destroy(&texture)
	occlusion := make_pbr_test_texture(t, 0xFF000000, .Encoded_Bytes)
	defer tx.destroy(&occlusion)

	plain := pbr.Material {
		base_color           = {1, 1, 1},
		perceptual_roughness = 0.9,
	}
	occluded := plain
	occluded.occlusion_strength = 1

	control := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture},
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&control)
	ao_frame := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture, occlusion = &occlusion},
		occluded,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&ao_frame)
	zero_frame := render_pbr_anchor(
		t,
		&mesh,
		&tiled.Pbr_Scene_Textures{base = &texture, occlusion = &occlusion},
		plain,
		64,
		64,
		PBR_ANCHOR_CAMERA,
		false,
		.Pbr,
	)
	defer memory.framebuffer_destroy(&zero_frame)

	control_pixel := control.color[32 * 64 + 32]
	ao_pixel := ao_frame.color[32 * 64 + 32]
	zero_pixel := zero_frame.color[32 * 64 + 32]
	testing.expect(
		t,
		((ao_pixel >> 8) & 0xFF) < ((control_pixel >> 8) & 0xFF),
		"occlusion darkens indirect green channel",
	)
	testing.expect_value(t, zero_pixel, control_pixel)
}
