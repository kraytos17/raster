package environment

import "base:intrinsics"
import "base:runtime"
import "core:simd"
import "core:sync"
import "core:thread"
import "src:asset"
import "src:logs"
import "src:vmath"

// A panorama as it is seen: an octahedral map of linear R,G,B,0 in half precision,
// with a border of one texel as in Map.
Picture :: struct {
	size:      int, // texels per side, without the border
	texels:    [][4]f16, // row by row
	allocator: runtime.Allocator,
}

@(private = "file")
SMALLEST_SIZE :: 1024

@(private = "file")
LARGEST_SIZE :: 2048

@(private = "file")
BRIGHTEST :: 65504 // that half precision holds

@(private = "file")
MAX_THREADS :: 8

@(private = "file")
Build :: struct {
	panorama: ^Panorama,
	picture:  ^Picture,
	taps:     int, // samples per side of a texel
	next:     int, // row, atomic
}

// The picture has about the detail of the panorama, up to one 4096 pixels wide.
@(private)
picture_init :: proc(
	panorama: ^Panorama,
	allocator: runtime.Allocator,
) -> (
	picture: Picture,
	err: asset.Error,
) {
	size := clamp(panorama.width / 2, SMALLEST_SIZE, LARGEST_SIZE)
	if panorama.width > 2 * LARGEST_SIZE {
		logs.info(
			.Environment,
			"panorama is %d pixels wide, the backdrop shows the detail of %d",
			panorama.width,
			2 * LARGEST_SIZE,
		)
	}
	stride := size + 2
	texels, alloc_err := make([][4]f16, stride * stride, allocator)
	if alloc_err != nil {
		return {}, asset.fail(.Environment, .AllocationFailed, "no memory for a %dx%d backdrop, %d MB: %v", size, size, stride * stride * size_of([4]f16) >> 20, alloc_err)
	}

	picture = {size, texels, allocator}
	build := Build {
		panorama = panorama,
		picture  = &picture,
		taps     = max(1, panorama.width / (2 * size)),
	}

	workers: [MAX_THREADS - 1]^thread.Thread
	for &worker, i in workers {
		// A thread that fails to start leaves its share to the others.
		worker = thread.create_and_start_with_data(&build, proc(data: rawptr) {
			context.assertion_failure_proc = logs.failed_assertion
			logs.name_thread("backdrop")
			build_rows((^Build)(data))
		})
		if worker == nil {
			logs.debug(
				.Environment,
				"backdrop thread %d did not start, the others do its share",
				i,
			)
		}
	}

	build_rows(&build)
	for worker in workers {
		if worker != nil {
			thread.join(worker)
			thread.destroy(worker)
		}
	}
	for i in 0 ..< stride {
		for at in ([4][2]int{{i, 0}, {i, size + 1}, {0, i}, {size + 1, i}}) {
			column, row := octahedral_fold(at.x - 1, at.y - 1, size, size)
			texels[at.y * stride + at.x] = texels[(row + 1) * stride + column + 1]
		}
	}
	logs.debug(
		.Environment,
		"backdrop %dx%d, %d MB, %d samples per texel",
		size,
		size,
		len(texels) * size_of([4]f16) >> 20,
		build.taps * build.taps,
	)
	return picture, .None
}

picture_destroy :: proc(picture: ^Picture) {
	delete(picture.texels, picture.allocator)
	picture^ = {}
}

@(private = "file")
build_rows :: proc(build: ^Build) {
	picture := build.picture
	size, taps := picture.size, build.taps
	for {
		row := sync.atomic_add(&build.next, 1)
		if row >= size {
			return
		}

		texels := picture.texels[(row + 1) * (size + 2) + 1:][:size]
		for &texel, column in texels {
			sum: [3]f32
			for ty in 0 ..< taps {
				for tx in 0 ..< taps {
					u := (f64(column) + (f64(tx) + 0.5) / f64(taps)) / f64(size)
					v := (f64(row) + (f64(ty) + 0.5) / f64(taps)) / f64(size)
					sum += sample_panorama(build.panorama, inverse_octahedral(u, v))
				}
			}

			sum /= f32(taps * taps)
			for c in 0 ..< 3 {
				texel[c] = f16(min(sum[c], BRIGHTEST))
			}
		}
	}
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
