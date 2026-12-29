package images

import "core:os"
import "core:path/filepath"
import "core:testing"
import "src:asset"

// Rows and columns are stored from whichever corner the descriptor names; the
// image always comes out top-left first, from B,G,R bytes.
@(test)
test_parse_normalizes_every_origin :: proc(t: ^testing.T) {
	R, G, B, W := u32(0xFFFF0000), u32(0xFF00FF00), u32(0xFF0000FF), u32(0xFFFFFFFF)
	// File order: red, green, blue, white.
	bgr := [4][3]byte{{0, 0, 255}, {0, 255, 0}, {255, 0, 0}, {255, 255, 255}}
	cases := []struct {
		descriptor: byte,
		want:       [4]u32,
	} {
		{0x00, {B, W, R, G}}, // bottom-left
		{0x10, {W, B, G, R}}, // bottom-right
		{0x20, {R, G, B, W}}, // top-left
		{0x30, {G, R, W, B}}, // top-right
	}
	for c in cases {
		data := make_tga_2x2(c.descriptor, bgr)
		defer delete(data)
		image, err := parse_tga(data)
		testing.expect_value(t, err, asset.Error.None)
		defer delete(image.pixels)
		testing.expect_value(t, [2]int{image.width, image.height}, [2]int{2, 2})
		for want, i in c.want {
			got := image.pixels[i]
			testing.expectf(t, got == want, "%02x pixel %d: %08x", c.descriptor, i, got)
		}
	}
}

@(test)
test_parse_reads_alpha_after_the_image_id :: proc(t: ^testing.T) {
	data: [18 + 3 + 4]byte
	data[0] = 3 // id length
	data[2], data[12], data[14], data[16] = 2, 1, 1, 32
	data[18], data[19], data[20] = 'i', 'd', '!'
	data[21], data[22], data[23], data[24] = 0x11, 0x22, 0x33, 0x44
	image, err := parse_tga(data[:])
	testing.expect_value(t, err, asset.Error.None)
	defer delete(image.pixels)
	testing.expect_value(t, len(image.pixels), 1)
	testing.expect_value(t, image.pixels[0], u32(0x44332211))
}

@(test)
test_parse_rejects_malformed_and_unsupported_files :: proc(t: ^testing.T) {
	// A valid 30-byte file with one byte changed, cut to `length`.
	cases := []struct {
		name:   string,
		offset: int,
		value:  byte,
		length: int,
		want:   asset.Error,
	} {
		{"empty", 0, 0, 0, .MalformedImage},
		{"short header", 0, 0, 17, .MalformedImage},
		{"one byte short", 0, 0, 29, .MalformedImage},
		{"id past the end", 0, 1, 30, .MalformedImage},
		{"color map", 1, 1, 30, .UnsupportedFormat},
		{"run length encoded", 2, 10, 30, .UnsupportedFormat},
		{"zero width", 12, 0, 30, .UnsupportedFormat},
		{"zero height", 14, 0, 30, .UnsupportedFormat},
		{"16 bits", 16, 16, 30, .UnsupportedFormat},
		{"larger than the file", 13, 0xFF, 30, .MalformedImage},
	}
	for c in cases {
		data := make_tga_2x2(0, {})
		defer delete(data)
		data[c.offset] = c.value
		image, err := parse_tga(data[:c.length])
		testing.expectf(t, err == c.want, "%s: %v, want %v", c.name, err, c.want)
		testing.expectf(t, image.pixels == nil, "%s: pixels returned", c.name)
		delete(image.pixels)
	}
}

@(test)
test_written_file_round_trips_exactly :: proc(t: ^testing.T) {
	directory, dir_err := os.make_directory_temp("", "raster-targa-*", context.allocator)
	testing.expect(t, dir_err == nil, "temp directory")
	defer delete(directory)
	defer os.remove_all(directory)
	path, _ := filepath.join({directory, "image.tga"}, context.allocator)
	defer delete(path)

	// Width and height differ and one passes 255, so both header bytes count.
	pixels := make([]u32, 300 * 2)
	defer delete(pixels)
	for &pixel, i in pixels {
		pixel = u32(i) * 0x01030507
	}
	testing.expect_value(t, write_tga(path, {300, 2, pixels}), asset.Error.None)
	reloaded, err := load_tga(path)
	testing.expect_value(t, err, asset.Error.None)
	defer delete(reloaded.pixels)
	testing.expect_value(t, [2]int{reloaded.width, reloaded.height}, [2]int{300, 2})
	testing.expect_value(t, len(reloaded.pixels), len(pixels))
	for pixel, i in reloaded.pixels {
		testing.expect_value(t, pixel, pixels[i])
	}

	absent, _ := filepath.join({directory, "absent.tga"}, context.allocator)
	defer delete(absent)
	_, missing := load_tga(absent)
	testing.expect_value(t, missing, asset.Error.FileNotFound)
	testing.expect_value(t, write_tga(directory, {300, 2, pixels}), asset.Error.FileWriteFailed)
}

@(test)
test_serialize_rejects_sizes_the_header_cannot_hold :: proc(t: ^testing.T) {
	pixels := make([]u32, 0x10000)
	defer delete(pixels)
	cases := []Image {
		{},
		{0, 1, nil},
		{1, 0, nil},
		{-1, -1, pixels[:1]},
		{0x10000, 1, pixels},
		{1, 0x10000, pixels},
		{2, 2, pixels[:3]},
	}
	for image in cases {
		bytes, err := serialize_tga(image)
		testing.expectf(t, err == .MalformedImage, "%dx%d: %v", image.width, image.height, err)
		delete(bytes)
	}
}

@(private = "file")
make_tga_2x2 :: proc(descriptor: byte, bgr: [4][3]byte) -> []byte {
	out := make([]byte, 18 + 2 * 2 * 3)
	out[2] = 2 // uncompressed true-color
	out[12] = 2 // width, little-endian
	out[14] = 2 // height, little-endian
	out[16] = 24
	out[17] = descriptor
	for pixel, i in bgr {
		out[18 + i * 3], out[19 + i * 3], out[20 + i * 3] = pixel[0], pixel[1], pixel[2]
	}
	return out
}
