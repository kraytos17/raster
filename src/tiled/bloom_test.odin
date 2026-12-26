package tiled

import "core:math"
import "core:slice"
import "core:testing"
import "src:framebuffer"

@(private = "file")
set_block :: proc(fb: ^framebuffer.Framebuffer, x0, y0, side: int, value: f32) {
	for y in y0 ..< y0 + side {
		for x in x0 ..< x0 + side {
			i := (y * fb.width + x) * 3
			fb.hdr[i], fb.hdr[i + 1], fb.hdr[i + 2] = value, value, value
		}
	}
}

@(private = "file")
red_at :: proc(fb: framebuffer.Framebuffer, x, y: int) -> f32 {
	return fb.hdr[(y * fb.width + x) * 3]
}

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
	set_block(&fb, SIZE / 2 - 2, SIZE / 2 - 2, 4, 20)
	bloom(&fb, &renderer)
	for d in ([]int{3, 6, 12}) {
		left := red_at(fb, SIZE / 2 - 1 - d, SIZE / 2)
		right := red_at(fb, SIZE / 2 + d, SIZE / 2)
		up := red_at(fb, SIZE / 2, SIZE / 2 - 1 - d)
		down := red_at(fb, SIZE / 2, SIZE / 2 + d)
		testing.expectf(t, left > 0.001, "no glow %d out: %v", d, left)
		for other in ([]f32{right, up, down}) {
			testing.expectf(t, abs(other - left) < 1e-4, "lopsided at %d: %v, %v", d, left, other)
		}
	}
}

// The glow starts below white and grows with brightness, keeping the colour.
@(test)
test_bloom_threshold_eases_in_and_keeps_colour :: proc(t: ^testing.T) {
	renderer: Renderer
	testing.expect(t, renderer_init(&renderer, 2), "renderer init")
	defer renderer_destroy(&renderer)
	fb, err := framebuffer.init_ex(32, 32, true)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)

	added: [4]f32
	for level, i in ([4]f32{0.5, 0.9, 1.5, 8}) {
		slice.fill(fb.hdr, level)
		bloom(&fb, &renderer)
		added[i] = red_at(fb, 16, 16) - level
	}
	testing.expect_value(t, added[0], f32(0))
	testing.expectf(t, added[1] > 0 && added[1] < added[2] && added[2] < added[3], "%v", added)

	for i in 0 ..< 32 * 32 {
		fb.hdr[i * 3], fb.hdr[i * 3 + 1], fb.hdr[i * 3 + 2] = 4, 2, 0
	}
	bloom(&fb, &renderer)
	color := fb.hdr[(16 * 32 + 16) * 3:][:3]
	testing.expectf(t, color[0] > 4 && color[1] > 2 && color[2] == 0, "tinted: %v", color)
	testing.expectf(t, abs((color[0] - 4) - 2 * (color[1] - 2)) < 1e-3, "hue moved: %v", color)
}

// Infinite and NaN pixels do not spread beyond themselves, at odd frame sizes too.
@(test)
test_bloom_contains_non_finite_pixels :: proc(t: ^testing.T) {
	renderer: Renderer
	testing.expect(t, renderer_init(&renderer, 2), "renderer init")
	defer renderer_destroy(&renderer)
	for value in ([]f32{math.inf_f32(1), math.nan_f32()}) {
		fb, err := framebuffer.init_ex(33, 17, true)
		testing.expect_value(t, err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		set_block(&fb, 32, 16, 1, value)
		set_block(&fb, 0, 0, 1, 20)
		bloom(&fb, &renderer)
		for channel, i in fb.hdr[:len(fb.hdr) - 3] {
			testing.expectf(
				t,
				!math.is_nan(channel) && !math.is_inf(channel),
				"%v spread to channel %d",
				value,
				i,
			)
		}
		testing.expectf(t, red_at(fb, 4, 0) > 0, "the finite spot still glows")
	}
}
