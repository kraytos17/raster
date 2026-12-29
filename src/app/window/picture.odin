package window

// Images dropped on the window: a picture to be shown on the model, or a 360
// degree panorama to light it. Safe on any thread.

import "base:runtime"
import "core:os"
import "core:strings"
import "src:asset"
import colors "src:color"
import environments "src:environment"
import "src:images"
import "src:logs"
import "src:texture"

// Larger pictures are scaled down: more detail than a model shows on screen.
@(private = "file")
MAX_SIDE :: 4096

// The lighting a panorama gives.
@(private)
Sky :: struct {
	environment: environments.Ibl,
	sun:         environments.Sun, // if has_sun
	has_sun:     bool,
}

// What an image turned out to be: `sky` if is_sky, else `picture`.
@(private)
Image :: struct {
	picture: texture.Texture,
	sky:     Sky,
	is_sky:  bool,
}

// Whether a lower-cased path names a kind of image that can be loaded.
@(private)
is_image :: proc(path: string) -> bool {
	for extension in ([]string{".hdr", ".png", ".jpg", ".jpeg", ".webp", ".tga"}) {
		if strings.has_suffix(path, extension) {
			return true
		}
	}
	return false
}

// Reads the image `request` names. Unless the request says which it is, a .hdr
// file or a picture twice as wide as it is high is a panorama.
@(private)
image_load :: proc(request: Request) -> (image: Image, err: asset.Error) {
	lower := strings.to_lower(request.path, context.temp_allocator)
	if strings.has_suffix(lower, ".hdr") {
		data, read_err := os.read_entire_file(request.path, context.allocator)
		if read_err != nil {
			return {}, asset.fail(.Load, .FileNotFound, "cannot read %q: %v", request.path, read_err)
		}

		defer delete(data)
		pixels, width, height := environments.load_hdr(data) or_return
		defer delete(pixels)
		image.sky, err = sky_from(pixels, width, height, request.exposure)
		image.is_sky = err == .None
		return image, err
	}

	pixels, width, height := picture_pixels(request.path, lower) or_return
	image.is_sky =
		request.kind == .Panorama ||
		request.kind == .Image && abs(f32(width) / f32(height) - 2) < 0.02
	if !image.is_sky {
		image.picture, err = picture_texture(pixels, width, height)
		return image, err
	}

	linear, alloc_err := make([][3]f32, len(pixels))
	if alloc_err != nil {
		delete(pixels)
		return {}, asset.fail(.Image, .AllocationFailed, "no memory for a panorama of %dx%d pixels: %v", width, height, alloc_err)
	}

	defer delete(linear)
	for pixel, i in pixels {
		for c in 0 ..< 3 {
			linear[i][c] = colors.byte_to_linear(pixel >> uint(16 - 8 * c) & 0xFF)
		}
	}

	delete(pixels)
	image.sky, err = sky_from(linear, width, height, request.exposure)
	image.is_sky = err == .None
	return image, err
}

@(private = "file")
sky_from :: proc(
	pixels: [][3]f32,
	width, height: int,
	exposure: f32,
) -> (
	sky: Sky,
	err: asset.Error,
) {
	sky.environment, sky.sun, sky.has_sun = environments.from_panorama(
		pixels,
		width,
		height,
		exposure,
	) or_return
	return sky, .None
}

// The pixels as a mip-mapped, repeating colour texture. Frees them.
@(private = "file")
picture_texture :: proc(
	pixels: []u32,
	width, height: int,
) -> (
	result: texture.Texture,
	err: asset.Error,
) {
	pixels, width, height := pixels, width, height
	if max(width, height) > MAX_SIDE {
		for max(width, height) > MAX_SIDE {
			pixels, width, height = halve(pixels, width, height) or_return
		}
		logs.debug(.Image, "picture reduced to %dx%d, at most %d a side", width, height, MAX_SIDE)
	}

	defer delete(pixels)
	tex, tex_err := texture.init(width, height, pixels, .Tiled_4x4, .Srgb)
	if tex_err != .None {
		return {}, asset.fail(.Image, .AllocationFailed, "no texture for a picture of %dx%d pixels: %v", width, height, tex_err)
	}

	tex.mag_filter, tex.min_filter = .Linear, .Linear_Mipmap_Linear
	return tex, .None
}

// An image file other than .hdr as 0xAARRGGBB rows from the top.
@(private = "file")
picture_pixels :: proc(
	path, lower: string,
) -> (
	pixels: []u32,
	width, height: int,
	err: asset.Error,
) {
	if strings.has_suffix(lower, ".tga") {
		image := images.load_tga(path) or_return
		return image.pixels, image.width, image.height, .None
	}

	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		return nil, 0, 0, asset.fail(.Load, .FileNotFound, "cannot read %q: %v", path, read_err)
	}

	defer delete(data)
	decoded: images.Image
	decoded, err = images.load(data)
	pixels, width, height = decoded.pixels, decoded.width, decoded.height
	if err == .UnsupportedGltf {
		logs.debug(.Image, "%q is not a picture that can be read", path)
		err = .UnsupportedFormat
	}
	return pixels, width, height, err
}

// Half the width and height, averaged in linear light. Frees `pixels`, also on failure.
@(private = "file")
halve :: proc(pixels: []u32, width, height: int) -> (half: []u32, w, h: int, err: asset.Error) {
	defer delete(pixels)
	w, h = max(width / 2, 1), max(height / 2, 1)
	alloc_err: runtime.Allocator_Error
	half, alloc_err = make([]u32, w * h)
	if alloc_err != nil {
		return nil, 0, 0, asset.fail(
			.Image,
			.AllocationFailed,
			"no memory to reduce a picture to %dx%d: %v",
			w,
			h,
			alloc_err,
		)
	}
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
	return half, w, h, .None
}
