package presenter

import "core:image"
import "core:image/png"
import "src:memory"

// Resamples the framebuffer to px_w x px_h and encodes it as PNG bytes via
// the stdlib encoder. Caller owns (and must delete) the returned buffer.
encode_fb_png :: proc(
	fb: ^memory.Framebuffer,
	px_w, px_h: int,
	allocator := context.allocator,
) -> (
	png_bytes: [dynamic]byte,
	ok: bool,
) {
	if px_w < 1 || px_h < 1 || fb.width < 1 || fb.height < 1 {
		return {}, false
	}

	pixels := make([dynamic]byte, 0, px_w * px_h * 4, allocator)
	defer delete(pixels)
	if px_w == fb.width && px_h == fb.height {
		// 1:1: the box filter would reproduce every pixel.
		resize(&pixels, px_w * px_h * 4)
		for color, i in fb.color {
			pixels[i * 4] = u8(color >> 16)
			pixels[i * 4 + 1] = u8(color >> 8)
			pixels[i * 4 + 2] = u8(color)
			pixels[i * 4 + 3] = 255
		}
	} else {
		for dy in 0 ..< px_h {
			fy0 := f32(dy) * f32(fb.height) / f32(px_h)
			fy1 := f32(dy + 1) * f32(fb.height) / f32(px_h)
			for dx in 0 ..< px_w {
				fx0 := f32(dx) * f32(fb.width) / f32(px_w)
				fx1 := f32(dx + 1) * f32(fb.width) / f32(px_w)
				rgb := box_average_frac(fb, fx0, fy0, fx1, fy1)
				append(&pixels, u8((rgb >> 16) & 0xFF), u8((rgb >> 8) & 0xFF), u8(rgb & 0xFF), 255)
			}
		}
	}

	img := image.Image {
		width    = px_w,
		height   = px_h,
		channels = 4,
		depth    = 8,
		pixels   = pixels,
	}

	buf := make([dynamic]byte, 0, allocator)
	err := png.save_to_buffer(&buf, &img, allocator = allocator)
	if err != nil {
		delete(buf)
		return {}, false
	}
	return buf, true
}
