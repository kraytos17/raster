// Uncompressed true-color TGA (type 2) with 24/32-bit pixels, mirroring
// raster::parse_tga_buffer / serialize_tga bit-for-bit: B,G,R(A) byte
// order, top-left normalized row-major 0xAARRGGBB storage.
package assets

import "base:intrinsics"
import "core:encoding/endian"
import "core:os"

Tga_Image :: struct {
	width, height: int,
	pixels:        []u32, // native 0xAARRGGBB, top-left row-major
}

Asset_Error :: enum {
	None,
	FileNotFound,
	FileReadFailed,
	MalformedImage,
	UnsupportedFormat,
	AllocationFailed,
	FileWriteFailed,
	MalformedVertex,
	MalformedFace,
	UnsupportedFaceIndex,
	IndexOutOfBounds,
	EmptyMesh,
	MalformedMaterial,
	InvalidMaterialPath,
	MalformedGltf,
	UnsupportedGltf,
}

parse_tga_buffer :: proc(data: []byte) -> (image: Tga_Image, err: Asset_Error) {
	HEADER_SIZE :: 18
	if len(data) < HEADER_SIZE {
		return {}, .MalformedImage
	}

	id_length := int(data[0])
	color_map_type := data[1]
	image_type := data[2]
	width, width_ok := endian.get_u16(data[12:], .Little)
	height, height_ok := endian.get_u16(data[14:], .Little)
	bits_per_pixel := data[16]
	descriptor := data[17]
	if !width_ok || !height_ok {
		return {}, .MalformedImage
	}
	if color_map_type != 0 ||
	   image_type != 2 ||
	   width == 0 ||
	   height == 0 ||
	   (bits_per_pixel != 24 && bits_per_pixel != 32) {
		return {}, .UnsupportedFormat
	}

	w, h := int(width), int(height)
	pixel_count, count_overflowed := intrinsics.overflow_mul(w, h)
	if count_overflowed {
		return {}, .MalformedImage
	}

	bytes_per_pixel := int(bits_per_pixel / 8)
	payload_size, size_overflowed := intrinsics.overflow_mul(pixel_count, bytes_per_pixel)
	if size_overflowed {
		return {}, .MalformedImage
	}

	payload_offset := HEADER_SIZE + id_length
	if payload_offset > len(data) || len(data) - payload_offset < payload_size {
		return {}, .MalformedImage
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
	return Tga_Image{width = w, height = h, pixels = pixels}, .None
}

load_tga :: proc(path: string) -> (image: Tga_Image, err: Asset_Error) {
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		return {}, .FileNotFound
	}

	defer delete(data)
	return parse_tga_buffer(data)
}

serialize_tga :: proc(image: Tga_Image) -> (bytes: []byte, err: Asset_Error) {
	if image.width <= 0 ||
	   image.height <= 0 ||
	   image.width > 0xFFFF ||
	   image.height > 0xFFFF ||
	   len(image.pixels) != image.width * image.height {
		return nil, .MalformedImage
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

write_tga :: proc(path: string, image: Tga_Image) -> Asset_Error {
	bytes := serialize_tga(image) or_return
	defer delete(bytes)
	if err := os.write_entire_file(path, bytes); err != nil {
		return .FileWriteFailed
	}
	return .None
}
