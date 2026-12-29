package post

import "core:math"
import "core:slice"
import "core:testing"
import "src:camera"
import "src:executor"
import "src:framebuffer"

// A radius that reaches nothing, and pixels that show nothing, stay as they were,
// including in frames of one pixel or odd size.
@(test)
test_occlusion_leaves_empty_pixels_and_bad_radii_alone :: proc(t: ^testing.T) {
	workers: executor.Executor
	testing.expect(t, executor.init(&workers, 2), "workers")
	defer executor.destroy(&workers)
	buffers: Buffers
	init(&buffers)
	defer destroy(&buffers)
	for size in ([][2]int{{1, 1}, {33, 17}}) {
		fb, err := framebuffer.init_ex(size.x, size.y, true)
		testing.expect_value(t, err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		slice.fill(fb.hdr, 2)

		// Ragged depth that would occlude, with every third pixel empty.
		for &depth, i in fb.depth {
			depth = i % 3 == 0 ? 0 : 0.02 + f32(i % 5) * 0.001
		}
		for radius in ([]f32{0, -1, math.nan_f32()}) {
			ambient_occlusion(&fb, {}, &buffers, &workers, radius)
			testing.expectf(t, slice.all_of(fb.hdr, [3]f32{2, 2, 2}), "%v radius %v", size, radius)
		}
		ambient_occlusion(&fb, {}, &buffers, &workers, 0.5)
		for depth, i in fb.depth {
			value := fb.hdr[i][0]
			testing.expectf(
				t,
				depth == 0 ? value == 2 : value > 0 && value <= 2,
				"%v pixel %d: %v",
				size,
				i,
				value,
			)
		}
	}
}

// A floor meeting a wall, drawn straight into the depth plane: the crease
// darkens, the open floor and a lone flat wall do not.
@(test)
test_occlusion_darkens_creases_only :: proc(t: ^testing.T) {
	SIZE :: 256
	FOV :: f32(1)
	NEAR :: f32(0.1)
	FAR :: f32(50)
	workers: executor.Executor
	testing.expect(t, executor.init(&workers, 2), "workers")
	defer executor.destroy(&workers)
	buffers: Buffers
	init(&buffers)
	defer destroy(&buffers)
	fb, err := framebuffer.init_ex(SIZE, SIZE, true)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	cam := camera.Camera {
		fov_y      = FOV,
		near_plane = NEAR,
		far_plane  = FAR,
	}
	tan := math.tan(FOV / 2)

	for has_floor in ([2]bool{true, false}) {
		// The wall faces the eye 5 ahead; the floor lies 1 below it.
		for y in 0 ..< SIZE {
			ndc_y := 1 - (f32(y) + 0.5) / SIZE * 2
			depth := f32(5)
			if has_floor && ndc_y * tan * depth < -1 {
				depth = -1 / (ndc_y * tan)
			}
			for x in 0 ..< SIZE {
				offset := NEAR * FAR / (FAR - NEAR)
				fb.depth[y * SIZE + x] = offset / depth - NEAR / (FAR - NEAR)
			}
		}
		for &value in fb.hdr {
			value = 1
		}
		ambient_occlusion(&fb, cam, &buffers, &workers, 0.8)

		// The rows where the floor meets the wall, and ones well clear of it.
		crease := int((1 + 1 / (5 * tan)) / 2 * SIZE)
		at :: proc(fb: framebuffer.Framebuffer, row: int) -> f32 {
			return fb.hdr[row * fb.width + fb.width / 2][0]
		}
		if has_floor {
			beside := min(at(fb, crease - 4), at(fb, crease + 4))
			testing.expectf(t, beside < 0.9, "crease keeps %v of its light", beside)
			testing.expectf(t, at(fb, SIZE / 4) > 0.99, "open wall: %v", at(fb, SIZE / 4))
			testing.expectf(t, at(fb, SIZE - 8) > 0.99, "open floor: %v", at(fb, SIZE - 8))
		} else {
			for row in ([3]int{SIZE / 4, crease, SIZE - 8}) {
				testing.expectf(t, at(fb, row) > 0.99, "flat wall row %d: %v", row, at(fb, row))
			}
		}
	}
}
