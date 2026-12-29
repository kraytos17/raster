package panorama

// The picture of a panorama as it is seen, built by several threads.

import "base:runtime"
import "core:sync"
import "src:asset"
import environments "src:environment"
import "src:executor"
import "src:logs"
import "src:vmath"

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
	picture:  ^environments.Picture,
	taps:     int, // samples per side of a texel
	next:     int, // row, atomic
}

@(private = "file")
build_all :: proc(build: ^Build, worker: int) {
	build_rows(build)
}

// The picture has about the detail of the panorama, up to one 4096 pixels wide.
picture_init :: proc(
	panorama: ^Panorama,
	allocator: runtime.Allocator,
) -> (
	picture: environments.Picture,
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
	if missing := executor.fan_out(MAX_THREADS - 1, &build, build_all, "backdrop"); missing > 0 {
		logs.debug(
			.Environment,
			"%d backdrop threads did not start, the others do their share",
			missing,
		)
	}
	for i in 0 ..< stride {
		for at in ([4][2]int{{i, 0}, {i, size + 1}, {0, i}, {size + 1, i}}) {
			column, row := vmath.octahedral_fold(at.x - 1, at.y - 1, size, size)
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
					sum += sample_panorama(build.panorama, vmath.octahedral_decode(u, v))
				}
			}

			sum /= f32(taps * taps)
			for c in 0 ..< 3 {
				texel[c] = f16(min(sum[c], BRIGHTEST))
			}
		}
	}
}
