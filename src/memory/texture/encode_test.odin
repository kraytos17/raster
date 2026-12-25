package texture

import cm "core:math"
import "core:simd"
import "core:testing"

@(test)
test_encode_srgb_byte_matches_reference :: proc(t: ^testing.T) {
	mismatches := 0
	check :: proc(x: f32, mismatches: ^int) {
		want := encode_srgb_reference(x)
		if encode_srgb_byte(x) != want {
			mismatches^ += 1
		}
		// The other lanes hold different bytes.
		lanes := simd.to_array(encode_srgb_lanes(simd.f32x4{0.2, x, 1, x}))
		if x == x && lanes != {124, f32(want), 255, f32(want)} {
			mismatches^ += 1
		}
	}
	for b in 1 ..< 256 {
		// The smallest input encoding to at least `b`.
		edge, high := u32(0), u32(0x3F800000)
		for edge < high {
			middle := (edge + high) / 2
			if encode_srgb_reference(transmute(f32)middle) >= u32(b) {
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
