package gltf

// WebP images (EXT_texture_webp), decoded by the system libwebp.

import "src:assets"

foreign import libwebp "system:webp"

@(default_calling_convention = "c", private = "file")
foreign libwebp {
	WebPGetInfo :: proc(data: [^]byte, data_size: uint, width, height: ^i32) -> i32 ---
	WebPDecodeRGBAInto :: proc(
		data: [^]byte,
		data_size: uint,
		output: [^]byte,
		output_size: uint,
		stride: i32,
	) -> [^]byte ---
}

@(private)
is_webp :: proc(data: []byte) -> bool {
	return len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP"
}

// Decodes to 8-bit RGBA, four bytes per pixel.
@(private)
decode_webp :: proc(
	data: []byte,
	allocator := context.allocator,
) -> (
	pixels: []byte,
	width, height: int,
	err: assets.Asset_Error,
) {
	w, h: i32
	if WebPGetInfo(raw_data(data), uint(len(data)), &w, &h) == 0 {
		return nil, 0, 0, .MalformedImage
	}
	width, height = int(w), int(h)
	// The same limits as PNG headers.
	if width <= 0 ||
	   height <= 0 ||
	   width > 16384 ||
	   height > 16384 ||
	   u64(width) * u64(height) > 64_000_000 {
		return nil, 0, 0, .UnsupportedGltf
	}

	pixels = make([]byte, width * height * 4, allocator)
	decoded := WebPDecodeRGBAInto(
		raw_data(data),
		uint(len(data)),
		raw_data(pixels),
		uint(len(pixels)),
		i32(width * 4),
	)
	if decoded == nil {
		delete(pixels, allocator)
		return nil, 0, 0, .MalformedImage
	}
	return pixels, width, height, .None
}
