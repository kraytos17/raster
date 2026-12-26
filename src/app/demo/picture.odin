package demo

// Pictures dropped on the window, to be shown on the model. Safe on any thread.

import "core:os"
import "core:strings"
import "src:asset"
import colors "src:color"
import "src:gltf"
import "src:targa"
import "src:texture"

// Larger pictures are scaled down: more detail than a model shows on screen.
@(private = "file")
MAX_SIDE :: 4096

// Whether a lower-cased path names a kind of picture that can be loaded.
@(private)
is_picture :: proc(path: string) -> bool {
	for extension in ([]string{".png", ".jpg", ".jpeg", ".webp", ".tga"}) {
		if strings.has_suffix(path, extension) {
			return true
		}
	}
	return false
}

// The picture at `path` as a mip-mapped, repeating colour texture.
@(private)
picture_texture :: proc(path: string) -> (result: texture.Texture, err: asset.Error) {
	pixels, width, height := picture_pixels(path) or_return
	for max(width, height) > MAX_SIDE {
		pixels, width, height = halve(pixels, width, height)
	}

	defer delete(pixels)
	tex, tex_err := texture.init(width, height, pixels, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		return {}, .AllocationFailed
	}

	tex.mag_filter, tex.min_filter = .Linear, .Linear_Mipmap_Linear
	return tex, .None
}

@(private = "file")
picture_pixels :: proc(path: string) -> (pixels: []u32, width, height: int, err: asset.Error) {
	lower := strings.to_lower(path, context.temp_allocator)
	if strings.has_suffix(lower, ".tga") {
		image := targa.load(path) or_return
		return image.pixels, image.width, image.height, .None
	}

	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		return nil, 0, 0, .FileNotFound
	}

	defer delete(data)
	pixels, width, height, err = gltf.decode_image(data)
	if err == .UnsupportedGltf {
		err = .UnsupportedFormat
	}
	return pixels, width, height, err
}

// Half the width and height, averaged in linear light. Frees `pixels`.
@(private = "file")
halve :: proc(pixels: []u32, width, height: int) -> (half: []u32, w, h: int) {
	w, h = max(width / 2, 1), max(height / 2, 1)
	half = make([]u32, w * h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			sum: [4]f32
			for dy in 0 ..< 2 {
				for dx in 0 ..< 2 {
					from := min(y * 2 + dy, height - 1) * width + min(x * 2 + dx, width - 1)
					pixel := pixels[from]
					for c in 0 ..< 3 {
						sum[c] += colors.byte_to_linear(pixel >> uint(8 * c) & 0xFF)
					}
					sum[3] += f32(pixel >> 24)
				}
			}

			out := u32(sum[3] / 4 + 0.5) << 24
			for c in 0 ..< 3 {
				out |= colors.encode_byte(sum[c] / 4) << uint(8 * c)
			}
			half[y * w + x] = out
		}
	}

	delete(pixels)
	return half, w, h
}
