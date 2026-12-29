package post

import "core:slice"
import "core:testing"
import "src:executor"
import "src:framebuffer"

@(private = "file")
noise :: proc(pixels: []u32, seed: u32) {
	state := seed
	for &pixel in pixels {
		state = state * 1664525 + 1013904223
		pixel = state | 0xFF000000
	}
}

// The threaded presentation steps equal their one-pass forms, including a last
// band that is cut short, and reuse their buffers across sizes.
@(test)
test_threaded_presentation_matches_one_pass :: proc(t: ^testing.T) {
	workers: executor.Executor
	testing.expect(t, executor.init(&workers, 4), "workers")
	defer executor.destroy(&workers)
	buffers: Buffers
	init(&buffers)
	defer destroy(&buffers)
	acc: framebuffer.Accumulator
	want_acc: framebuffer.Accumulator
	defer framebuffer.accumulator_destroy(&acc)
	defer framebuffer.accumulator_destroy(&want_acc)

	for size in ([][2]int{{40, 70}, {32, 24}, {2, 2}}) {
		fb, err := framebuffer.init_ex(size.x, size.y, true)
		testing.expect_value(t, err, framebuffer.Error.None)
		defer framebuffer.destroy(&fb)
		for &value, i in fb.hdr {
			value = f32(i % 97) / 40
		}
		count := size.x * size.y
		want := make([]u32, count)
		defer delete(want)

		framebuffer.tonemap_rows(&fb, 0, size.y)
		copy(want, fb.color)
		slice.zero(fb.color)
		tonemap(&fb, &workers)
		testing.expectf(t, slice.equal(fb.color, want), "%v: tonemap", size)

		half := make([]u32, count / 4)
		defer delete(half)
		want_half := make([]u32, count / 4)
		defer delete(want_half)
		framebuffer.supersample_rows(&fb, want_half, 0, size.y / 2)
		supersample(&fb, half, &workers)
		testing.expectf(t, slice.equal(half, want_half), "%v: supersample", size)

		noise(fb.color, 7)
		original := slice.clone(fb.color)
		defer delete(original)
		lumas := make([]u8, framebuffer.luma_strip_length(size.x, size.y))
		defer delete(lumas)
		framebuffer.antialias_rows(&fb, lumas, want, 0, size.y)
		pixels, ok := antialias(&fb, &buffers, &workers)
		testing.expect(t, ok, "filter runs")
		testing.expectf(t, slice.equal(pixels, want), "%v: antialias", size)
		testing.expectf(t, slice.equal(fb.color, original), "%v: source changed", size)

		testing.expect_value(t, framebuffer.accumulator_fit(&acc, size.x, size.y), nil)
		testing.expect_value(t, framebuffer.accumulator_fit(&want_acc, size.x, size.y), nil)
		for seed in ([]u32{1, 2, 3}) {
			noise(fb.color, seed)
			copy(want, fb.color)
			framebuffer.accumulate_rows(&want_acc, want, 0, size.y)
			want_acc.count += 1
			accumulate(&acc, fb.color, &workers)
			testing.expectf(t, slice.equal(fb.color, want), "%v: accumulate %d", size, seed)
		}
		testing.expect_value(t, acc.count, 3)
	}
}
