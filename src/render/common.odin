package render

import "src:memory/texture"

Rgb :: struct {
	r, g, b: f32,
}

// Clamp each channel to [0, 1], scale to bytes, round half-up; 0xFF alpha.
to_argb :: proc(rgb: Rgb) -> u32 {
	red := texture.quantize_channel(clamp(rgb.r, 0, 1) * 255)
	green := texture.quantize_channel(clamp(rgb.g, 0, 1) * 255)
	blue := texture.quantize_channel(clamp(rgb.b, 0, 1) * 255)
	return 0xFF000000 | (red << 16) | (green << 8) | blue
}
