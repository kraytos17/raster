package color

import cm "core:math"
import "core:simd"
import "core:testing"

@(test)
test_encode_srgb_byte_matches_reference :: proc(t: ^testing.T) {
	mismatches := 0
	check :: proc(x: f32, mismatches: ^int) {
		want := encode_reference(x)
		if encode_byte(x) != want {
			mismatches^ += 1
		}
		// The other lanes hold different bytes.
		lanes := simd.to_array(encode_lanes(simd.f32x4{0.2, x, 1, x}))
		if x == x && lanes != {124, f32(want), 255, f32(want)} {
			mismatches^ += 1
		}
	}
	for b in 1 ..< 256 {
		// The smallest input encoding to at least `b`.
		edge, high := u32(0), u32(0x3F800000)
		for edge < high {
			middle := (edge + high) / 2
			if encode_reference(transmute(f32)middle) >= u32(b) {
				high = middle
			} else {
				edge = middle + 1
			}
		}
		check(transmute(f32)edge, &mismatches)
		check(transmute(f32)(edge - 1), &mismatches)
	}
	for bits := u32(0); bits <= 0x3F800000; bits += 4096 {
		check(transmute(f32)bits, &mismatches)
	}
	for x in ([]f32{1, -1, -0.0, 2, cm.inf_f32(1), cm.inf_f32(-1), cm.nan_f32()}) {
		check(x, &mismatches)
	}
	testing.expect_value(t, mismatches, 0)
}

@(test)
test_encode_lanes_maps_nan_to_zero :: proc(t: ^testing.T) {
	nan := cm.nan_f32()
	got := simd.to_array(encode_lanes(simd.f32x4{nan, 1, nan, 0}))
	testing.expect_value(t, got, [4]f32{0, 255, 0, 0})
}

@(test)
test_every_byte_round_trips_through_linear :: proc(t: ^testing.T) {
	for b in 0 ..< u32(256) {
		linear := byte_to_linear(b)
		testing.expectf(t, encode_byte(linear) == b, "byte %d: %d", b, encode_byte(linear))
		if b > 0 {
			testing.expectf(t, linear > byte_to_linear(b - 1), "not increasing at %d", b)
		}
	}
	// Both ends are exact, and mid grey is darker in light than in code.
	testing.expect_value(t, byte_to_linear(0), f32(0))
	testing.expect_value(t, byte_to_linear(255), f32(1))
	testing.expect(t, abs(byte_to_linear(128) - 0.21586) < 1e-5, "mid grey")
}

@(test)
test_transfer_functions_clamp_out_of_range_input :: proc(t: ^testing.T) {
	for c in ([][2]f32{{-1, 0}, {0, 0}, {1, 1}, {7, 1}}) {
		testing.expectf(t, to_linear(c.x) == c.y, "to_linear(%v)", c.x)
		testing.expectf(t, from_linear(c.x) == c.y, "from_linear(%v)", c.x)
	}
}

// Channels come in B, G, R, A order and each rounds half up.
@(test)
test_pack_orders_and_rounds_channels :: proc(t: ^testing.T) {
	testing.expect_value(t, pack({1, 2, 3, 4}), u32(0x04030201))
	testing.expect_value(t, pack({0.49, 0.5, 254.5, 255}), u32(0xFFFF0100))
}
