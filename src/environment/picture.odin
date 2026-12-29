package environment

import "base:intrinsics"
import "base:runtime"
import "core:simd"
import "src:vmath"

// A panorama as it is seen: an octahedral map of linear R,G,B,0 in half precision,
// with a border of one texel as in Map.
Picture :: struct {
	size:      int, // texels per side, without the border
	texels:    [][4]f16, // row by row
	allocator: runtime.Allocator,
}

picture_destroy :: proc(picture: ^Picture) {
	delete(picture.texels, picture.allocator)
	picture^ = {}
}

// Bilinear lookups at octahedral coordinates in [0, 1].
look8 :: proc(picture: ^Picture, u, v: #simd[8]f32) -> Rgb8 {
	Half8 :: #simd[8]f16
	Floats :: #simd[8]f32
	Whole :: #simd[8]i32
	extent := Floats(f32(picture.size))
	// NaN becomes 0, and the border counts, so that nothing is negative.
	zero, one := Floats(0), Floats(1)
	x := simd.select(simd.lanes_gt(u, zero), simd.min(u, one), zero) * extent + 0.5
	y := simd.select(simd.lanes_gt(v, zero), simd.min(v, one), zero) * extent + 0.5
	column, row := Whole(x), Whole(y)
	right, down := simd.to_array(x - Floats(column)), simd.to_array(y - Floats(row))
	stride := picture.size + 2
	first := simd.to_array(row * Whole(i32(stride)) + column)
	last := simd.reduce_max(row) * i32(stride) + simd.reduce_max(column) + i32(stride) + 1

	assert(simd.reduce_min(column) >= 0 && simd.reduce_min(row) >= 0)
	assert(int(last) < len(picture.texels), "lookup outside the picture")

	texels := raw_data(picture.texels)
	colors: [8]#simd[4]f32
	#unroll for lane in 0 ..< 8 {
		corner := texels[first[lane]:]
		upper := cast(Floats)intrinsics.unaligned_load((^Half8)(&corner[0]))
		lower := cast(Floats)intrinsics.unaligned_load((^Half8)(&corner[stride]))
		both := upper + (lower - upper) * Floats(down[lane])
		left := simd.shuffle(both, both, 0, 1, 2, 3)
		colors[lane] = left + (simd.shuffle(both, both, 4, 5, 6, 7) - left) * right[lane]
	}

	pairs: [4]Floats
	#unroll for pair in 0 ..< 4 {
		pairs[pair] = simd.shuffle(colors[2 * pair], colors[2 * pair + 1], 0, 1, 2, 3, 4, 5, 6, 7)
	}
	return environment_rgb8(pairs)
}

// One lookup of look8.
look :: proc(picture: ^Picture, uv: vmath.Vec2) -> vmath.Vec3 {
	light := look8(picture, uv.x, uv.y)
	return {simd.extract(light.r, 0), simd.extract(light.g, 0), simd.extract(light.b, 0)}
}
