package material

import "core:testing"
import "src:asset"
import "src:pbr"
import "src:texture"
import "src:vmath"

// Paths resolve from the descriptor's directory, and only the base colour is
// decoded as sRGB.
@(test)
test_material_sidecar_loads_factors_and_textures :: proc(t: ^testing.T) {
	material, err := load("assets/materials/pbr_demo.rmat")
	testing.expect_value(t, err, asset.Error.None)
	defer destroy(&material)
	if err != .None {
		return
	}

	testing.expect_value(t, material.factors.base_color, vmath.Vec3{1, 1, 1})
	testing.expect_value(t, material.factors.metallic, f32(0))
	testing.expect_value(t, material.factors.perceptual_roughness, f32(0.65))
	testing.expect_value(t, material.factors.env_specular_scale, f32(1))

	testing.expect(t, .Base_Color in material.present, "base color texture")
	testing.expect(t, .Metallic_Roughness in material.present, "metallic-roughness texture")
	testing.expect(t, .Normal in material.present, "normal map")
	testing.expect_value(t, material.textures[.Base_Color].color_space, texture.Color_Space.Srgb)
	for linear in ([]^texture.Texture{&material.textures[.Metallic_Roughness], &material.textures[.Normal]}) {
		testing.expect_value(t, linear.color_space, texture.Color_Space.Encoded_Bytes)
	}

	testing.expect(t, material.has_environment, "environment")
	testing.expect_value(t, len(material.environment.irradiance.levels), 5)
	testing.expect_value(t, len(material.environment.specular.levels), 7)
}

@(test)
test_material_buffer_reads_coats_and_packed_maps :: proc(t: ^testing.T) {
	SOURCE :: "clearcoat 0.8\nclearcoat_roughness 0.1\ntiling 3\narm_texture ../textures/pbr_mr.tga\n"
	coated, err := load_buffer(SOURCE, "assets/materials")
	testing.expect_value(t, err, asset.Error.None)
	defer destroy(&coated)
	testing.expect_value(t, coated.factors.clearcoat, f32(0.8))
	testing.expect_value(t, coated.factors.clearcoat_roughness, f32(0.1))
	testing.expect_value(t, coated.tiling, f32(3))
	testing.expect(t, .Metallic_Roughness in coated.present, "roughness and metalness")
	testing.expect(t, coated.occlusion_in_metallic_roughness, "occlusion")
	testing.expect_value(t, coated.factors.occlusion_strength, f32(1))
}

// What the descriptor does not name keeps the default; factors are clamped to
// 0..1.
@(test)
test_material_buffer_changes_only_what_it_names :: proc(t: ^testing.T) {
	empty, err := load_buffer("# nothing\n", "assets")
	testing.expect_value(t, err, asset.Error.None)
	defer destroy(&empty)
	testing.expect(t, empty.factors == pbr.material_default(), "default factors")
	testing.expect(t, .Base_Color not_in empty.present, "no base texture")
	testing.expect(t, .Metallic_Roughness not_in empty.present, "no mr texture")
	testing.expect(t, .Normal not_in empty.present, "no normal map")
	testing.expect(t, !empty.has_environment, "no environment")

	named, named_err := load_buffer(
		"base_color 2 0.5 -1\nmetallic 0.4\nroughness 7\nenv_specular 0.7\n",
		"assets",
	)
	testing.expect_value(t, named_err, asset.Error.None)
	defer destroy(&named)
	want := pbr.material_default()
	want.base_color = {1, 0.5, 0}
	want.metallic = 0.4
	want.perceptual_roughness = 1
	want.env_specular_scale = 0.7
	testing.expect(t, named.factors == want, "named factors")

	over, over_err := load_buffer("env_specular 9\nmetallic -1\n", "assets")
	testing.expect_value(t, over_err, asset.Error.None)
	defer destroy(&over)
	testing.expect_value(t, over.factors.env_specular_scale, f32(1))
	testing.expect_value(t, over.factors.metallic, f32(0))
}

// Every failure returns nothing, releasing whatever earlier lines had loaded.
@(test)
test_material_buffer_rejects_bad_input :: proc(t: ^testing.T) {
	LOADED ::
		"base_color_texture ../textures/pbr_base.tga\n" + "ibl_manifest ../textures/pbr_env.ibl\n"
	cases := []struct {
		source: string,
		want:   asset.Error,
	} {
		{"", .MalformedMaterial},
		{"metallic\n", .MalformedMaterial},
		{"metallic nan\n", .MalformedMaterial},
		{"metallic 0.3 extra\n", .MalformedMaterial},
		{"roughness x\n", .MalformedMaterial},
		{"env_specular inf\n", .MalformedMaterial},
		{"base_color 0 1\n", .MalformedMaterial},
		{"base_color 0 1 x\n", .MalformedMaterial},
		{"base_color 0 1 1 1\n", .MalformedMaterial},
		{"base_color_texture a b\n", .MalformedMaterial},
		{"unknown 1\n", .MalformedMaterial},
		{"base_color_texture /secret.tga\n", .InvalidMaterialPath},
		{"normal_map_texture absent.tga\n", .FileNotFound},
		{"ibl_manifest absent.ibl\n", .FileNotFound},
		{LOADED + "unknown 1\n", .MalformedMaterial},
		{LOADED + "ibl_manifest ../textures/pbr_env.ibl\n", .MalformedMaterial},
		{LOADED + "normal_map_texture absent.tga\n", .FileNotFound},
	}
	for c in cases {
		material, err := load_buffer(c.source, "assets/materials")
		testing.expectf(t, err == c.want, "%q: %v, want %v", c.source, err, c.want)
		testing.expect(t, material.arena == nil && !material.has_environment, "partial")
		if err == .None {
			destroy(&material)
		}
	}

	_, missing := load("assets/materials/absent.rmat")
	testing.expect_value(t, missing, asset.Error.FileReadFailed)
}

@(test)
test_authored_chain_rejects_invalid_shapes :: proc(t: ^testing.T) {
	texels: [16]u32
	image :: proc(texels: []u32, size, count: int) -> texture.Authored_Image {
		return {width = size, height = size, pixels = texels[:count]}
	}
	cases := []struct {
		name:  string,
		chain: []texture.Authored_Image,
		want:  texture.Error,
	} {
		{"2x2 and 1x1", {image(texels[:], 2, 4), image(texels[:], 1, 1)}, .None},
		{"a lone 2x2 halves to 1x1", {image(texels[:], 2, 4)}, .None},
		{"a lone 4x4 leaves 2x2 unmerged", {image(texels[:], 4, 16)}, .Authored_Chain_Incomplete},
		{
			"a level after 1x1",
			{image(texels[:], 1, 1), image(texels[:], 1, 1)},
			.Authored_Trailing_Levels,
		},
		{"too few pixels", {image(texels[:], 2, 1)}, .Authored_Dimensions},
		{"no levels", {}, .Authored_Chain_Empty},
	}
	for c in cases {
		tex, err := texture.init_authored(c.chain)
		testing.expectf(t, err == c.want, "%s: %v", c.name, err)
		if err == .None {
			testing.expect_value(t, len(tex.levels), len(c.chain))
			texture.destroy(&tex)
		}
	}
}
