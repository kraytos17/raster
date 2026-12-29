package post

import "core:slice"
import "core:testing"
import "src:executor"
import "src:framebuffer"
import "src:texture"

// The capture equals a texture built from the clamped frame, also when the
// previous capture is reused and when the size changes.
@(test)
test_capture_frame_matches_a_fresh_texture :: proc(t: ^testing.T) {
	workers: executor.Executor
	testing.expect(t, executor.init(&workers, 4), "workers")
	defer executor.destroy(&workers)
	buffers: Buffers
	init(&buffers)
	defer destroy(&buffers)

	sizes := [][2]int{{1, 1}, {37, 23}, {37, 23}, {200, 131}}
	for size, round in sizes {
		for hdr in ([]bool{false, true}) {
			fb, err := framebuffer.init_ex(size.x, size.y, hdr)
			testing.expect_value(t, err, framebuffer.Error.None)
			defer framebuffer.destroy(&fb)
			want := make([]u32, size.x * size.y)
			defer delete(want)
			for &pixel, i in want {
				pixel = 0xFF000000 | u32((i + round) * 7919) & 0xFFFFFF
				fb.color[i] = pixel
				if hdr {
					// Out of range values clamp to black and white.
					value := i % 3 == 0 ? f32(7) : i % 3 == 1 ? -1 : 0.5
					fb.hdr[i] = {value, 0.25, 2}
					pixel = i % 3 == 0 ? 0xFFFF40FF : i % 3 == 1 ? 0xFF0040FF : 0xFF8040FF
				}
			}

			reference, reference_err := texture.init(size.x, size.y, want)
			testing.expect_value(t, reference_err, texture.Error.None)
			defer texture.destroy(&reference)

			got, ok := capture_frame(&fb, &buffers, &workers)
			testing.expect(t, ok, "captured")
			if !testing.expect_value(t, len(got.levels), len(reference.levels)) {
				continue
			}
			for level, i in reference.levels {
				testing.expectf(
					t,
					slice.equal(got.levels[i].texels, level.texels),
					"%v hdr=%v level %d",
					size,
					hdr,
					i,
				)
			}
		}
	}
}
