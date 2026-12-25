package texture

import "core:simd"
import "src:vmath"

// Bilinear in byte units, one rounding per channel at pack time.
@(private = "file")
sample_bilinear_channels :: proc(tex: ^Texture2D, u, v: f32, mip_level: int) -> [4]f32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	corners, fx, fy := bilinear_corners(mip, u, v, tex.wrap_s, tex.wrap_t)
	wx0 := 1 - fx
	wy0 := 1 - fy
	result: [4]f32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		v00 := f32((corners[0] >> shift) & 0xFF)
		v10 := f32((corners[1] >> shift) & 0xFF)
		v01 := f32((corners[2] >> shift) & 0xFF)
		v11 := f32((corners[3] >> shift) & 0xFF)
		result[channel] = (v00 * wx0 + v10 * fx) * wy0 + (v01 * wx0 + v11 * fx) * fy
	}
	return result
}

// Bilinear in linear units for sRGB textures (RGB decoded, alpha /255).
@(private = "file")
sample_bilinear_linear :: proc(tex: ^Texture2D, u, v: f32, mip_level: int) -> [4]f32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	corners, fx, fy := bilinear_corners(mip, u, v, tex.wrap_s, tex.wrap_t)
	wx0 := 1 - fx
	wy0 := 1 - fy
	srgb := tex.color_space == .Srgb
	decode :: proc(texel: u32, channel: int, srgb: bool) -> f32 {
		shift := u32(channel * 8)
		if srgb && channel < 3 {
			return srgb_byte_to_linear((texel >> shift) & 0xFF)
		}
		return f32((texel >> shift) & 0xFF) / 255
	}

	result: [4]f32
	for channel in 0 ..< 4 {
		v00 := decode(corners[0], channel, srgb)
		v10 := decode(corners[1], channel, srgb)
		v01 := decode(corners[2], channel, srgb)
		v11 := decode(corners[3], channel, srgb)
		result[channel] = (v00 * wx0 + v10 * fx) * wy0 + (v01 * wx0 + v11 * fx) * fy
	}
	return result
}

// Nearest in byte units, one texel per the wrap_unit selection.
@(private = "file")
sample_nearest_channels :: proc(tex: ^Texture2D, u, v: f32, mip_level: int) -> [4]f32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	x := int(wrap_unit(u, tex.wrap_s) * mip.width_f)
	y := int(wrap_unit(v, tex.wrap_t) * mip.height_f)
	texel := mip.texels[layout_index(mip.layout, mip.width, mip.height, y, x)]
	result: [4]f32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		result[channel] = f32((texel >> shift) & 0xFF)
	}
	return result
}

// Nearest in linear units for sRGB textures (RGB decoded, alpha /255).
@(private = "file")
sample_nearest_linear :: proc(tex: ^Texture2D, u, v: f32, mip_level: int) -> [4]f32 {
	mip := tex.levels[clamp_level(tex, mip_level)]
	x := int(wrap_unit(u, tex.wrap_s) * mip.width_f)
	y := int(wrap_unit(v, tex.wrap_t) * mip.height_f)
	texel := mip.texels[layout_index(mip.layout, mip.width, mip.height, y, x)]
	srgb := tex.color_space == .Srgb
	result: [4]f32
	for channel in 0 ..< 4 {
		shift := u32(channel * 8)
		if srgb && channel < 3 {
			result[channel] = srgb_byte_to_linear((texel >> shift) & 0xFF)
		} else {
			result[channel] = f32((texel >> shift) & 0xFF) / 255
		}
	}
	return result
}

sample_trilinear :: proc(tex: ^Texture2D, u, v, lod: f32) -> u32 {
	use_nearest, low_level, high_level, fraction := filter_plan(tex, lod)
	srgb := tex.color_space == .Srgb
	sample_linear := sample_bilinear_linear
	sample_channels := sample_bilinear_channels
	if use_nearest {
		sample_linear = sample_nearest_linear
		sample_channels = sample_nearest_channels
	}
	if low_level == high_level {
		if srgb {
			low := sample_linear(tex, u, v, low_level)
			encoded := [4]f32 {
				f32(encode_srgb_byte(low[0])),
				f32(encode_srgb_byte(low[1])),
				f32(encode_srgb_byte(low[2])),
				low[3] * 255,
			}
			return pack_channels(encoded)
		}
		return pack_channels(sample_channels(tex, u, v, low_level))
	}
	if srgb {
		low := sample_linear(tex, u, v, low_level)
		high := sample_linear(tex, u, v, high_level)
		mix :: proc(a, b: f32, t: f32) -> f32 {
			return a + (b - a) * t
		}

		encoded := [4]f32 {
			f32(encode_srgb_byte(mix(low[0], high[0], fraction))),
			f32(encode_srgb_byte(mix(low[1], high[1], fraction))),
			f32(encode_srgb_byte(mix(low[2], high[2], fraction))),
			mix(low[3], high[3], fraction) * 255,
		}
		return pack_channels(encoded)
	}

	low := sample_channels(tex, u, v, low_level)
	high := sample_channels(tex, u, v, high_level)
	mixed: [4]f32
	for channel in 0 ..< 4 {
		mixed[channel] = low[channel] + (high[channel] - low[channel]) * fraction
	}
	return pack_channels(mixed)
}

// Shared scalar trilinear core in linear light, B,G,R,A channel order (the
// level helpers' native order). The packed entry keeps its own body: for
// Encoded_Bytes textures it blends in byte domain, which this core's
// linear-domain blend would change.
@(private = "file")
sample_trilinear_core :: proc(tex: ^Texture2D, u, v, lod: f32) -> [4]f32 {
	use_nearest, low_level, high_level, fraction := filter_plan(tex, lod)
	sample_linear := sample_bilinear_linear
	if use_nearest {
		sample_linear = sample_nearest_linear
	}

	low := sample_linear(tex, u, v, low_level)
	if low_level == high_level {
		return low
	}

	high := sample_linear(tex, u, v, high_level)
	mixed: [4]f32
	for channel in 0 ..< 4 {
		mixed[channel] = low[channel] + (high[channel] - low[channel]) * fraction
	}
	return mixed
}

// Linear-light RGBA. Packed channels are B,G,R,A, so the public R,G,B,A
// order reads indices 2,1,0,3.
sample_trilinear_linear :: proc(tex: ^Texture2D, u, v, lod: f32) -> vmath.Vec4 {
	c := sample_trilinear_core(tex, u, v, lod)
	return {c[2], c[1], c[0], c[3]}
}

// Scalar RGB trilinear in linear light, R,G,B output.
sample_trilinear_rgb :: proc(tex: ^Texture2D, u, v, lod: f32) -> vmath.Vec3 {
	c := sample_trilinear_core(tex, u, v, lod)
	return {c[2], c[1], c[0]}
}

// UV derivatives of a 2x2 quad: lanes 0, 1 on top and 2, 3 below.
Quad_Derivatives :: struct {
	duv_dx: vmath.Vec2,
	duv_dy: vmath.Vec2,
}

quad_derivatives :: proc(uv: [2]simd.f32x4) -> Quad_Derivatives {
	u, v := simd.to_array(uv.x), simd.to_array(uv.y)
	return {
		duv_dx = {
			((u[1] - u[0]) + (u[3] - u[2])) * 0.5,
			((v[1] - v[0]) + (v[3] - v[2])) * 0.5,
		},
		duv_dy = {
			((u[2] - u[0]) + (u[3] - u[1])) * 0.5,
			((v[2] - v[0]) + (v[3] - v[1])) * 0.5,
		},
	}
}
