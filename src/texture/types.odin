package texture

import "base:intrinsics"
import "core:mem"
import "src:asset"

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
	Out_Of_Memory,
	Authored_Chain_Empty,
	Authored_Trailing_Levels,
	Authored_Dimensions,
	Authored_Chain_Incomplete,
}

// How a texture failure reads as an asset failure.
asset_error :: proc(err: Error) -> asset.Error {
	switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return asset.fail(.Material, .AllocationFailed, "texture setup failed: %v", err)
	case .Invalid_Dimensions, .Pixel_Count_Mismatch,
	     .Authored_Chain_Empty, .Authored_Trailing_Levels,
	     .Authored_Dimensions, .Authored_Chain_Incomplete:
		return asset.fail(.Material, .MalformedMaterial, "texture setup failed: %v", err)
	}
	return .None
}

Level :: struct {
	width, height: int,
	layout:        Layout,
	texels:        []u32, // read them with `texel`
	stride:        i32, // bytes of a texel: 4, or 3 without the alpha of an opaque texture
	fill:          u32, // what a texel lacks: its alpha, or nothing
	width_f:       f32,
	height_f:      f32,
}

// The texel at `index` of the level's layout, as 0xAARRGGBB.
texel :: #force_inline proc(level: ^Level, index: int) -> u32 {
	offset := index * int(level.stride)
	bytes := ([^]u8)(raw_data(level.texels[:(offset + 7) / 4]))
	return intrinsics.unaligned_load((^u32)(bytes[offset:])) | level.fill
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

// How a texture is sampled: wrapping, filtering and anisotropy.
Sampler :: struct {
	wrap_s:     Wrap,
	wrap_t:     Wrap,
	mag_filter: Filter,
	min_filter: Min_Filter,
	anisotropy: f32,
}

Texture :: struct {
	using sampler: Sampler,
	levels:        [dynamic]Level,
	color_space:   Color_Space,
	allocator:     mem.Allocator,
	owners:        ^int, // how many textures share the levels; nil for one that does not
}
