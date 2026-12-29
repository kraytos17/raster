package panorama

import "core:math"
import "core:math/linalg"
import "core:testing"
import "src:asset"
import environments "src:environment"
import "src:vmath"

@(private = "file")
directions := [][3]f64 {
	{1, 0, 0},
	{-1, 0, 0},
	{0, 1, 0},
	{0, -1, 0},
	{0, 0, 1},
	{0, 0, -1},
	{1, 2, 3},
	{-3, 1, -2},
	{0.1, -0.2, -0.97},
}

@(test)
test_octahedral_mapping_round_trips :: proc(t: ^testing.T) {
	for d in directions {
		u, v := vmath.octahedral_uv(d)
		testing.expectf(t, u >= 0 && u <= 1 && v >= 0 && v <= 1, "%v: uv %v %v", d, u, v)
		got := vmath.octahedral_decode(u, v)
		want := normalize_or_zero(d)
		testing.expectf(t, linalg.length(got - want) < 1e-9, "%v came back %v", d, got)
	}
	testing.expect_value(t, normalize_or_zero({}), [3]f64{})
}

// Light the same from everywhere comes out unchanged, whatever the roughness.
@(test)
test_convolutions_keep_a_constant_surrounding :: proc(t: ^testing.T) {
	constant :: proc(data: rawptr, direction: [3]f64, cone: f64) -> [3]f64 {
		return (^[3]f64)(data)^
	}
	light := [3]f64{0.25, 1, 4}
	for d in directions {
		n := normalize_or_zero(d)
		got := diffuse_irradiance(n, constant, &light)
		testing.expectf(t, linalg.length(got - light) < 1e-9, "irradiance %v", got)
		for roughness in ([]f64{0, 0.25, 1}) {
			got = prefiltered_specular(n, roughness, constant, &light)
			testing.expectf(t, linalg.length(got - light) < 1e-9, "specular %v", got)
		}
	}
}

// Light from one hemisphere: a surface facing it gets all of it, one facing away
// none, one side-on half; a rougher reflection spreads further.
@(test)
test_convolutions_weigh_the_hemisphere :: proc(t: ^testing.T) {
	sky :: proc(data: rawptr, direction: [3]f64, cone: f64) -> [3]f64 {
		return 1 if direction.y > 0 else 0
	}
	testing.expect_value(t, diffuse_irradiance({0, 1, 0}, sky, nil).x, 1)
	testing.expect_value(t, diffuse_irradiance({0, -1, 0}, sky, nil).x, 0)
	side := diffuse_irradiance({1, 0, 0}, sky, nil).x
	testing.expectf(t, math.abs(side - 0.5) < 0.05, "side %v", side)

	above := normalize_or_zero({1, 0.3, 0})
	testing.expect_value(t, prefiltered_specular(above, 0, sky, nil).x, 1)
	sharp := prefiltered_specular(above, 0.1, sky, nil).x
	rough := prefiltered_specular(above, 1, sky, nil).x
	testing.expectf(t, sharp > 0.99, "sharp %v", sharp)
	testing.expectf(t, rough > 0.5 && rough < 0.9, "rough %v", rough)
}

// Float levels keep values above 1 and are bordered like any other map.
@(test)
test_float_maps_keep_their_range :: proc(t: ^testing.T) {
	texels := [4][4]f32{{100, 0, 0, 0}, {0, 200, 0, 0}, {0, 0, 300, 0}, {5, 5, 5, 0}}
	coarse := [1][4]f32{{7, 8, 9, 0}}
	environment, err := environments.init_floats({{2, 2, texels[:]}, {1, 1, coarse[:]}})
	testing.expect_value(t, err, asset.Error.None)
	defer environments.destroy(&environment)

	for texel, i in texels {
		got := environments.sample(
			&environment,
			0.25 + 0.5 * f32(i % 2),
			0.25 + 0.5 * f32(i / 2),
			0,
		)
		testing.expect_value(t, got, vmath.Vec3{texel.r, texel.g, texel.b})
	}
	testing.expect_value(t, environments.sample(&environment, 0.3, 0.8, 1), vmath.Vec3{7, 8, 9})
	// An edge is shared with its mirror image.
	testing.expect_value(
		t,
		environments.sample(&environment, 0, 0.25, 0),
		environments.sample(&environment, 0, 0.75, 0),
	)
}
