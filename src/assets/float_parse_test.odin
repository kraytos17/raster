package assets

import "core:strconv"
import "core:testing"

// Differential gate against correctly-rounded IEEE parsing (reference bits
// produced by an independent implementation). If parsing ever deviates on
// these, every asset float (materials, OBJs) drifts.
@(test)
test_parse_f32_matches_correct_rounding :: proc(t: ^testing.T) {
	strings := []string {
		"0.65",
		"0.5",
		"1.0",
		"0.1",
		"0.3",
		"2.0",
		"0.0000001",
		"100000",
		"-0.5",
		"3.14159",
		"0.0425",
		"16777216.0",
	}
	expected := []u32 {
		0x3F266666,
		0x3F000000,
		0x3F800000,
		0x3DCCCCCD,
		0x3E99999A,
		0x40000000,
		0x33D6BF95,
		0x47C35000,
		0xBF000000,
		0x40490FD0,
		0x3D2E147B,
		0x4B800000,
	}
	for s, i in strings {
		v, ok := strconv.parse_f32(s)
		testing.expect(t, ok, "parse ok")
		testing.expect_value(t, transmute(u32)v, expected[i])
	}
	_, ok := strconv.parse_f32("nope")
	testing.expect(t, !ok, "reject garbage")
	_, ok = strconv.parse_f32("")
	testing.expect(t, !ok, "reject empty")
}
