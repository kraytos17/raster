package color

import cm "core:math"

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
