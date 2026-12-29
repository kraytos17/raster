package webp

// WebP images (EXT_texture_webp), decoded by the system libwebp.

import "base:runtime"
import "src:asset"
import "src:logs"

foreign import libwebp "system:webp"

@(default_calling_convention = "c", private = "file")
foreign libwebp {
	WebPGetInfo :: proc(data: [^]byte, data_size: uint, width, height: ^i32) -> i32 ---
	WebPDecodeRGBAInto :: proc(data: [^]byte, data_size: uint, output: [^]byte, output_size: uint, stride: i32) -> [^]byte ---
}

is_webp :: proc(data: []byte) -> bool {
	return len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP"
}

// Decodes to 8-bit RGBA, four bytes per pixel.
decode_webp :: proc(
	data: []byte,
	allocator := context.allocator,
) -> (
	pixels: []byte,
	width, height: int,
	err: asset.Error,
) {
	w, h: i32
	if WebPGetInfo(raw_data(data), uint(len(data)), &w, &h) == 0 {
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"WebP of %d bytes: libwebp cannot read its header",
			len(data),
		)
	}

	width, height = int(w), int(h)
	// The same limits as PNG headers.
	if width <= 0 ||
	   height <= 0 ||
	   width > 16384 ||
	   height > 16384 ||
	   u64(width) * u64(height) > 64_000_000 {
		return nil, 0, 0, asset.fail(
			.Image,
			.UnsupportedGltf,
			"WebP is %dx%d pixels, allowed is 1 to 16384 per side and 64000000 in total",
			width,
			height,
		)
	}

	alloc_err: runtime.Allocator_Error
	pixels, alloc_err = make([]byte, width * height * 4, allocator)
	if alloc_err != nil {
		return nil, 0, 0, asset.fail(
			.Image,
			.AllocationFailed,
			"no memory to decode a WebP of %dx%d pixels: %v",
			width,
			height,
			alloc_err,
		)
	}
	decoded := WebPDecodeRGBAInto(
		raw_data(data),
		uint(len(data)),
		raw_data(pixels),
		uint(len(pixels)),
		i32(width * 4),
	)
	if decoded == nil {
		delete(pixels, allocator)
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"WebP of %dx%d pixels, %d bytes: libwebp cannot decode its data",
			width,
			height,
			len(data),
		)
	}

	logs.debug(.Image, "WebP %dx%d decoded from %d KB", width, height, len(data) / 1024)
	return pixels, width, height, .None
}
