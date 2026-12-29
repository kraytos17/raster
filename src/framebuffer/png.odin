package framebuffer

import "core:compress/deflate"
import "core:image"
import "core:image/png"
import "core:slice"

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
	resample_rgb(fb, px_w, px_h, 0, px_h, slice.reinterpret([][3]u8, pixels[:]))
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
