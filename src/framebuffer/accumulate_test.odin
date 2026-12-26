package framebuffer

import "core:testing"

// The average is taken in linear light: black and white meet well above the
// middle byte, and a still picture stays exactly itself.
@(test)
test_accumulate_averages_in_linear_light :: proc(t: ^testing.T) {
	acc: Accumulator
	defer accumulator_destroy(&acc)
	testing.expect_value(t, accumulator_fit(&acc, 2, 1), Error.None)

	images := [2][2]u32{{0xFF000000, 0xFF2060A0}, {0xFFFFFFFF, 0xFF2060A0}}
	out: [2]u32
	for image in images {
		out = image
		accumulate_rows(&acc, out[:], 0, 1)
		acc.count += 1
	}
	testing.expect_value(t, out[0], u32(0xFFBCBCBC))
	testing.expect_value(t, out[1], u32(0xFF2060A0))
}

// A new size starts the average over; the same size keeps it.
@(test)
test_accumulator_restarts_on_a_new_size :: proc(t: ^testing.T) {
	acc: Accumulator
	defer accumulator_destroy(&acc)
	testing.expect_value(t, accumulator_fit(&acc, 3, 2), Error.None)
	out: [6]u32
	accumulate_rows(&acc, out[:], 0, 2)
	acc.count += 1
	testing.expect_value(t, accumulator_fit(&acc, 3, 2), Error.None)
	testing.expect_value(t, acc.count, 1)

	testing.expect_value(t, accumulator_fit(&acc, 2, 3), Error.None)
	testing.expect_value(t, acc.count, 0)
	// Row ranges are independent and leave the other rows alone.
	out = {}
	accumulate_rows(&acc, out[:], 1, 3)
	testing.expect_value(t, out[1], u32(0))
	testing.expect_value(t, out[2], u32(0xFF000000))
	accumulate_rows(&acc, out[:], 0, 1)
	testing.expect_value(t, out[1], u32(0xFF000000))
}

@(test)
test_sample_offsets_stay_inside_the_pixel_and_center :: proc(t: ^testing.T) {
	sum: [2]f32
	for i in 0 ..< 16 {
		offset := sample_offset(i)
		testing.expect(t, min(offset.x, offset.y) >= -0.5, "low bound")
		testing.expect(t, max(offset.x, offset.y) < 0.5, "high bound")
		sum += offset
	}
	testing.expectf(t, max(abs(sum.x), abs(sum.y)) / 16 < 0.05, "off centre: %v", sum / 16)
}
