package texture

import cm "core:math"
import "core:mem"

Layout :: enum u8 {
	Row_Major,
	Tiled_4x4, // 4x4 tiles, row-major tiles, row-major within a tile
	Morton, // Z-order over the padded square
}

Color_Space :: enum u8 {
	Encoded_Bytes, // historical byte-domain filtering
	Srgb, // decode RGB to linear before filtering; alpha stays linear
}

Error :: enum {
	None,
	Invalid_Dimensions,
	Pixel_Count_Mismatch,
	Empty_Mip_Chain,
	Out_Of_Memory,
	Authored_Chain_Empty,
	Authored_Trailing_Levels,
	Authored_Dimensions,
	Authored_Chain_Incomplete,
}

Level :: struct {
	width, height: int,
	layout:        Layout,
	texels:        []u32,
	width_f:       f32,
	height_f:      f32,
}

Wrap :: enum u8 {
	Repeat, // zero value: every existing texture
	Clamp_To_Edge,
	Mirrored_Repeat,
}

Filter :: enum u8 {
	Linear, // zero value: magFilter 9729
	Nearest, // magFilter 9728
}

Min_Filter :: enum u8 {
	Linear_Mipmap_Linear, // zero value: minFilter 9987
	Nearest, // 9728
	Linear, // 9729
	Nearest_Mipmap_Nearest, // 9984
	Linear_Mipmap_Nearest, // 9985
	Nearest_Mipmap_Linear, // 9986
}

Texture2D :: struct {
	levels:      [dynamic]Level,
	color_space: Color_Space,
	wrap_s:      Wrap,
	wrap_t:      Wrap,
	mag_filter:  Filter,
	min_filter:  Min_Filter,
	anisotropy:  f32,
	allocator:   mem.Allocator,
}

// Exact sRGB EOTF used as the source for the byte LUT below.
srgb_to_linear :: proc(encoded: f32) -> f32 {
	value := clamp(encoded, 0, 1)
	if value <= 0.04045 {
		return value / 12.92
	}
	return cm.pow((value + 0.055) / 1.055, 2.4)
}

linear_to_srgb :: proc(linear: f32) -> f32 {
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
srgb_byte_table: [256]f32

@(init, private)
init_srgb_byte_table :: proc "contextless" () {
	context = {}
	for index in 0 ..< 256 {
		srgb_byte_table[index] = srgb_to_linear(f32(index) / 255)
	}
}

srgb_byte_to_linear :: proc(byte: u32) -> f32 {
	return srgb_byte_table[byte & 0xFF]
}

// Round-half-up for non-negative values in [0, 255].
quantize_channel :: proc(value: f32) -> u32 {
	return u32(value + 0.5)
}

// Packs four channels (B, G, R, A order) into 0xAARRGGBB, one rounding each.
pack_channels :: proc(channels: [4]f32) -> u32 {
	result: u32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		result |= (quantize_channel(channels[channel]) & 0xFF) << shift
	}
	return result
}
