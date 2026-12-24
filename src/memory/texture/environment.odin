package texture

import "base:intrinsics"
import "base:runtime"
import "core:simd"
import "src:vmath"

// Mip chain of an octahedral direction map, decoded to linear R,G,B,0. Each
// level carries a border of one texel, so filtering needs no wrapping: past an
// edge the map continues at the same edge, mirrored along it.
Environment_Map :: struct {
	levels:    [dynamic]Environment_Level,
	allocator: runtime.Allocator,
}

Environment_Level :: struct {
	width, height: int, // without the border
	texels:        [][4]f32, // (width + 2) * (height + 2), row-major
}

// Decodes every level of `tex`, which can be destroyed afterwards.
environment_map_init :: proc(
	tex: ^Texture2D,
	allocator := context.allocator,
) -> (
	environment: Environment_Map,
	err: Error,
) {
	environment.allocator = allocator
	environment.levels = make([dynamic]Environment_Level, 0, len(tex.levels), allocator)
	for level in tex.levels {
		width, height := level.width, level.height
		stride := width + 2
		texels, alloc_err := make([][4]f32, stride * (height + 2), allocator)
		if alloc_err != nil {
			environment_map_destroy(&environment)
			return {}, .Out_Of_Memory
		}

		for y in -1 ..= height {
			for x in -1 ..= width {
				column, row := octahedral_fold(x, y, width, height)
				texel := level.texels[layout_index(level.layout, width, height, row, column)]
				color := texel_rgb(texel, tex.color_space)
				texels[(y + 1) * stride + x + 1] = {color.x, color.y, color.z, 0}
			}
		}
		append(&environment.levels, Environment_Level{width, height, texels})
	}
	return environment, .None
}

environment_map_destroy :: proc(environment: ^Environment_Map) {
	for level in environment.levels {
		delete(level.texels, environment.allocator)
	}

	delete(environment.levels)
	environment.levels = nil
}

// Texel holding (x, y), which may be one texel outside an octahedral map.
@(private = "file")
octahedral_fold :: proc(x, y, width, height: int) -> (folded_x, folded_y: int) {
	folded_x, folded_y = x, y
	if folded_x < 0 || folded_x >= width {
		folded_x = clamp(folded_x, 0, width - 1)
		folded_y = height - 1 - folded_y
	}
	if folded_y < 0 || folded_y >= height {
		folded_y = clamp(folded_y, 0, height - 1)
		folded_x = width - 1 - folded_x
	}
	return
}

@(private = "file")
F32x4 :: #simd[4]f32

@(private = "file")
environment_bilinear :: #force_inline proc(level: ^Environment_Level, u, v: f32) -> F32x4 {
	// First texel, counting the border, and blend fraction along one axis. The
	// coordinate is clamped to [0, 1]; NaN becomes 0.
	axis :: #force_inline proc(coordinate: f32, extent: int) -> (first: int, fraction: f32) {
		clamped := min(coordinate, 1) if coordinate > 0 else 0
		texel := clamped * f32(extent) - 0.5
		base := int(texel) - (1 if texel < 0 else 0)
		return base + 1, texel - f32(base)
	}
	load :: #force_inline proc(texel: ^[4]f32) -> F32x4 {
		return intrinsics.unaligned_load((^F32x4)(texel))
	}

	x, fx := axis(u, level.width)
	y, fy := axis(v, level.height)
	stride := level.width + 2
	corners := level.texels[y * stride + x:][:stride + 2]
	top := load(&corners[0]) * F32x4(1 - fx) + load(&corners[1]) * F32x4(fx)
	bottom := load(&corners[stride]) * F32x4(1 - fx) + load(&corners[stride + 1]) * F32x4(fx)
	return top * F32x4(1 - fy) + bottom * F32x4(fy)
}

// Trilinear lookup at octahedral coordinates (see pbr.octahedral_encode).
sample_environment :: proc(environment: ^Environment_Map, u, v, lod: f32) -> vmath.Vec3 {
	top := len(environment.levels) - 1
	low, high, fraction := mip_blend(clamp(lod, 0, f32(top)), top)
	color := environment_bilinear(&environment.levels[low], u, v)
	if low != high {
		coarser := environment_bilinear(&environment.levels[high], u, v)
		color += (coarser - color) * F32x4(fraction)
	}

	channels := simd.to_array(color)
	return {channels.x, channels.y, channels.z}
}

// One lookup per lane, each at its own level.
sample_environment_quad4 :: proc(
	environment: ^Environment_Map,
	u, v, lods: [4]f32,
) -> (
	colors: [4]vmath.Vec3,
) {
	for lane in 0 ..< 4 {
		colors[lane] = sample_environment(environment, u[lane], v[lane], lods[lane])
	}
	return colors
}
