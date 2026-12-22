package texture

import cm "core:math"
import "core:testing"

@(test)
test_encode_srgb_byte_matches_reference :: proc(t: ^testing.T) {
	mismatches := 0
	check :: proc(x: f32, mismatches: ^int) {
		if encode_srgb_byte(x) != encode_srgb_reference(x) {
			mismatches^ += 1
		}
	}
	for b in 1 ..< 256 {
		edge := transmute(u32)srgb_thresholds[b]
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
