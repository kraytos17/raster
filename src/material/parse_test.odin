package material

import "core:testing"
import "src:vmath"

@(test)
test_material_descriptor_parses_and_rejects :: proc(t: ^testing.T) {
	good := "# dielectric\nbase_color 1.0 0.5 0.25\nmetallic 0.2\nroughness 0.6\nclearcoat 0.8\nclearcoat_roughness 0.3\n"
	material, err := parse(good)
	testing.expect_value(t, err, Parse_Error.None)
	testing.expect_value(t, material.base_color, vmath.Vec3{1, 0.5, 0.25})
	testing.expect_value(t, material.metallic, f32(0.2))
	testing.expect_value(t, material.perceptual_roughness, f32(0.6))
	testing.expect_value(t, material.clearcoat, f32(0.8))
	testing.expect_value(t, material.clearcoat_roughness, f32(0.3))

	clamped, clamped_err := parse(
		"clearcoat 1.5\nclearcoat_roughness -0.5\nroughness 2.0\n",
	)
	testing.expect_value(t, clamped_err, Parse_Error.None)
	testing.expect_value(t, clamped.clearcoat, f32(1))
	testing.expect_value(t, clamped.clearcoat_roughness, f32(0))
	testing.expect_value(t, clamped.perceptual_roughness, f32(1))

	uncoated, uncoated_err := parse("roughness 0.6\n")
	testing.expect_value(t, uncoated_err, Parse_Error.None)
	testing.expect_value(t, uncoated.clearcoat, f32(0))
	testing.expect_value(t, uncoated.clearcoat_roughness, f32(0))

	bad := [?]string {
		"metallic nope\n",
		"clearcoat nope\n",
		"clearcoat 1 2\n",
		"metallic nan\n",
		"roughness inf\n",
		"base_color 0 1 nan\n",
		"base_color 0 1\n",
		"base_color 0 1 2 3\n",
		"unknown 1\n",
		"metallic +0.5\n",
	}
	for source in bad {
		_, bad_err := parse(source)
		testing.expectf(
			t,
			bad_err == .Malformed,
			"expected malformed for %q, got %v",
			source,
			bad_err,
		)
	}
	_, empty_err := parse("")
	testing.expect_value(t, empty_err, Parse_Error.Empty)
}
