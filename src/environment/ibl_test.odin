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
	testing.expect_value(t, len(env.backdrop.levels), 0)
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
		{IRRADIANCE + "diffuse pbr_env.tga\n", .MalformedMaterial},
		{IRRADIANCE + "specular_mip /abs.tga\n", .InvalidMaterialPath},
		{IRRADIANCE + "specular_mip absent.tga\n", .FileNotFound},
		{IRRADIANCE + "specular_mip pbr_env.ibl\n", .UnsupportedFormat},
		// Chains that stop early, or go on past 1x1.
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
