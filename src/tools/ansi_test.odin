package main

import "core:strings"
import "core:testing"
import "src:memory"
import "src:presenter"

// Out-of-range cursor positions land on the screen edges instead of producing
// cells that cannot be drawn.
@(test)
test_decoder_clamps_cursor_positions :: proc(t: ^testing.T) {
	screen := parse_ansi("\x1b[0;0H█\x1b[999999999;999999999H█")
	defer screen_destroy(&screen)
	testing.expect(t, [2]int{0, 0} in screen.cells)
	testing.expect(t, [2]int{MAX_SCREEN_AXIS - 1, MAX_SCREEN_AXIS - 1} in screen.cells)
	testing.expect_value(t, len(screen.cells), 2)
}

// What the presenter encodes must decode to the source pixels, in every glyph
// mode. The frame has one framebuffer pixel per subpixel and two colors per
// cell, so the encoding is lossless.
@(test)
test_decoder_reads_presenter_output :: proc(t: ^testing.T) {
	for mode in presenter.Glyph_Mode {
		sub_w, sub_h := presenter.sub_dims(mode)
		// Square source pixels: a cell is SIZE wide and 2 * SIZE tall, and each
		// subpixel covers a solid box of it.
		cols, rows, SIZE :: 6, 3, 4
		width, height := cols * SIZE, rows * 2 * SIZE
		box_w, box_h := SIZE / sub_w, 2 * SIZE / sub_h
		source := make([]u32, width * height)
		defer delete(source)
		for &pixel, i in source {
			x, y := i % width / box_w, i / width / box_h
			// Differs between neighbouring subpixels in both directions.
			pixel = 0x00E0_4020 if (x + y / 2 + y) % 3 == 0 else 0x0010_80C0
		}
		frame := memory.Framebuffer {
			width  = width,
			height = height,
			color  = source,
		}

		pres := presenter.presenter_init()
		defer presenter.presenter_destroy(&pres)
		out := strings.builder_make()
		defer strings.builder_destroy(&out)
		// The presenter keeps the last terminal row free.
		presenter.encode_frame(&pres, &frame, cols, rows + 1, 2, mode, &out)

		screen := parse_ansi(strings.to_string(out))
		defer screen_destroy(&screen)
		testing.expectf(t, screen.cols == cols && screen.rows == rows, "%v: grid size", mode)

		pixels, out_w, out_h := screen_pixels(screen, 1)
		defer delete(pixels)
		wrong := 0
		for pixel, i in pixels {
			x := i % out_w * width / out_w
			y := i / out_w * height / out_h
			wrong += 1 if pixel != source[y * width + x] else 0
		}
		testing.expectf(t, wrong == 0, "%v: %d pixels differ", mode, wrong)
	}
}
