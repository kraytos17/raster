package framebuffer

import "core:compress/deflate"
import "core:image"
import "core:image/png"

// Terminal frames are encoded every time they are sent, so this favours speed:
// one fixed row filter at a low level is several times faster than the adaptive
// default, for files of about the same size without the constant alpha.
@(private = "file")
PNG_LEVEL :: deflate.Deflate_Level(2)

// Resamples the framebuffer to px_w x px_h and encodes it as PNG bytes via
// the stdlib encoder. Caller owns (and must delete) the returned buffer.
encode_png :: proc(
	fb: ^Framebuffer,
	px_w, px_h: int,
	allocator := context.allocator,
) -> (
	png_bytes: [dynamic]byte,
	ok: bool,
) {
	if px_w < 1 || px_h < 1 || fb.width < 1 || fb.height < 1 {
		return {}, false
	}

	pixels := make([dynamic]byte, px_w * px_h * 3, allocator)
	defer delete(pixels)
	store :: #force_inline proc(pixels: []byte, i: int, rgb: u32) {
		pixels[i * 3] = u8(rgb >> 16)
		pixels[i * 3 + 1] = u8(rgb >> 8)
		pixels[i * 3 + 2] = u8(rgb)
	}
	if px_w == fb.width && px_h == fb.height {
		// 1:1: the box filter would reproduce every pixel.
		for color, i in fb.color[:px_w * px_h] {
			store(pixels[:], i, color)
		}
	} else {
		for dy in 0 ..< px_h {
			fy0 := f32(dy) * f32(fb.height) / f32(px_h)
			fy1 := f32(dy + 1) * f32(fb.height) / f32(px_h)
			for dx in 0 ..< px_w {
				fx0 := f32(dx) * f32(fb.width) / f32(px_w)
				fx1 := f32(dx + 1) * f32(fb.width) / f32(px_w)
				store(pixels[:], dy * px_w + dx, box_average(fb, fx0, fy0, fx1, fy1))
			}
		}
	}

	img := image.Image {
		width    = px_w,
		height   = px_h,
		channels = 3,
		depth    = 8,
		pixels   = pixels,
	}

	buf := make([dynamic]byte, 0, allocator)
	err := png.save_to_buffer(&buf, &img, level = PNG_LEVEL, filter = .Up, allocator = allocator)
	if err != nil {
		delete(buf)
		return {}, false
	}
	return buf, true
}
