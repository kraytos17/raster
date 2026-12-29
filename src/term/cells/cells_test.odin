package cells

import "core:fmt"
import "core:strings"
import "core:testing"
import "src:color"
import executors "src:executor"
import "src:framebuffer"

@(private = "file")
encode_to_string :: proc(
	p: ^State,
	fb: ^framebuffer.Framebuffer,
	cols, rows: int,
	cell_aspect: f32,
	mode: Mode = .Quadrant,
) -> string {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	encode(p, fb, cols, rows, cell_aspect, mode, &builder)
	return strings.clone(strings.to_string(builder))
}

@(private = "file")
make_test_fb :: proc(t: ^testing.T, width, height: int) -> framebuffer.Framebuffer {
	fb, err := framebuffer.init(width, height)
	testing.expect_value(t, err, framebuffer.Error.None)
	return fb
}

@(test)
test_encode_frame_exact_halfblock_output :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 4, 2)
	defer framebuffer.destroy(&fb)
	copy(
		fb.color,
		[]u32 {
			0xFFFF0000,
			0xFF00FF00,
			0xFF0000FF,
			0xFFFFFFFF,
			0xFF000000,
			0xFFFFFFFF,
			0xFF000000,
			0xFFFFFFFF,
		},
	)

	p := init()
	defer destroy(&p)
	encoded := encode_to_string(&p, &fb, 4, 2, 2)
	defer delete(encoded)
	// Each framebuffer pixel spans two horizontal subpixels, so cells are
	// top/bottom splits (upper half block); the last cell is uniform white
	// and emits only a background color plus a space.
	expected :=
		"\x1b[1;1H\x1b[38;2;255;0;0m\x1b[48;2;0;0;0m▀" +
		"\x1b[38;2;0;255;0m\x1b[48;2;255;255;255m▀" +
		"\x1b[38;2;0;0;255m\x1b[48;2;0;0;0m▀" +
		"\x1b[48;2;255;255;255m "
	testing.expect_value(t, encoded, expected)
}

@(test)
test_encode_frame_selects_diagonal_quadrant :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 2, 2)
	defer framebuffer.destroy(&fb)
	copy(fb.color, []u32{0xFFFF0000, 0xFF0000FF, 0xFF0000FF, 0xFFFF0000})

	p := init()
	defer destroy(&p)
	encoded := encode_to_string(&p, &fb, 1, 2, 1)
	defer delete(encoded)
	// Square cells: one cell holds the 2x2 block. Top-right/bottom-left are
	// blue, so the foreground mask is the anti-diagonal glyph.
	testing.expect_value(t, encoded, "\x1b[1;1H\x1b[38;2;0;0;255m\x1b[48;2;255;0;0m▞")
}

@(test)
test_encode_frame_half_mode_never_uses_quadrants :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 2, 2)
	defer framebuffer.destroy(&fb)
	copy(fb.color, []u32{0xFFFF0000, 0xFF0000FF, 0xFF0000FF, 0xFFFF0000})

	p := init()
	defer destroy(&p)
	encoded := encode_to_string(&p, &fb, 1, 2, 1, .Half)
	defer delete(encoded)
	// The diagonal image that selects ▞ in quadrant mode averages to the
	// same color in both rows under half-block splitting, so it collapses
	// to a uniform cell (space with background only).
	testing.expect(t, !strings.contains(encoded, "▞"), "no diagonal glyph")
	testing.expect(t, strings.has_suffix(encoded, " "), "uniform space cell")
}

@(test)
test_encode_frame_averages_in_linear_light :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 4, 4)
	defer framebuffer.destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFF000000
	}
	// Top-left 2x2 source block: red/blue columns, averaged as one subpixel.
	fb.color[0] = 0xFFFF0000
	fb.color[1] = 0xFF0000FF
	fb.color[4] = 0xFFFF0000
	fb.color[5] = 0xFF0000FF

	p := init()
	defer destroy(&p)
	encoded := encode_to_string(&p, &fb, 1, 2, 1)
	defer delete(encoded)

	mixed := color.quantize(color.from_linear(0.5) * 255)
	expected := fmt.tprintf("\x1b[1;1H\x1b[38;2;%d;0;%dm\x1b[48;2;0;0;0m▘", mixed, mixed)
	testing.expect_value(t, encoded, expected)
	// Gamma-correct mixing is brighter than the naive sRGB average (127).
	testing.expect(t, mixed > 127, "linear-light mix exceeds naive average")
}

@(test)
test_encode_frame_letterboxes_wide_framebuffer :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 8, 2)
	defer framebuffer.destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFFFFFFFF
	}
	fb.color[0] = 0xFFFF0000 // corner pixel doubles as the bar color

	p := init()
	defer destroy(&p)
	encoded := encode_to_string(&p, &fb, 4, 5, 2)
	defer delete(encoded)
	// A 4:1 image in a square-ish grid occupies one subpixel row; the
	// remaining rows are bars filled with the corner color.
	testing.expect(t, strings.contains(encoded, "\x1b[48;2;255;0;0m"), "bar color emitted")
	testing.expect(t, strings.contains(encoded, "▀"), "split cell on the image edge")
	testing.expect(t, strings.contains(encoded, "\x1b[2;1H"), "second row starts with cursor move")
}

@(test)
test_encode_frame_diff_and_resize :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 4, 2)
	defer framebuffer.destroy(&fb)
	copy(
		fb.color,
		[]u32 {
			0xFFFF0000,
			0xFF00FF00,
			0xFF0000FF,
			0xFFFFFFFF,
			0xFF000000,
			0xFFFFFFFF,
			0xFF000000,
			0xFFFFFFFF,
		},
	)

	p := init()
	defer destroy(&p)

	first := encode_to_string(&p, &fb, 4, 2, 2)
	defer delete(first)
	testing.expect(t, len(first) > 0, "first frame emits cells")

	second := encode_to_string(&p, &fb, 4, 2, 2)
	defer delete(second)
	testing.expect_value(t, second, "")

	fb.color[1] = 0xFFFF00FF
	third := encode_to_string(&p, &fb, 4, 2, 2)
	defer delete(third)
	testing.expect(t, strings.contains(third, "\x1b[1;2H"), "single changed cell move")
	testing.expect(t, strings.contains(third, "\x1b[38;2;255;0;255m"), "changed color emitted")
	testing.expect(t, !strings.contains(third, "\x1b[1;1H"), "unchanged cells skipped")
	testing.expect(t, !strings.contains(third, "\x1b[1;3H"), "unchanged cells skipped")

	resized := encode_to_string(&p, &fb, 2, 2, 2)
	defer delete(resized)
	testing.expect(t, strings.has_prefix(resized, "\x1b[1;1H"), "resize redraws from the origin")
}

@(test)
test_encode_frame_reserves_bottom_row :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 4, 2)
	defer framebuffer.destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFF336699
	}

	p := init()
	defer destroy(&p)
	encoded := encode_to_string(&p, &fb, 4, 3, 2)
	defer delete(encoded)
	testing.expect(t, strings.contains(encoded, "\x1b[1;1H"), "row 1 written")
	testing.expect(t, strings.contains(encoded, "\x1b[2;1H"), "row 2 written")
	testing.expect(
		t,
		!strings.contains(encoded, "\x1b[3;"),
		"no cell written to reserved bottom row",
	)
}

@(test)
test_presenter_render_size_fills_grid_and_caps_pixels :: proc(t: ^testing.T) {
	width, height := render_size(100, 41, 2)
	testing.expect_value(t, width, 400)
	testing.expect_value(t, height, 320)

	big_w, big_h := render_size(400, 101, 2)
	testing.expect(
		t,
		big_w * big_h <= MAX_RENDER_PIXELS + MAX_RENDER_PIXELS / 20,
		"pixel cap respected",
	)
	ratio := f32(big_w) / f32(big_h)
	testing.expect(t, ratio > 1.97 && ratio < 2.03, "aspect preserved under cap")

	tiny_w, tiny_h := render_size(1, 1, 2)
	testing.expect(t, tiny_w >= 32 && tiny_h >= 24, "minimum size enforced")
}

// A reduced frame is laid out by the full size, not its own rounded one.
@(test)
test_encode_reduced_frame_keeps_the_full_size_layout :: proc(t: ^testing.T) {
	full := make_test_fb(t, 400, 100)
	defer framebuffer.destroy(&full)
	for &pixel in full.color {
		pixel = 0xFF336699
	}
	full.color[0] = 0xFFFF0000 // the bar color
	// 200x52 is not quite 4:1.
	view := framebuffer.view(&full, 200, 52)

	p, reduced := init(), init()
	defer destroy(&p)
	defer destroy(&reduced)
	a, b := strings.builder_make(), strings.builder_make()
	defer strings.builder_destroy(&a)
	defer strings.builder_destroy(&b)
	encode(&p, &full, 100, 41, 2, .Half, &a)
	encode(&reduced, &view, 100, 41, 2, .Half, &b, nil, 400, 100)

	// Every cell but the one holding the odd corner pixel agrees.
	differing := 0
	for i in 0 ..< 100 * 40 {
		differing += 1 if p.cells[i] != reduced.cells[i] else 0
	}
	testing.expectf(t, differing <= 1, "%d cells differ", differing)
}

// Each subpixel position maps to its own glyph: quadrants and braille dots.
@(test)
test_encode_maps_each_subpixel_to_its_glyph_position :: proc(t: ^testing.T) {
	Case :: struct {
		mode:          Mode,
		width, height: int,
		lit:           []int,
		glyph:         string,
		fg, bg:        int, // gray levels
	}
	cases := []Case {
		{.Quadrant, 2, 2, {0}, "▘", 255, 0},
		{.Quadrant, 2, 2, {1}, "▝", 255, 0},
		{.Quadrant, 2, 2, {2}, "▖", 255, 0},
		// Bottom right is always background.
		{.Quadrant, 2, 2, {3}, "▛", 0, 255},
		{.Quadrant, 2, 2, {0, 1}, "▀", 255, 0},
		{.Quadrant, 2, 2, {0, 2}, "▌", 255, 0},
		{.Quadrant, 2, 2, {1, 2}, "▞", 255, 0},
		{.Half, 2, 2, {0, 1}, "▀", 255, 0},
		{.Braille, 2, 4, {0}, "⠁", 255, 0},
		{.Braille, 2, 4, {1}, "⠈", 255, 0},
		{.Braille, 2, 4, {2}, "⠂", 255, 0},
		{.Braille, 2, 4, {3}, "⠐", 255, 0},
		{.Braille, 2, 4, {4}, "⠄", 255, 0},
		{.Braille, 2, 4, {5}, "⠠", 255, 0},
		{.Braille, 2, 4, {6}, "⡀", 255, 0},
		{.Braille, 2, 4, {7}, "⢀", 255, 0},
	}
	for c in cases {
		fb := make_test_fb(t, c.width, c.height)
		defer framebuffer.destroy(&fb)
		for &pixel in fb.color {
			pixel = 0xFF000000
		}
		for i in c.lit {
			fb.color[i] = 0xFFFFFFFF
		}

		p := init()
		defer destroy(&p)
		// One cell, its subpixels one to a pixel: square for blocks, 1:2 braille.
		aspect := f32(2 if c.mode == .Braille else 1)
		encoded := encode_to_string(&p, &fb, 1, 2, aspect, c.mode)
		defer delete(encoded)
		want := fmt.tprintf(
			"\x1b[1;1H\x1b[38;2;%d;%d;%dm\x1b[48;2;%d;%d;%dm%s",
			c.fg,
			c.fg,
			c.fg,
			c.bg,
			c.bg,
			c.bg,
			c.glyph,
		)
		testing.expectf(t, encoded == want, "%v %v: got %q", c.mode, c.lit, encoded)
	}
}

@(test)
test_reset_redraws_every_cell :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 4, 4)
	defer framebuffer.destroy(&fb)
	for &pixel, i in fb.color {
		pixel = 0xFF000000 | u32(i) * 0x0F0F0F
	}

	p := init()
	defer destroy(&p)
	first := encode_to_string(&p, &fb, 2, 3, 2)
	defer delete(first)
	reset(&p)
	again := encode_to_string(&p, &fb, 2, 3, 2)
	defer delete(again)
	testing.expect(t, len(first) > 0, "cells written")
	testing.expect_value(t, again, first)
}

@(test)
test_fit_centers_the_image_and_keeps_its_aspect :: proc(t: ^testing.T) {
	Case :: struct {
		fb_w, fb_h, cols, rows: int,
		want:                   [4]int, // origin x, y, used w, h in cells
	}
	cases := []Case {
		{400, 100, 100, 41, {0, 13, 100, 13}},
		{100, 400, 100, 41, {40, 0, 20, 40}},
		// Too thin to fill a cell still shows one.
		{1000, 1, 10, 11, {0, 4, 10, 1}},
		// A one-row terminal has no row to give up.
		{2, 1, 1, 1, {0, 0, 1, 1}},
		{2, 1, 0, 0, {0, 0, 1, 1}},
	}
	for c in cases {
		rect := fit(c.fb_w, c.fb_h, c.cols, c.rows, 2, 1, 1)
		got := [4]int{rect.x, rect.y, rect.w, rect.h}
		testing.expectf(t, got == c.want, "%v: got %v", c, got)
	}
}

@(test)
test_unknown_cell_aspect_is_taken_as_two :: proc(t: ^testing.T) {
	for aspect in ([]f32{0, -1}) {
		w, h := render_size(100, 41, aspect)
		testing.expect_value(t, [2]int{w, h}, [2]int{400, 320})
		rect2 := fit(400, 100, 100, 41, aspect, 1, 1)
		testing.expect_value(t, [4]int{rect2.x, rect2.y, rect2.w, rect2.h}, [4]int{0, 13, 100, 13})
	}
}

@(test)
test_encode_empty_framebuffer_writes_nothing :: proc(t: ^testing.T) {
	p := init()
	defer destroy(&p)
	empty: framebuffer.Framebuffer
	encoded := encode_to_string(&p, &empty, 10, 5, 2)
	defer delete(encoded)
	testing.expect_value(t, encoded, "")
}

@(test)
test_encode_on_an_executor_matches_serial :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 331, 197)
	defer framebuffer.destroy(&fb)
	for &pixel, i in fb.color {
		pixel = 0xFF000000 | u32(i) * 2654435761 >> 8
	}

	executor: executors.Executor
	testing.expect(t, executors.init(&executor, 4), "executor")
	defer executors.destroy(&executor)
	for mode in Mode {
		serial, threaded := init(), init()
		defer destroy(&serial)
		defer destroy(&threaded)
		a, b := strings.builder_make(), strings.builder_make()
		defer strings.builder_destroy(&a)
		defer strings.builder_destroy(&b)
		encode(&serial, &fb, 90, 31, 2, mode, &a)
		encode(&threaded, &fb, 90, 31, 2, mode, &b, &executor)
		testing.expectf(t, strings.to_string(a) == strings.to_string(b), "%v differs", mode)
	}
}

// Grids wider than three digits still address every column.
@(test)
test_encode_addresses_columns_beyond_999 :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 2004, 2)
	defer framebuffer.destroy(&fb)
	p := init()
	defer destroy(&p)
	first := encode_to_string(&p, &fb, 1002, 2, 2)
	defer delete(first)

	fb.color[2003] = 0xFFFFFFFF
	changed := encode_to_string(&p, &fb, 1002, 2, 2)
	defer delete(changed)
	testing.expectf(t, strings.has_prefix(changed, "\x1b[1;1002H"), "got %q", changed)
}

@(test)
test_encode_frame_braille_full_block :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 2, 4)
	defer framebuffer.destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFFFF0000
	}

	p := init()
	defer destroy(&p)
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	encode(&p, &fb, 1, 2, 2, .Braille, &builder)
	encoded := strings.to_string(builder)
	// Single effective cell, all subpixels red: full braille block.
	testing.expect(t, strings.contains(encoded, "⣿"), "full braille glyph emitted")
	testing.expect(t, strings.contains(encoded, "\x1b[38;2;255;0;0m"), "red fg emitted")
}
