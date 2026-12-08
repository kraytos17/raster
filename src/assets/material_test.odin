package assets

import "core:testing"
import "src:memory"
import "src:pbr"
import "src:vmath"

// Ports tests/test_material_loader.cpp, except the serial/tiled scene parity
// case (needs the PBR scene shader, a later M5 step).

@(test)
test_material_sidecar_loads_factors_and_textures :: proc(t: ^testing.T) {
	material, err := load_pbr_material("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, err, Asset_Error.None)
	defer loaded_pbr_material_destroy(&material)
	if err != .None {
		return
	}

	testing.expect_value(t, material.factors.base_color, vmath.Vec3f{1, 1, 1})
	testing.expect_value(t, material.factors.metallic, f32(0))
	testing.expect_value(t, material.factors.perceptual_roughness, f32(0.65))
	testing.expect(t, material.has_base_color_texture, "base color texture present")
	testing.expect(t, material.has_metallic_roughness_texture, "mr texture present")
	testing.expect_value(
		t,
		material.base_color_texture.color_space,
		memory.Texture_Color_Space.Srgb,
	)
	testing.expect_value(
		t,
		material.metallic_roughness_texture.color_space,
		memory.Texture_Color_Space.Encoded_Bytes,
	)
}

@(test)
test_material_sidecar_defaults_leave_textures_absent :: proc(t: ^testing.T) {
	material, err := load_pbr_material_buffer("# factors use Material defaults\n", "assets")
	testing.expect_value(t, err, Asset_Error.None)
	defer loaded_pbr_material_destroy(&material)

	testing.expect_value(t, material.factors.base_color, vmath.Vec3f{1, 1, 1})
	testing.expect_value(t, material.factors.metallic, f32(0))
	testing.expect_value(t, material.factors.perceptual_roughness, f32(1))
	testing.expect_value(t, material.factors.env_specular_scale, f32(0))
	testing.expect(t, !material.has_base_color_texture, "no base texture")
	testing.expect(t, !material.has_metallic_roughness_texture, "no mr texture")
	testing.expect(t, !material.has_normal_map_texture, "no normal map")
	testing.expect(t, !material.has_environment, "no environment")

	factors_only, factors_err := load_pbr_material_buffer("metallic 0.4\n", "assets")
	testing.expect_value(t, factors_err, Asset_Error.None)
	defer loaded_pbr_material_destroy(&factors_only)
	testing.expect_value(t, factors_only.factors.metallic, f32(0.4))
	testing.expect(t, !factors_only.has_base_color_texture, "still no base texture")
}

@(test)
test_material_buffer_resolves_sibling_texture_paths :: proc(t: ^testing.T) {
	source :=
		"base_color_texture ../textures/pbr_base.tga\n" +
		"metallic_roughness_texture ../textures/pbr_mr.tga\n" +
		"normal_map_texture ../textures/pbr_normal.tga\n" +
		"ibl_manifest ../textures/pbr_env.ibl\n" +
		"env_specular 0.7\n"
	material, err := load_pbr_material_buffer(source, "assets/materials")
	testing.expect_value(t, err, Asset_Error.None)
	defer loaded_pbr_material_destroy(&material)
	if err != .None {
		return
	}

	testing.expect(t, material.has_base_color_texture, "base")
	testing.expect(t, material.has_metallic_roughness_texture, "mr")
	testing.expect(t, material.has_normal_map_texture, "normal")
	testing.expect_value(
		t,
		material.normal_map_texture.color_space,
		memory.Texture_Color_Space.Encoded_Bytes,
	)
	testing.expect(t, material.has_environment, "environment present")

	env := material.environment
	testing.expect_value(t, len(env.irradiance.levels), 5)
	testing.expect_value(t, env.irradiance.levels[0].width, 16)
	testing.expect_value(t, len(env.specular.levels), 7)
	widths := [7]int{64, 32, 16, 8, 4, 2, 1}
	for width, level in widths {
		testing.expect_value(t, env.specular.levels[level].width, width)
	}
	testing.expect_value(t, material.factors.env_specular_scale, f32(0.7))
}

@(test)
test_material_sidecar_rejects_malformed_and_absolute_paths :: proc(t: ^testing.T) {
	_, malformed := load_pbr_material_buffer("metallic 0.3 extra\n", "assets")
	testing.expect_value(t, malformed, Asset_Error.MalformedMaterial)

	_, traversal := load_pbr_material_buffer(
		"base_color_texture /secret.tga\n",
		"assets/materials",
	)
	testing.expect_value(t, traversal, Asset_Error.InvalidMaterialPath)

	env, incomplete := load_ibl_environment_buffer(
		"irradiance ../textures/pbr_env_irradiance.tga\nspecular_mip ../textures/pbr_env_specular_0.tga\n",
		"assets/materials",
	)
	testing.expect_value(t, incomplete, Asset_Error.MalformedMaterial)
	ibl_environment_destroy(&env)
}

@(test)
test_loaded_textures_use_srgb_only_for_base_color :: proc(t: ^testing.T) {
	material, err := load_pbr_material("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, err, Asset_Error.None)
	defer loaded_pbr_material_destroy(&material)
	if err != .None {
		return
	}

	testing.expect_value(
		t,
		material.base_color_texture.color_space,
		memory.Texture_Color_Space.Srgb,
	)
	testing.expect_value(
		t,
		material.metallic_roughness_texture.color_space,
		memory.Texture_Color_Space.Encoded_Bytes,
	)
	testing.expect_value(t, material.base_color_texture.levels[0].width, 2)
	testing.expect_value(t, material.metallic_roughness_texture.levels[0].width, 2)
	testing.expect(t, material.has_environment, "environment present")
	testing.expect_value(t, material.environment.irradiance.levels[0].width, 16)
	testing.expect_value(t, len(material.environment.specular.levels), 7)
	testing.expect_value(t, material.environment.specular.levels[0].width, 64)
	testing.expect_value(t, material.environment.specular.levels[6].width, 1)
}

@(test)
test_authored_chain_rejects_invalid_shapes :: proc(t: ^testing.T) {
	pixel := []u32{0xFF000000}
	pair := []u32{0, 0, 0, 0}
	half := []u32{0}

	// Valid 2x2 -> 1x1 chain.
	valid := [2]memory.Authored_Image {
		{width = 2, height = 2, pixels = pair},
		{width = 1, height = 1, pixels = half},
	}
	ok, ok_err := memory.texture_init_authored(valid[:])
	testing.expect_value(t, ok_err, memory.Texture_Error.None)
	testing.expect_value(t, len(ok.levels), 2)
	memory.texture_destroy(&ok)

	// A lone 2x2 is complete (it halves to 1x1, as in the C++ check); a chain
	// that ends at 4x4 leaves 2x2 unmerged and is incomplete.
	lone := [1]memory.Authored_Image{{width = 2, height = 2, pixels = pair}}
	lone_tex, lone_err := memory.texture_init_authored(lone[:])
	testing.expect_value(t, lone_err, memory.Texture_Error.None)
	memory.texture_destroy(&lone_tex)

	quad := make([]u32, 16)
	defer delete(quad)
	incomplete := [1]memory.Authored_Image{{width = 4, height = 4, pixels = quad}}
	_, incomplete_err := memory.texture_init_authored(incomplete[:])
	testing.expect_value(t, incomplete_err, memory.Texture_Error.Authored_Chain_Incomplete)

	// Trailing level after 1x1.
	trailing := [2]memory.Authored_Image {
		{width = 1, height = 1, pixels = pixel},
		{width = 1, height = 1, pixels = pixel},
	}
	_, trailing_err := memory.texture_init_authored(trailing[:])
	testing.expect_value(t, trailing_err, memory.Texture_Error.Authored_Trailing_Levels)

	// Pixel count mismatch.
	bad := [1]memory.Authored_Image{{width = 2, height = 2, pixels = pixel}}
	_, bad_err := memory.texture_init_authored(bad[:])
	testing.expect_value(t, bad_err, memory.Texture_Error.Authored_Dimensions)

	_, empty_err := memory.texture_init_authored({})
	testing.expect_value(t, empty_err, memory.Texture_Error.Authored_Chain_Empty)
}

@(test)
test_material_descriptor_rejects_bad_factors :: proc(t: ^testing.T) {
	_, nan_err := load_pbr_material_buffer("metallic nan\n", "assets")
	testing.expect_value(t, nan_err, Asset_Error.MalformedMaterial)
	_, base_err := load_pbr_material_buffer("base_color 0 1\n", "assets")
	testing.expect_value(t, base_err, Asset_Error.MalformedMaterial)
	_, unknown_err := load_pbr_material_buffer("unknown 1\n", "assets")
	testing.expect_value(t, unknown_err, Asset_Error.MalformedMaterial)
	_, empty_err := load_pbr_material_buffer("", "assets")
	testing.expect_value(t, empty_err, Asset_Error.MalformedMaterial)
	_ = pbr.material_default
}
