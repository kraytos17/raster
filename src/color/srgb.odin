package color

import cm "core:math"

// Exact sRGB EOTF used as the source for the byte LUT below.
to_linear :: proc "contextless" (encoded: f32) -> f32 {
	value := clamp(encoded, 0, 1)
	if value <= 0.04045 {
		return value / 12.92
	}
	return cm.pow((value + 0.055) / 1.055, 2.4)
}

from_linear :: proc(linear: f32) -> f32 {
	value := clamp(linear, 0, 1)
	if value == 0 || value == 1 {
		return value
	}
	if value <= 0.0031308 {
		return value * 12.92
	}
	return 1.055 * cm.pow(value, 1 / 2.4) - 0.055
}

@(private = "file")
byte_table: [256]f32

@(init, private)
init_byte_table :: proc "contextless" () {
	for index in 0 ..< 256 {
		byte_table[index] = to_linear(f32(index) / 255)
	}
}

byte_to_linear :: proc "contextless" (byte: u32) -> f32 {
	return byte_table[byte & 0xFF]
}

// Round-half-up for non-negative values in [0, 255].
quantize :: proc(value: f32) -> u32 {
	return u32(value + 0.5)
}

// Packs four channels (B, G, R, A order) into 0xAARRGGBB, one rounding each.
pack :: proc(channels: [4]f32) -> u32 {
	result: u32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		result |= (quantize(channels[channel]) & 0xFF) << shift
	}
	return result
}

// The ACES fitted curve, for scalars and SIMD lanes alike.
aces :: #force_inline proc "contextless" (x: $T) -> T {
	return x * (T(2.51) * x + T(0.03)) / (x * (T(2.43) * x + T(0.59)) + T(0.14))
}

// The linear HDR value whose ACES curve value is `mapped`, for x >= 0.
aces_inverse :: proc "contextless" (mapped: f32) -> f32 {
	a := 2.51 - 2.43 * mapped
	b := 0.03 - 0.59 * mapped
	return (-b + cm.sqrt(b * b + 4 * a * 0.14 * mapped)) / (2 * a)
}

// The linear-light RGB of a packed 0xAARRGGBB pixel.
unpack_linear :: #force_inline proc "contextless" (pixel: u32) -> [3]f32 {
	return {byte_to_linear(pixel >> 16), byte_to_linear(pixel >> 8), byte_to_linear(pixel)}
}

// The sRGB bytes of a packed 0xAARRGGBB pixel, red first.
unpack_rgb8 :: #force_inline proc "contextless" (pixel: u32) -> [3]u8 {
	return {u8(pixel >> 16), u8(pixel >> 8), u8(pixel)}
}
