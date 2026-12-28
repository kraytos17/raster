package targa

// Uncompressed true-color TGA (type 2) with 24/32-bit pixels: B,G,R(A) byte
// order in the file, top-left normalized row-major 0xAARRGGBB storage.

import "base:intrinsics"
import "core:encoding/endian"
import "core:os"
import "src:asset"
import "src:logs"

Image :: struct {
	width, height: int,
	pixels:        []u32, // native 0xAARRGGBB, top-left row-major
}

parse :: proc(data: []byte) -> (image: Image, err: asset.Error) {
	HEADER_SIZE :: 18
	if len(data) < HEADER_SIZE {
		return {}, asset.fail(.Image, .MalformedImage, "tga has %d bytes, its header alone needs %d", len(data), HEADER_SIZE)
	}

	id_length := int(data[0])
	color_map_type := data[1]
	image_type := data[2]
	width, width_ok := endian.get_u16(data[12:], .Little)
	height, height_ok := endian.get_u16(data[14:], .Little)
	bits_per_pixel := data[16]
	descriptor := data[17]
	if !width_ok || !height_ok {
		return {}, asset.fail(.Image, .MalformedImage, "tga header: width readable: %v, height readable: %v", width_ok, height_ok)
	}
	if color_map_type != 0 ||
	   image_type != 2 ||
	   width == 0 ||
	   height == 0 ||
	   (bits_per_pixel != 24 && bits_per_pixel != 32) {
		return {}, asset.fail(.Image, .UnsupportedFormat, "tga type %d, color map %d, %dx%d, %d bits, only type 2 without color map, 24 or 32 bits, is supported", image_type, color_map_type, width, height, bits_per_pixel)
	}

	w, h := int(width), int(height)
	pixel_count, count_overflowed := intrinsics.overflow_mul(w, h)
	if count_overflowed {
		return {}, asset.fail(.Image, .MalformedImage, "tga of %dx%d has too many pixels to count", w, h)
	}

	bytes_per_pixel := int(bits_per_pixel / 8)
	payload_size, size_overflowed := intrinsics.overflow_mul(pixel_count, bytes_per_pixel)
	if size_overflowed {
		return {}, asset.fail(.Image, .MalformedImage, "tga of %dx%d with %d bytes per pixel is too large", w, h, bytes_per_pixel)
	}

	payload_offset := HEADER_SIZE + id_length
	if payload_offset > len(data) || len(data) - payload_offset < payload_size {
		return {}, asset.fail(.Image, .MalformedImage, "tga of %dx%d needs %d bytes of pixels from byte %d on, the file has %d bytes", w, h, payload_size, payload_offset, len(data))
	}

	pixels := make([]u32, pixel_count)
	top_origin := descriptor & 0x20 != 0
	right_origin := descriptor & 0x10 != 0
	for source_y in 0 ..< h {
		for source_x in 0 ..< w {
			source_index := source_y * w + source_x
			source_offset := payload_offset + source_index * bytes_per_pixel
			blue := u32(data[source_offset])
			green := u32(data[source_offset + 1])
			red := u32(data[source_offset + 2])
			alpha := u32(0xFF)
			if bytes_per_pixel == 4 {
				alpha = u32(data[source_offset + 3])
			}

			target_x := source_x
			if right_origin {
				target_x = w - 1 - source_x
			}

			target_y := h - 1 - source_y
			if top_origin {
				target_y = source_y
			}
			pixels[target_y * w + target_x] = (alpha << 24) | (red << 16) | (green << 8) | blue
		}
	}
	return Image{width = w, height = h, pixels = pixels}, .None
}

load :: proc(path: string) -> (image: Image, err: asset.Error) {
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		return {}, asset.fail(.Image, .FileNotFound, "cannot read %q: %v", path, read_err)
	}

	defer delete(data)
	image, err = parse(data)
	if err != .None {
		logs.debug(.Image, "in %q", path)
		return image, err
	}

	logs.debug(.Image, "%q: %dx%d, %d KB", path, image.width, image.height, len(data) / 1024)
	return image, .None
}

serialize :: proc(image: Image) -> (bytes: []byte, err: asset.Error) {
	if image.width <= 0 ||
	   image.height <= 0 ||
	   image.width > 0xFFFF ||
	   image.height > 0xFFFF ||
	   len(image.pixels) != image.width * image.height {
		return nil, asset.fail(
			.Image,
			.MalformedImage,
			"cannot store %dx%d with %d pixels as tga, sides must be 1 to 65535 and match the pixels",
			image.width,
			image.height,
			len(image.pixels),
		)
	}

	out := make([dynamic]byte, 0, 18 + len(image.pixels) * 4)
	append(&out, 0) // id length
	append(&out, 0) // no color map
	append(&out, 2) // uncompressed true-color
	for _ in 0 ..< 5 {
		append(&out, 0) // color map spec
	}

	append(&out, 0, 0) // x origin
	append(&out, 0, 0) // y origin
	append(&out, u8(image.width & 0xFF), u8(image.width >> 8))
	append(&out, u8(image.height & 0xFF), u8(image.height >> 8))
	append(&out, 32) // 32 bits per pixel
	append(&out, 0x20) // top-left origin
	for texel in image.pixels {
		append(&out, u8(texel & 0xFF))
		append(&out, u8((texel >> 8) & 0xFF))
		append(&out, u8((texel >> 16) & 0xFF))
		append(&out, u8((texel >> 24) & 0xFF))
	}
	return out[:], .None
}

write :: proc(path: string, image: Image) -> asset.Error {
	bytes := serialize(image) or_return
	defer delete(bytes)
	if err := os.write_entire_file(path, bytes); err != nil {
		return asset.fail(
			.Image,
			.FileWriteFailed,
			"cannot write %d KB to %q: %v",
			len(bytes) / 1024,
			path,
			err,
		)
	}
	return .None
}
