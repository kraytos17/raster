package tiled

import "core:slice"
import "core:testing"
import "src:framebuffer"

@(test)
test_bloom_spreads_bright_light_only :: proc(t: ^testing.T) {
	SIZE :: 64
	renderer: Renderer
	testing.expect(t, renderer_init(&renderer, 2), "renderer init")
	defer renderer_destroy(&renderer)
	fb, err := framebuffer.init_ex(SIZE, SIZE, true)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)

	// Nothing near white: not one bit changes.
	for &value, i in fb.hdr {
		value = f32(i % 50) / 100
	}
	before := slice.clone(fb.hdr)
	defer delete(before)
	bloom(&fb, &renderer)
	testing.expect(t, slice.equal(before, fb.hdr), "dim light bloomed")

	// A bright spot in the middle of black glows evenly to all sides.
	slice.zero(fb.hdr)
	for y in SIZE / 2 - 2 ..< SIZE / 2 + 2 {
		for x in SIZE / 2 - 2 ..< SIZE / 2 + 2 {
			i := (y * SIZE + x) * 3
			fb.hdr[i], fb.hdr[i + 1], fb.hdr[i + 2] = 20, 20, 20
		}
	}
	bloom(&fb, &renderer)
	at :: proc(fb: framebuffer.Framebuffer, x, y: int) -> f32 {
		return fb.hdr[(y * fb.width + x) * 3]
	}
	for d in ([]int{3, 6, 12}) {
		left, right := at(fb, SIZE / 2 - 1 - d, SIZE / 2), at(fb, SIZE / 2 + d, SIZE / 2)
		up, down := at(fb, SIZE / 2, SIZE / 2 - 1 - d), at(fb, SIZE / 2, SIZE / 2 + d)
		testing.expectf(t, left > 0.001, "no glow %d out: %v", d, left)
		for other in ([]f32{right, up, down}) {
			testing.expectf(t, abs(other - left) < 1e-4, "lopsided at %d: %v, %v", d, left, other)
		}
	}
}
