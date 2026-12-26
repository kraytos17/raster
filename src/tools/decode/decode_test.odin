package decode

import "core:os"
import "core:strings"
import "core:testing"
import "src:framebuffer"
import "src:term/cells"

// Out-of-range cursor positions land on the screen edges instead of producing
// cells that cannot be drawn.
@(test)
test_decoder_clamps_cursor_positions :: proc(t: ^testing.T) {
	screen := parse("\x1b[0;0H█\x1b[999999999;999999999H█")
	defer screen_destroy(&screen)
	testing.expect(t, [2]int{0, 0} in screen.cells)
	testing.expect(t, [2]int{MAX_SCREEN_AXIS - 1, MAX_SCREEN_AXIS - 1} in screen.cells)
	testing.expect_value(t, len(screen.cells), 2)
}

@(test)
test_decoder_keeps_the_colors_in_force :: proc(t: ^testing.T) {
	screen := parse("\x1b[38;2;1;2;3m\x1b[48;2;4;5;6m▀\x1b[0m▀\x1b[38;2;7;8;9m▄")
	defer screen_destroy(&screen)
	first := screen.cells[{0, 0}]
	testing.expect_value(t, first.fg, u32(0x010203))
	testing.expect_value(t, first.bg, u32(0x040506))
	third := screen.cells[{2, 0}]
	testing.expect_value(t, third.fg, u32(0x070809))
	testing.expect_value(t, third.bg, u32(0x040506))
}

@(test)
test_decoder_follows_newlines_and_clears :: proc(t: ^testing.T) {
	screen := parse("█████\x1b[2J\x1b[1;1H█\r\n █")
	defer screen_destroy(&screen)
	testing.expect_value(t, len(screen.cells), 3)
	testing.expect(t, [2]int{0, 0} in screen.cells)
	testing.expect(t, [2]int{0, 1} in screen.cells)
	testing.expect(t, [2]int{1, 1} in screen.cells)
	// Cleared cells still count towards the screen's size.
	testing.expect_value(t, [2]int{screen.cols, screen.rows}, [2]int{5, 2})
}

// Stray bytes, unfinished sequences and unknown glyphs draw nothing.
@(test)
test_decoder_skips_what_it_cannot_draw :: proc(t: ^testing.T) {
	for text in ([]string{"", "abc€", "\x1b", "\x1b[38;2;1;2", "\x1b]\x1b"}) {
		screen := parse(text)
		defer screen_destroy(&screen)
		testing.expectf(t, len(screen.cells) == 0, "%q drew %d cells", text, len(screen.cells))
	}
}

// Quadrant bits fill the matching quarter of the cell, at the scale asked for.
@(test)
test_screen_pixels_place_each_quadrant :: proc(t: ^testing.T) {
	Case :: struct {
		glyph: string,
		lit:   [4]bool, // top left, top right, bottom left, bottom right
	}
	cases := []Case {
		{"▘", {true, false, false, false}},
		{"▝", {false, true, false, false}},
		{"▖", {false, false, true, false}},
		{"▗", {false, false, false, true}},
		{"▚", {true, false, false, true}},
		{"▀", {true, true, false, false}},
	}
	SCALE :: 3
	for c in cases {
		text := strings.concatenate({"\x1b[38;2;0;0;1m", c.glyph}, context.temp_allocator)
		screen := parse(text)
		defer screen_destroy(&screen)
		pixels, width, height := screen_pixels(screen, SCALE)
		defer delete(pixels)
		testing.expect_value(t, [2]int{width, height}, [2]int{2 * SCALE, 4 * SCALE})
		wrong := 0
		for pixel, i in pixels {
			quarter := i / width / (2 * SCALE) * 2 + i % width / SCALE
			wrong += 1 if (pixel == 1) != c.lit[quarter] else 0
		}
		testing.expectf(t, wrong == 0, "%s: %d pixels wrong", c.glyph, wrong)
	}
}

@(test)
test_to_png_writes_an_image_or_fails :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "raster-decode-*", context.temp_allocator)
	testing.expect(t, err == nil, "temporary directory")
	defer os.remove_all(dir)
	input := strings.concatenate({dir, "/frame.ansi"}, context.temp_allocator)
	output := strings.concatenate({dir, "/frame.png"}, context.temp_allocator)

	testing.expect(t, !to_png(input, output, 1), "missing input")
	testing.expect(t, os.write_entire_file(input, "nocells") == nil, "written")
	testing.expect(t, !to_png(input, output, 1), "nothing to draw")
	testing.expect(t, os.write_entire_file(input, "\x1b[4096;4096H█") == nil, "written")
	testing.expect(t, !to_png(input, output, MAX_SCALE), "too large for one image")
	testing.expect(t, !os.exists(output), "no output on failure")

	testing.expect(t, os.write_entire_file(input, "█") == nil, "written")
	testing.expect(t, to_png(input, output, 2), "converts")
	png, read_err := os.read_entire_file(output, context.temp_allocator)
	testing.expect(t, read_err == nil && len(png) > 24, "png written")
	// Width and height in the header.
	testing.expect_value(t, [2]u8{png[19], png[23]}, [2]u8{4, 8})
}

// What the presenter encodes must decode to the source pixels, in every glyph
// mode. The frame has one framebuffer pixel per subpixel and two colors per
// cell, so the encoding is lossless.
@(test)
test_decoder_reads_presenter_output :: proc(t: ^testing.T) {
	for mode in cells.Mode {
		sub_w, sub_h := cells.sub_dims(mode)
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
		frame := framebuffer.Framebuffer {
			width  = width,
			height = height,
			color  = source,
		}

		pres := cells.init()
		defer cells.destroy(&pres)
		out := strings.builder_make()
		defer strings.builder_destroy(&out)
		// The presenter keeps the last terminal row free.
		cells.encode(&pres, &frame, cols, rows + 1, 2, mode, &out)

		screen := parse(strings.to_string(out))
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
