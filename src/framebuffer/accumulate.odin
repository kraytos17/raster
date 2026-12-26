package framebuffer

// Averaging of successive images of a still view, each drawn with the picture
// offset by part of a pixel. It reaches the quality of supersampling a frame at
// a time, with no one frame costing more than an ordinary one.

import colors "src:color"

// Start from a zero Accumulator and free with accumulator_destroy.
Accumulator :: struct {
	sum:           [dynamic]f32, // linear R, G, B of each pixel
	width, height: int,
	count:         int, // images in the sum
}

accumulator_destroy :: proc(acc: ^Accumulator) {
	delete(acc.sum)
	acc^ = {}
}

// Sizes the accumulator for `width` x `height` images; a new size starts over.
accumulator_fit :: proc(acc: ^Accumulator, width, height: int) -> Error {
	if acc.width == width && acc.height == height {
		return .None
	}
	if resize(&acc.sum, width * height * 3) != nil {
		return .Out_Of_Memory
	}

	acc.width, acc.height, acc.count = width, height, 0
	return .None
}

// Adds rows [y_begin, y_end) of a display image to the sum and replaces them
// with the average so far. Does not change acc.count, so disjoint row ranges
// may run concurrently; add one to it after the whole image.
accumulate_rows :: proc(acc: ^Accumulator, pixels: []u32, y_begin, y_end: int) {
	scale := 1 / f32(acc.count + 1)
	for i in y_begin * acc.width ..< y_end * acc.width {
		pixel := pixels[i]
		sum := acc.sum[i * 3:][:3]
		out: u32 = 0xFF000000
		for channel in 0 ..< 3 {
			shift := u32(16 - 8 * channel)
			value := colors.byte_to_linear((pixel >> shift) & 0xFF)
			if acc.count > 0 {
				value += sum[channel]
			}

			sum[channel] = value
			out |= colors.encode_byte(value * scale) << shift
		}
		pixels[i] = out
	}
}

// Offset of sample `index` within its pixel, each axis in [-0.5, 0.5): the
// Halton sequence in bases 2 and 3, which covers the square evenly however many
// samples are taken.
sample_offset :: proc(index: int) -> [2]f32 {
	halton :: proc(index, base: int) -> (value: f32) {
		fraction: f32 = 1
		for i := index; i > 0; i /= base {
			fraction /= f32(base)
			value += fraction * f32(i % base)
		}
		return value
	}
	return {halton(index + 1, 2) - 0.5, halton(index + 1, 3) - 0.5}
}
