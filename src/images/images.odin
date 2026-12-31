package images

// Picture files as pixels: PNG, JPEG, WebP and KTX2.

import "base:intrinsics"
import "base:runtime"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:simd"
import "src:asset"
import "src:images/ktx2"
import webps "src:images/webp"
import "src:logs"

Image :: struct {
	width, height: int,
	pixels:        []u32, // native 0xAARRGGBB, top-left row-major
}

// Decodes PNG, JPEG, WebP or KTX2 bytes; see decode.
load :: proc(data: []byte, allocator := context.allocator) -> (image: Image, err: asset.Error) {
	pixels, width, height, decode_err := decode(data, allocator)
	return {width = width, height = height, pixels = pixels}, decode_err
}

// Decodes a PNG, JPEG, WebP or KTX2 file to 0xAARRGGBB pixels, row by row from the
// top.
decode :: proc(
	data: []byte,
	allocator := context.allocator,
) -> (
	pixels: []u32,
	width, height: int,
	err: asset.Error,
) {
	if webps.is_webp(data) {
		bytes, wide, high, webp_err := webps.decode_webp(data, allocator)
		if webp_err != .None {
			return nil, 0, 0, webp_err
		}

		defer delete(bytes, allocator)
		pixels, err = pixels_to_u32(bytes, wide, high, 4, 8, allocator)
		return pixels, wide, high, err
	}
	if ktx2.is_ktx2(data) {
		bytes, wide, high, ktx_err := ktx2.decode(data, allocator)
		if ktx_err != .None {
			return nil, 0, 0, ktx_err
		}

		defer delete(bytes, allocator)
		pixels, err = pixels_to_u32(bytes, wide, high, 4, 8, allocator)
		return pixels, wide, high, err
	}

	is_png :=
		len(data) >= 4 && data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G'
	is_jpeg := len(data) >= 2 && data[0] == 0xFF && data[1] == 0xD8
	if is_png {
		if len(data) < 24 {
			return nil, 0, 0, asset.fail(
				.Image,
				.MalformedImage,
				"PNG is only %d bytes, its header needs 24",
				len(data),
			)
		}

		png_width := u32(data[16]) << 24 | u32(data[17]) << 16 | u32(data[18]) << 8 | u32(data[19])
		png_height :=
			u32(data[20]) << 24 | u32(data[21]) << 16 | u32(data[22]) << 8 | u32(data[23])
		if png_width == 0 ||
		   png_height == 0 ||
		   png_width > 16384 ||
		   png_height > 16384 ||
		   u64(png_width) * u64(png_height) > 64_000_000 {
			return nil, 0, 0, asset.fail(
				.Image,
				.UnsupportedGltf,
				"PNG is %dx%d pixels, allowed is 1 to 16384 per side and 64000000 in total",
				png_width,
				png_height,
			)
		}
	}
	if is_jpeg {
		jpeg_width, jpeg_height := jpeg_size(data)
		if jpeg_width > 16384 ||
		   jpeg_height > 16384 ||
		   u64(jpeg_width) * u64(jpeg_height) > 64_000_000 {
			return nil, 0, 0, asset.fail(
				.Image,
				.UnsupportedGltf,
				"JPEG is %dx%d pixels, allowed is at most 16384 per side and 64000000 in total",
				jpeg_width,
				jpeg_height,
			)
		}
	}

	// The decoder's working copy, as large as the file: freed with this call.
	decode_storage, storage_err := make([]byte, len(data) + 8192, allocator)
	if storage_err != nil {
		return nil, 0, 0, asset.fail(
			.Image,
			.AllocationFailed,
			"no memory to decode a picture of %d bytes: %v",
			len(data),
			storage_err,
		)
	}

	defer delete(decode_storage, allocator)
	decode_data := decode_storage[:len(data)]
	copy(decode_data, data)

	img: ^image.Image
	img_err: image.Error
	if is_png {
		img, img_err = png.load_from_bytes(decode_data, {.alpha_add_if_missing}, allocator)
	} else if is_jpeg {
		img, img_err = jpeg.load_from_bytes(decode_data, {.alpha_add_if_missing}, allocator)
	} else {
		return nil, 0, 0, asset.fail(
			.Image,
			.UnsupportedGltf,
			"picture of %d bytes starting %q is not PNG, JPEG, WebP or KTX2",
			len(data),
			string(data[:min(len(data), 4)]),
		)
	}
	if img_err != nil || img == nil {
		if img != nil {
			if is_png {
				png.destroy(img)
			} else {
				jpeg.destroy(img)
			}
		}
		return nil, 0, 0, asset.fail(
			.Image,
			.MalformedImage,
			"%s of %d bytes cannot be decoded: %v",
			"PNG" if is_png else "JPEG",
			len(data),
			img_err,
		)
	}
	defer if is_png { png.destroy(img) } else { jpeg.destroy(img) }

	// load_from_bytes can leave img.width unset; the PNG header in the
	// metadata always carries the coded dimensions.
	width, height = img.width, img.height
	if is_png {
		if info, ok := img.metadata.(^image.PNG_Info); ok && info != nil {
			if width == 0 {
				width = int(u32(info.header.width))
			}
			if height == 0 {
				height = int(u32(info.header.height))
			}
		}
	}
	if width != img.width || height != img.height {
		logs.debug(
			.Image,
			"PNG decoder left a size of %dx%d, the header gives %dx%d",
			img.width,
			img.height,
			width,
			height,
		)
	}
	// CMYK and YCCK data holds four colour channels, not RGBA; reading it as
	// RGBA would show wrong colours.
	if !is_png {
		if info, ok := img.metadata.(^image.JPEG_Info); ok && info != nil {
			if info.color_space == .CMYK || info.color_space == .YCCK {
				return nil, 0, 0, asset.fail(
					.Image,
					.UnsupportedGltf,
					"JPEG colour space %v cannot be shown, only gray and colour JPEGs can",
					info.color_space,
				)
			}
		}
	}

	pixels, err = pixels_to_u32(img.pixels[:], width, height, img.channels, img.depth, allocator)
	if err == .None {
		logs.debug(
			.Image,
			"%s %dx%d decoded from %d KB",
			"PNG" if is_png else "JPEG",
			width,
			height,
			len(data) / 1024,
		)
	}
	return pixels, width, height, err
}

// Decoded rows of 1 to 4 channels, 8 or 16 bits each, as 0xAARRGGBB.
pixels_to_u32 :: proc(
	pixels: []byte,
	width, height, channels, depth: int,
	allocator := context.allocator,
) -> (
	result: []u32,
	err: asset.Error,
) {
	if width <= 0 || height <= 0 {
		return nil, asset.fail(
			.Image,
			.UnsupportedGltf,
			"decoded picture is %dx%d pixels, both sides must be at least 1",
			width,
			height,
		)
	}
	if (channels < 1 || channels > 4) || (depth != 8 && depth != 16) {
		return nil, asset.fail(
			.Image,
			.UnsupportedGltf,
			"decoded picture has %d channels of %d bits, allowed are 1 to 4 channels of 8 or 16 bits",
			channels,
			depth,
		)
	}

	bytes_per_channel := depth / 8
	if len(pixels) != width * height * channels * bytes_per_channel {
		return nil, asset.fail(
			.Image,
			.UnsupportedGltf,
			"decoded picture has %d bytes, %dx%d pixels of %d channels at %d bits need %d",
			len(pixels),
			width,
			height,
			channels,
			depth,
			width * height * channels * bytes_per_channel,
		)
	}

	alloc_err: runtime.Allocator_Error
	result, alloc_err = make([]u32, width * height, allocator)
	if alloc_err != nil {
		return nil, asset.fail(
			.Image,
			.AllocationFailed,
			"no memory for a picture of %dx%d pixels: %v",
			width,
			height,
			alloc_err,
		)
	}

	// Four pixels at a time for 8-bit RGB(A): shuffle decoded bytes into
	// 0xAARRGGBB lanes. The scalar loop below finishes the remainder.
	packed := 0
	if depth == 8 && channels == 4 {
		for ; packed + 4 <= width * height; packed += 4 {
			src := raw_data(pixels[packed * 4:][:16])
			bytes := intrinsics.unaligned_load((^#simd[16]u8)(src))
			shuffled := simd.shuffle(
				bytes,
				bytes,
				2,
				1,
				0,
				3,
				6,
				5,
				4,
				7,
				10,
				9,
				8,
				11,
				14,
				13,
				12,
				15,
			)
			intrinsics.unaligned_store(
				(^#simd[4]u32)(raw_data(result[packed:][:4])),
				transmute(#simd[4]u32)shuffled,
			)
		}
	} else if depth == 8 && channels == 3 {
		// The 16-byte load may read past this group of four pixels, so the
		// last pixels stay on the scalar path.
		for ; packed + 4 <= width * height && packed * 3 + 16 <= len(pixels); packed += 4 {
			src := raw_data(pixels[packed * 3:][:16])
			bytes := intrinsics.unaligned_load((^#simd[16]u8)(src))
			ones := simd.from_array(
				[16]u8{0, 0, 0, 0xFF, 0, 0, 0, 0xFF, 0, 0, 0, 0xFF, 0, 0, 0, 0xFF},
			)
			shuffled := simd.shuffle(
				bytes,
				ones,
				2,
				1,
				0,
				19,
				5,
				4,
				3,
				23,
				8,
				7,
				6,
				27,
				11,
				10,
				9,
				31,
			)
			intrinsics.unaligned_store(
				(^#simd[4]u32)(raw_data(result[packed:][:4])),
				transmute(#simd[4]u32)shuffled,
			)
		}
	}
	for index in packed ..< width * height {
		src := index * channels * bytes_per_channel
		hi := bytes_per_channel - 1
		gray := pixels[src + hi]
		r, g, b := gray, gray, gray
		a: byte = 255
		if channels == 2 {
			a = pixels[src + bytes_per_channel + hi]
		} else if channels >= 3 {
			r = pixels[src + hi]
			g = pixels[src + bytes_per_channel + hi]
			b = pixels[src + 2 * bytes_per_channel + hi]
			if channels == 4 {
				a = pixels[src + 3 * bytes_per_channel + hi]
			}
		}
		result[index] = u32(a) << 24 | u32(r) << 16 | u32(g) << 8 | u32(b)
	}
	return result, .None
}

// The size a JPEG declares in its first frame header; 0 x 0 without one, which
// the decoder then rejects.
@(private = "file")
jpeg_size :: proc(data: []byte) -> (width, height: u32) {
	at := 2
	for at + 4 <= len(data) {
		if data[at] != 0xFF {
			at += 1
			continue
		}

		marker := data[at + 1]
		switch marker {
		case 0xFF:
			at += 1 // fill byte
			continue
		case 0x00, 0x01, 0xD0 ..= 0xD9:
			at += 2 // markers without a length
			continue
		case 0xC0 ..= 0xC3, 0xC5 ..= 0xC7, 0xC9 ..= 0xCB, 0xCD ..= 0xCF:
			if at + 9 > len(data) {
				return 0, 0
			}
			height = u32(data[at + 5]) << 8 | u32(data[at + 6])
			width = u32(data[at + 7]) << 8 | u32(data[at + 8])
			return width, height
		}
		at += 2 + int(data[at + 2]) << 8 + int(data[at + 3])
	}
	return 0, 0
}
