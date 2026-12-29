package meshopt

// Fixtures below come from the reference encoder (meshoptimizer 1.3.0,
// version 0 streams); expected outputs from its reference decoder.

import "core:testing"

@(private = "file")
expect_decode :: proc(
	t: ^testing.T,
	encoded, expected: []byte,
	stride: int,
	mode: Mode,
	loc := #caller_location,
) {
	out := make([]byte, len(expected))
	defer delete(out)
	ok := Decode(out, encoded, len(expected) / stride, stride, mode, .None)
	testing.expect(t, ok, "decode failed", loc = loc)
	differing := 0
	for value, i in out {
		differing += 1 if value != expected[i] else 0
	}
	testing.expect_value(t, differing, 0, loc = loc)
}

// Constant, slowly changing, stepping and noisy byte columns, so every group
// mode occurs across two attribute blocks. Mirrors the fixture generator.
@(private = "file")
attribute_pattern :: proc(element, column: int) -> byte {
	switch {
	case column < 4:
		return byte(7 + column)
	case column < 8:
		return byte((element >> 1) + column)
	case column < 12:
		return byte(element * 5 + column)
	}
	return byte((u32(element * 16 + column) * 2654435761) >> 24)
}

@(test)
test_meshopt_attributes :: proc(t: ^testing.T) {
	expect_decode(t, fx_small_enc[:], fx_small_dec[:], 4, .Attributes)

	expected := make([]byte, 300 * 16)
	defer delete(expected)
	for &value, i in expected {
		value = attribute_pattern(i / 16, i % 16)
	}
	expect_decode(t, fx_large_enc[:], expected, 16, .Attributes)
}

@(test)
test_meshopt_index_modes :: proc(t: ^testing.T) {
	expect_decode(t, fx_tri2_enc[:], fx_tri2_dec[:], 2, .Triangles)
	expect_decode(t, fx_tri4_enc[:], fx_tri4_dec[:], 4, .Triangles)
	expect_decode(t, fx_idx_enc[:], fx_idx_dec[:], 4, .Indices)
}

// Filtered output may differ from the reference by one unit per integer
// component.
@(private = "file")
expect_filtered :: proc(
	t: ^testing.T,
	encoded, expected: []byte,
	stride, component: int,
	filter: Filter,
	loc := #caller_location,
) {
	out := make([]byte, len(expected))
	defer delete(out)
	ok := Decode(out, encoded, len(expected) / stride, stride, .Attributes, filter)
	testing.expect(t, ok, "decode failed", loc = loc)
	for at := 0; at < len(out); at += component {
		got, want: int
		if component == 1 {
			got, want = int(i8(out[at])), int(i8(expected[at]))
		} else {
			got = int(i16(u16(out[at]) | u16(out[at + 1]) << 8))
			want = int(i16(u16(expected[at]) | u16(expected[at + 1]) << 8))
		}
		testing.expectf(t, abs(got - want) <= 1, "byte %d: %d != %d", at, got, want, loc = loc)
	}
}

@(test)
test_meshopt_filters :: proc(t: ^testing.T) {
	expect_filtered(t, fx_oct4_enc[:], fx_oct4_dec[:], 4, 1, .Octahedral)
	expect_filtered(t, fx_oct8_enc[:], fx_oct8_dec[:], 8, 2, .Octahedral)
	expect_filtered(t, fx_quat_enc[:], fx_quat_dec[:], 8, 2, .Quaternion)

	out := make([]byte, len(fx_exp_dec))
	defer delete(out)
	testing.expect(t, Decode(out, fx_exp_enc[:], 4, 8, .Attributes, .Exponential))
	differing := 0
	for value, i in out {
		differing += 1 if value != fx_exp_dec[i] else 0
	}
	testing.expect_value(t, differing, 0)
}

@(test)
test_meshopt_rejects_malformed :: proc(t: ^testing.T) {
	Case :: struct {
		encoded: []byte,
		count:   int,
		stride:  int,
		mode:    Mode,
	}
	cases := []Case {
		{fx_small_enc[:], 3, 4, .Attributes},
		{fx_large_enc[:], 300, 16, .Attributes},
		{fx_tri2_enc[:], len(fx_tri2_dec) / 2, 2, .Triangles},
		{fx_idx_enc[:], len(fx_idx_dec) / 4, 4, .Indices},
	}
	for c in cases {
		out := make([]byte, c.count * c.stride)
		defer delete(out)
		for length in 0 ..< len(c.encoded) {
			ok := Decode(out, c.encoded[:length], c.count, c.stride, c.mode, .None)
			testing.expectf(t, !ok, "%v accepted %d of %d bytes", c.mode, length, len(c.encoded))
		}

		longer := make([]byte, len(c.encoded) + 1)
		defer delete(longer)
		copy(longer, c.encoded)
		ok := Decode(out, longer, c.count, c.stride, c.mode, .None)
		testing.expectf(t, !ok, "%v accepted an extra byte", c.mode)

		wrong := make([]byte, len(c.encoded))
		defer delete(wrong)
		copy(wrong, c.encoded)
		wrong[0] ~= 0xff
		ok = Decode(out, wrong, c.count, c.stride, c.mode, .None)
		testing.expectf(t, !ok, "%v accepted a wrong header", c.mode)
	}

	out: [12]byte
	testing.expect(t, !Decode(out[:], fx_small_enc[:], 3, 4, .Attributes, .Quaternion))
	testing.expect(t, !Decode(out[:], fx_small_enc[:], 3, 4, .Indices, .Exponential))
}
