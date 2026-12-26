package texture

import "core:mem"

Layout :: enum u8 {
	Row_Major,
	Tiled_4x4, // 4x4 tiles, row-major tiles, row-major within a tile
	Morton, // Z-order over the padded square
}

Color_Space :: enum u8 {
	Encoded_Bytes, // filter the stored bytes without decoding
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

Texture :: struct {
	levels:      [dynamic]Level,
	color_space: Color_Space,
	wrap_s:      Wrap,
	wrap_t:      Wrap,
	mag_filter:  Filter,
	min_filter:  Min_Filter,
	anisotropy:  f32,
	allocator:   mem.Allocator,
}
