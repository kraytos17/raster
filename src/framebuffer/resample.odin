package framebuffer

import "src:color"

// The end of the pixel range that reaches `edge`, which is positive. math.ceil
// is computed in software, too slow for every subpixel.
@(private = "file")
pixel_end :: #force_inline proc(edge: f32) -> int {
	whole := int(edge)
	return whole + int(f32(whole) < edge)
}

box_average_whole :: proc(fb: ^Framebuffer, x0, y0, box_x, box_y: int) -> u32 {
	sum_r, sum_g, sum_b: f32
	for sy in y0 ..< y0 + box_y {
		base := sy * fb.width
		for sx in x0 ..< x0 + box_x {
			pixel := fb.color[base + sx]
			sum_r += color.byte_to_linear((pixel >> 16) & 0xFF)
			sum_g += color.byte_to_linear((pixel >> 8) & 0xFF)
			sum_b += color.byte_to_linear(pixel & 0xFF)
		}
	}

	inv := 1 / f32(box_x * box_y)
	r := color.encode_byte(sum_r * inv)
	g := color.encode_byte(sum_g * inv)
	b := color.encode_byte(sum_b * inv)
	return (min(r, 255) << 16) | (min(g, 255) << 8) | min(b, 255)
}

// Averages the source rectangle in linear light (gamma-correct) with exact
// fractional pixel coverage weights, returning the sRGB byte triple packed
// as 0x00RRGGBB. Rectangles are clamped to the framebuffer; empty results
// sample the clamped corner pixel.
box_average :: proc(fb: ^Framebuffer, fx0, fy0, fx1, fy1: f32) -> u32 {
	x0 := max(fx0, 0)
	y0 := max(fy0, 0)
	x1 := min(fx1, f32(fb.width))
	y1 := min(fy1, f32(fb.height))
	if x1 <= x0 || y1 <= y0 {
		cx := clamp(int(fx0), 0, fb.width - 1)
		cy := clamp(int(fy0), 0, fb.height - 1)
		return fb.color[cy * fb.width + cx] & 0x00FF_FFFF
	}

	sum_r, sum_g, sum_b, total: f32
	for sy in int(y0) ..< pixel_end(y1) {
		wy := min(fy1, f32(sy + 1)) - max(fy0, f32(sy))
		if wy <= 0 {
			continue
		}
		for sx in int(x0) ..< pixel_end(x1) {
			wx := min(fx1, f32(sx + 1)) - max(fx0, f32(sx))
			if wx <= 0 {
				continue
			}

			w := wx * wy
			pixel := fb.color[sy * fb.width + sx]
			sum_r += color.byte_to_linear((pixel >> 16) & 0xFF) * w
			sum_g += color.byte_to_linear((pixel >> 8) & 0xFF) * w
			sum_b += color.byte_to_linear(pixel & 0xFF) * w
			total += w
		}
	}

	inv := 1 / total
	r := color.encode_byte(sum_r * inv)
	g := color.encode_byte(sum_g * inv)
	b := color.encode_byte(sum_b * inv)
	return (min(r, 255) << 16) | (min(g, 255) << 8) | min(b, 255)
}

// Resamples rows [y0, y1) of the framebuffer to px_w x px_h into out
// (one [3]u8 per output pixel, row-major from y0).
resample_rgb :: proc(fb: ^Framebuffer, px_w, px_h, y0, y1: int, out: [][3]u8) {
	if px_w == fb.width && px_h == fb.height {
		for dy in y0 ..< y1 {
			for dx in 0 ..< px_w {
				out[(dy - y0) * px_w + dx] = color.unpack_rgb8(fb.color[dy * px_w + dx])
			}
		}
		return
	}
	for dy in y0 ..< y1 {
		fy0 := f32(dy) * f32(fb.height) / f32(px_h)
		fy1 := f32(dy + 1) * f32(fb.height) / f32(px_h)
		for dx in 0 ..< px_w {
			fx0 := f32(dx) * f32(fb.width) / f32(px_w)
			fx1 := f32(dx + 1) * f32(fb.width) / f32(px_w)
			out[(dy - y0) * px_w + dx] = color.unpack_rgb8(box_average(fb, fx0, fy0, fx1, fy1))
		}
	}
}
