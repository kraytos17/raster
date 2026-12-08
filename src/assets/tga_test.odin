package assets

import "core:testing"

// Mirrors "TGA loader converts BGR and normalizes bottom-left origin".
@(test)
test_tga_bottom_left_origin :: proc(t: ^testing.T) {
	// Source rows in bottom-left-origin order: red, green, blue, white.
	bgr := [4][3]byte{{0, 0, 255}, {0, 255, 0}, {255, 0, 0}, {255, 255, 255}}
	data := make_tga_2x2(0, bgr)
	defer delete(data)
	image, err := parse_tga_buffer(data)
	testing.expect_value(t, err, Asset_Error.None)
	testing.expect_value(t, image.width, 2)
	testing.expect_value(t, image.height, 2)
	defer delete(image.pixels)
	testing.expect_value(t, image.pixels[1 * 2 + 0], u32(0xFFFF0000))
	testing.expect_value(t, image.pixels[1 * 2 + 1], u32(0xFF00FF00))
	testing.expect_value(t, image.pixels[0 * 2 + 0], u32(0xFF0000FF))
	testing.expect_value(t, image.pixels[0 * 2 + 1], u32(0xFFFFFFFF))
}

// Mirrors "TGA loader normalizes top-right origin and rejects malformed payload".
@(test)
test_tga_top_right_origin_and_rejects :: proc(t: ^testing.T) {
	bgr := [4][3]byte{{0, 0, 255}, {0, 255, 0}, {255, 0, 0}, {255, 255, 255}}
	data := make_tga_2x2(0x30, bgr) // top + right origin
	defer delete(data)
	image, err := parse_tga_buffer(data)
	testing.expect_value(t, err, Asset_Error.None)
	defer delete(image.pixels)
	testing.expect_value(t, image.pixels[0 * 2 + 0], u32(0xFF00FF00))
	testing.expect_value(t, image.pixels[0 * 2 + 1], u32(0xFFFF0000))
	testing.expect_value(t, image.pixels[1 * 2 + 0], u32(0xFFFFFFFF))
	testing.expect_value(t, image.pixels[1 * 2 + 1], u32(0xFF0000FF))

	_, err = parse_tga_buffer(data[:20])
	testing.expect_value(t, err, Asset_Error.MalformedImage)

	unsupported := make([]byte, len(data))
	defer delete(unsupported)
	copy(unsupported, data)
	unsupported[2] = 10 // RLE true-color is intentionally unsupported.
	_, err = parse_tga_buffer(unsupported)
	testing.expect_value(t, err, Asset_Error.UnsupportedFormat)
}

@(test)
test_tga_writer_round_trips_exactly :: proc(t: ^testing.T) {
	pixels := []u32{0x00123456, 0xFF000000, 0xFF00FF00, 0x800000FF, 0xFFFFFFFF, 0xFFFF0000}
	image := Tga_Image {
		width  = 3,
		height = 2,
		pixels = pixels,
	}
	bytes, err := serialize_tga(image)
	testing.expect_value(t, err, Asset_Error.None)
	defer delete(bytes)
	testing.expect_value(t, len(bytes), 18 + len(pixels) * 4)
	reloaded, reload_err := parse_tga_buffer(bytes)
	testing.expect_value(t, reload_err, Asset_Error.None)
	defer delete(reloaded.pixels)
	testing.expect_value(t, reloaded.width, image.width)
	testing.expect_value(t, reloaded.height, image.height)
	testing.expect(t, len(reloaded.pixels) == len(image.pixels), "pixel count")
	for pixel, i in image.pixels {
		testing.expect_value(t, reloaded.pixels[i], pixel)
	}

	empty := Tga_Image{}
	_, err = serialize_tga(empty)
	testing.expect_value(t, err, Asset_Error.MalformedImage)

	oversized := Tga_Image {
		width  = 70000,
		height = 2,
	}
	_, err = serialize_tga(oversized)
	testing.expect_value(t, err, Asset_Error.MalformedImage)
}

@(private)
make_tga_2x2 :: proc(descriptor: byte, bgr: [4][3]byte) -> (out: []byte) {
	out = make([]byte, 18 + 2 * 2 * 3)
	out[2] = 2 // uncompressed true-color
	out[12] = 2 // width = 2, little-endian
	out[14] = 2 // height = 2, little-endian
	out[16] = 24
	out[17] = descriptor
	for pixel in 0 ..< 4 {
		offset := 18 + pixel * 3
		out[offset] = bgr[pixel][0]
		out[offset + 1] = bgr[pixel][1]
		out[offset + 2] = bgr[pixel][2]
	}
	return out
}
