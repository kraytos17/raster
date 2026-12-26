package tiled

import "core:slice"
import "core:testing"
import "src:framebuffer"
import "src:texture"

// The capture equals a texture built from the clamped frame, also when the
// previous capture is reused and when the size changes.
@(test)
test_capture_frame_matches_a_fresh_texture :: proc(t: ^testing.T) {
	renderer: Renderer
	testing.expect(t, renderer_init(&renderer, 4), "renderer")
	defer renderer_destroy(&renderer)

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
					fb.hdr[i * 3], fb.hdr[i * 3 + 1], fb.hdr[i * 3 + 2] = value, value, value
					pixel = i % 3 == 0 ? 0xFFFFFFFF : i % 3 == 1 ? 0xFF000000 : 0xFF808080
				}
			}

			reference, reference_err := texture.init(size.x, size.y, want)
			testing.expect_value(t, reference_err, texture.Error.None)
			defer texture.destroy(&reference)

			got, ok := capture_frame(&renderer, &fb)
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
