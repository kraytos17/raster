package environment

import "core:testing"
import "src:asset"

@(private = "file")
IRRADIANCE :: "irradiance pbr_env_irradiance.tga\n"

@(private = "file")
MIP_4 :: "specular_mip pbr_env_specular_4.tga\n"

@(private = "file")
MIP_5 :: "specular_mip pbr_env_specular_5.tga\n"

@(private = "file")
MIP_6 :: "specular_mip pbr_env_specular_6.tga\n"

@(test)
test_ibl_manifest_loads_a_specular_chain :: proc(t: ^testing.T) {
	env, err := load_buffer("# comment\n" + IRRADIANCE + MIP_5 + MIP_6, "assets/textures")
	testing.expect_value(t, err, asset.Error.None)
	defer destroy_ibl(&env)
	testing.expect_value(t, len(env.irradiance.levels), 5)
	testing.expect_value(t, len(env.specular.levels), 2)
	testing.expect_value(t, len(env.backdrop.texels), 0)
}

@(private = "file")
STUDIO :: "irradiance studio_irradiance.hdr\n"

@(private = "file")
STUDIO_LAST :: "specular_mip studio_specular_7.hdr\n"

// The studio has light that a TGA could not hold, and is the darker for it elsewhere.
@(test)
test_studio_maps_hold_bright_light :: proc(t: ^testing.T) {
	env, err := load("assets/textures/studio.ibl")
	testing.expect_value(t, err, asset.Error.None)
	defer destroy_ibl(&env)
	testing.expect_value(t, len(env.irradiance.levels), 1)
	testing.expect_value(t, len(env.specular.levels), 8)
	brightest, dark := f32(0), 0
	for texel in env.specular.texels {
		brightest = max(brightest, texel.g)
		dark += int(texel.g < 0.2)
	}
	testing.expectf(t, brightest > 3, "brightest %v", brightest)
	testing.expect(t, dark > len(env.specular.texels) / 3, "mostly dark")
}

// Every failure returns nothing and leaves nothing allocated.
@(test)
test_ibl_manifest_rejects_bad_input :: proc(t: ^testing.T) {
	cases := []struct {
		source: string,
		want:   asset.Error,
	} {
		{"", .MalformedMaterial},
		{IRRADIANCE, .MalformedMaterial},
		{MIP_6, .MalformedMaterial},
		{IRRADIANCE + IRRADIANCE + MIP_6, .MalformedMaterial},
		{IRRADIANCE + "specular_mip\n", .MalformedMaterial},
		{IRRADIANCE + "specular_mip a b\n", .MalformedMaterial},
		{IRRADIANCE + "diffuse pbr_env_irradiance.tga\n", .MalformedMaterial},
		{IRRADIANCE + "specular_mip /abs.tga\n", .InvalidMaterialPath},
		{IRRADIANCE + "specular_mip absent.tga\n", .FileNotFound},
		{IRRADIANCE + "specular_mip pbr_env.ibl\n", .UnsupportedFormat},
		// Chains that stop early, or go on past 1x1, or mix kinds of images.
		{STUDIO + "specular_mip studio_specular_6.hdr\n", .MalformedMaterial},
		{STUDIO + STUDIO_LAST + STUDIO_LAST, .MalformedMaterial},
		{STUDIO + MIP_6, .MalformedImage},
		{IRRADIANCE + MIP_4, .MalformedMaterial},
		{IRRADIANCE + MIP_6 + MIP_6, .MalformedMaterial},
	}
	for c in cases {
		env, err := load_buffer(c.source, "assets/textures")
		testing.expectf(t, err == c.want, "%q: %v, want %v", c.source, err, c.want)
		testing.expect(t, env.irradiance.texels == nil && env.specular.texels == nil, "partial")
		destroy_ibl(&env)
	}
	_, err := load("assets/textures/absent.ibl")
	testing.expect_value(t, err, asset.Error.FileNotFound)
}
