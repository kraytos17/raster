package texture

import cm "core:math"
import "core:simd"
import "core:testing"
import "src:vmath"

@(private = "file")
numbered_map :: proc(
	t: ^testing.T,
	width, height: int,
	space: Color_Space,
) -> (
	Texture2D,
	Environment_Map,
) {
	pixels := make([]u32, width * height)
	defer delete(pixels)
	for &pixel, i in pixels {
		pixel = 0xFF000000 | u32(i) * 0x00101113
	}
	tex, err := init(width, height, pixels, .Tiled_4x4, space)
	testing.expect_value(t, err, Error.None)
	environment, environment_err := environment_map_init(&tex)
	testing.expect_value(t, environment_err, Error.None)
	return tex, environment
}

// Away from the border the map filters exactly like the texture it came from.
@(test)
test_environment_map_matches_its_texture_inside :: proc(t: ^testing.T) {
	for space in ([2]Color_Space{.Encoded_Bytes, .Srgb}) {
		tex, environment := numbered_map(t, 16, 16, space)
		defer destroy(&tex)
		defer environment_map_destroy(&environment)
		testing.expect_value(t, len(environment.levels), 5)
		for i in 0 ..< 400 {
			// Inside by half a texel of the coarser level, 4x4.
			u := 0.125 + 0.75 * f32(i % 20) / 19
			v := 0.125 + 0.75 * f32(i / 20) / 19
			for lod in ([]f32{0, 0.02, 0.4, 0.98, 1, 1.7}) {
				got := sample_environment(&environment, u, v, lod)
				testing.expect_value(t, got, sample_trilinear_rgb(&tex, u, v, lod))
			}
		}
	}
}

@(test)
test_environment_map_may_be_wider_than_high :: proc(t: ^testing.T) {
	tex, environment := numbered_map(t, 8, 4, .Encoded_Bytes)
	defer destroy(&tex)
	defer environment_map_destroy(&environment)
	for i in 0 ..< 100 {
		u := 0.125 + 0.75 * f32(i % 10) / 9
		v := 0.125 + 0.75 * f32(i / 10) / 9
		got := sample_environment(&environment, u, v, 0)
		testing.expect_value(t, got, sample_trilinear_rgb(&tex, u, v, 0))
	}
}

// An edge point and its mirror along that edge are the same direction, and no
// edge reads texels of the opposite one.
@(test)
test_environment_map_joins_mirrored_edges :: proc(t: ^testing.T) {
	for size in ([]int{4, 2, 1}) {
		tex, environment := numbered_map(t, size, size, .Encoded_Bytes)
		defer destroy(&tex)
		defer environment_map_destroy(&environment)
		look :: proc(environment: ^Environment_Map, u, v: f32) -> vmath.Vec3 {
			return sample_environment(environment, u, v, 0)
		}
		for step in 0 ..= 16 {
			along := f32(step) / 16
			for edge in ([]f32{0, 1}) {
				testing.expect_value(
					t,
					look(&environment, edge, along),
					look(&environment, edge, 1 - along),
				)
				testing.expect_value(
					t,
					look(&environment, along, edge),
					look(&environment, 1 - along, edge),
				)
			}
		}
		// All four corners are the same pole.
		pole := look(&environment, 0, 0)
		testing.expect_value(t, look(&environment, 1, 0), pole)
		testing.expect_value(t, look(&environment, 0, 1), pole)
		testing.expect_value(t, look(&environment, 1, 1), pole)
	}

	// Only the last column is set, so the left edge must stay black.
	tex, err := init(2, 2, []u32{0xFF000000, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF})
	testing.expect_value(t, err, Error.None)
	defer destroy(&tex)
	environment, environment_err := environment_map_init(&tex)
	testing.expect_value(t, environment_err, Error.None)
	defer environment_map_destroy(&environment)
	testing.expect_value(t, sample_environment(&environment, 0, 0.5, 0), vmath.Vec3{})
	testing.expect_value(t, sample_environment(&environment, 1, 0.5, 0), vmath.Vec3{1, 1, 1})
}

@(test)
test_environment_lookup_stays_inside_the_map :: proc(t: ^testing.T) {
	tex, environment := numbered_map(t, 4, 4, .Encoded_Bytes)
	defer destroy(&tex)
	defer environment_map_destroy(&environment)
	corner := sample_environment(&environment, 0, 0, 0)
	for bad in ([]f32{-3, cm.nan_f32(), cm.inf_f32(-1)}) {
		testing.expect_value(t, sample_environment(&environment, bad, bad, 0), corner)
	}
	far := sample_environment(&environment, 1, 1, 0)
	testing.expect_value(t, sample_environment(&environment, cm.inf_f32(1), 7, 0), far)

	lods := [4]f32{0, 0.5, 1, 9}
	u, v := [4]f32{0.1, 0.4, 0.9, 1}, [4]f32{0.7, 0.2, 0, 0.5}
	quad := sample_environment_quad4(&environment, u, v, lods)
	// The same four and their mirror images, at the finest level.
	wide_u, wide_v: [8]f32
	for lane in 0 ..< 4 {
		wide_u[lane], wide_v[lane] = u[lane], v[lane]
		wide_u[lane + 4], wide_v[lane + 4] = 1 - u[lane], 1 - v[lane]
	}
	wide_lods := [8]f32{0, 0.5, 1, 9, 1.5, 1, 0, 0.3}
	base := sample_environment_base8(
		&environment,
		simd.from_array(wide_u),
		simd.from_array(wide_v),
	)
	mixed := sample_environment8(
		&environment,
		simd.from_array(wide_u),
		simd.from_array(wide_v),
		simd.from_array(wide_lods),
	)
	for lane in 0 ..< 8 {
		for lookup in ([]struct {
				colors: Rgb8,
				lod:    f32,
			}{{base, 0}, {mixed, wide_lods[lane]}}) {
			got: vmath.Vec3
			for channel, c in lookup.colors {
				got[c] = simd.to_array(channel)[lane]
			}
			want := sample_environment(&environment, wide_u[lane], wide_v[lane], lookup.lod)
			testing.expect_value(t, got, want)
		}
	}
	for color, lane in quad {
		testing.expect_value(
			t,
			color,
			sample_environment(&environment, u[lane], v[lane], lods[lane]),
		)
	}
}
