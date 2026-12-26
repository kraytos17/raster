package framebuffer

import "core:image"
import "core:image/png"
import "core:testing"
import colors "src:color"

@(private = "file")
grey :: proc(linear: f32) -> u32 {
	return colors.encode_byte(linear) * 0x010101
}

// Areas average in linear light, weighted by how much of each pixel they cover.
@(test)
test_box_average_weighs_fractional_coverage :: proc(t: ^testing.T) {
	fb, err := init(3, 2)
	testing.expect_value(t, err, Error.None)
	defer destroy(&fb)
	fb.color[0] = 0xFFFFFFFF

	cases := []struct {
		x0, y0, x1, y1: f32,
		want:           u32,
	} {
		{0, 0, 1.5, 1, grey(f32(1) / 1.5)},
		{0.5, 0, 1.5, 1, grey(0.5)},
		{0, 0.5, 1, 2, grey(f32(0.5) / 1.5)},
		// Clamped to the frame.
		{-4, -4, 1, 1, grey(1)},
		// Empty rectangles take the clamped pixel they start in.
		{0, 0, 0, 0, grey(1)},
		{-9, -9, -8, -8, grey(1)},
		{7, 7, 8, 8, 0},
	}
	for c in cases {
		got := box_average(&fb, c.x0, c.y0, c.x1, c.y1)
		testing.expectf(t, got == c.want, "%v: %06x, want %06x", c, got, c.want)
	}
}

@(test)
test_box_average_whole_matches_the_fractional_box :: proc(t: ^testing.T) {
	fb, err := init(7, 5)
	testing.expect_value(t, err, Error.None)
	defer destroy(&fb)
	for &pixel, i in fb.color {
		pixel = 0xFF000000 | u32(i) * 0x00070D11
	}
	for box in ([][4]int{{0, 0, 1, 1}, {1, 2, 2, 2}, {3, 1, 4, 4}, {0, 0, 7, 5}}) {
		x, y, w, h := box[0], box[1], box[2], box[3]
		want := box_average(&fb, f32(x), f32(y), f32(x + w), f32(y + h))
		testing.expectf(t, box_average_whole(&fb, x, y, w, h) == want, "box %v", box)
	}
}

@(test)
test_encode_png_round_trips_pixels :: proc(t: ^testing.T) {
	fb, err := init(4, 2)
	testing.expect_value(t, err, Error.None)
	defer destroy(&fb)
	for &pixel, i in fb.color {
		pixel = 0xFF000000 | u32(i * 30) << 16 | u32(i + 40) << 8 | u32(i + 90)
	}

	decode :: proc(t: ^testing.T, fb: ^Framebuffer, width, height: int, want: []u32) {
		bytes, ok := encode_png(fb, width, height)
		testing.expect(t, ok, "encode")
		defer delete(bytes)
		img, err := png.load_from_bytes(bytes[:])
		testing.expect(t, err == nil, "decode")
		defer image.destroy(img)
		testing.expect_value(t, [2]int{img.width, img.height}, [2]int{width, height})
		for color, i in want {
			got := img.pixels[i * img.channels:]
			rgb := u32(got[0]) << 16 | u32(got[1]) << 8 | u32(got[2])
			testing.expectf(t, rgb == color & 0xFFFFFF, "pixel %d: %06x", i, rgb)
		}
	}
	decode(t, &fb, 4, 2, fb.color)
	halved := [2]u32{box_average(&fb, 0, 0, 2, 2), box_average(&fb, 2, 0, 4, 2)}
	decode(t, &fb, 2, 1, halved[:])
}

@(test)
test_encode_png_rejects_empty_sizes :: proc(t: ^testing.T) {
	fb, err := init(2, 2)
	testing.expect_value(t, err, Error.None)
	defer destroy(&fb)
	for size in ([][2]int{{0, 1}, {1, 0}, {-1, -1}}) {
		_, ok := encode_png(&fb, size.x, size.y)
		testing.expectf(t, !ok, "size %v", size)
	}
	empty: Framebuffer
	_, ok := encode_png(&empty, 1, 1)
	testing.expect(t, !ok, "empty frame")
}
