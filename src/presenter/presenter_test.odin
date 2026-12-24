package presenter

import "core:fmt"
import "core:strings"
import "core:testing"
import "src:memory"
import "src:memory/texture"

@(private = "file")
encode_to_string :: proc(
	p: ^Presenter,
	fb: ^memory.Framebuffer,
	cols, rows: int,
	cell_aspect: f32,
	mode: Glyph_Mode = .Quadrant,
) -> string {
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	encode_frame(p, fb, cols, rows, cell_aspect, mode, &builder)
	return strings.clone(strings.to_string(builder))
}

@(private = "file")
make_test_fb :: proc(t: ^testing.T, width, height: int) -> memory.Framebuffer {
	fb, err := memory.framebuffer_init(width, height)
	testing.expect_value(t, err, memory.Framebuffer_Error.None)
	return fb
}

@(test)
test_encode_frame_exact_halfblock_output :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 4, 2)
	defer memory.framebuffer_destroy(&fb)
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

	p := presenter_init()
	defer presenter_destroy(&p)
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
	defer memory.framebuffer_destroy(&fb)
	copy(fb.color, []u32{0xFFFF0000, 0xFF0000FF, 0xFF0000FF, 0xFFFF0000})

	p := presenter_init()
	defer presenter_destroy(&p)
	encoded := encode_to_string(&p, &fb, 1, 2, 1)
	defer delete(encoded)
	// Square cells: one cell holds the 2x2 block. Top-right/bottom-left are
	// blue, so the foreground mask is the anti-diagonal glyph.
	testing.expect_value(t, encoded, "\x1b[1;1H\x1b[38;2;0;0;255m\x1b[48;2;255;0;0m▞")
}

@(test)
test_encode_frame_half_mode_never_uses_quadrants :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 2, 2)
	defer memory.framebuffer_destroy(&fb)
	copy(fb.color, []u32{0xFFFF0000, 0xFF0000FF, 0xFF0000FF, 0xFFFF0000})

	p := presenter_init()
	defer presenter_destroy(&p)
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
	defer memory.framebuffer_destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFF000000
	}
	// Top-left 2x2 source block: red/blue columns, averaged as one subpixel.
	fb.color[0] = 0xFFFF0000
	fb.color[1] = 0xFF0000FF
	fb.color[4] = 0xFFFF0000
	fb.color[5] = 0xFF0000FF

	p := presenter_init()
	defer presenter_destroy(&p)
	encoded := encode_to_string(&p, &fb, 1, 2, 1)
	defer delete(encoded)

	mixed := texture.quantize_channel(texture.linear_to_srgb(0.5) * 255)
	expected := fmt.tprintf("\x1b[1;1H\x1b[38;2;%d;0;%dm\x1b[48;2;0;0;0m▘", mixed, mixed)
	testing.expect_value(t, encoded, expected)
	// Gamma-correct mixing is brighter than the naive sRGB average (127).
	testing.expect(t, mixed > 127, "linear-light mix exceeds naive average")
}

@(test)
test_encode_frame_letterboxes_wide_framebuffer :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 8, 2)
	defer memory.framebuffer_destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFFFFFFFF
	}
	fb.color[0] = 0xFFFF0000 // corner pixel doubles as the bar color

	p := presenter_init()
	defer presenter_destroy(&p)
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
	defer memory.framebuffer_destroy(&fb)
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

	p := presenter_init()
	defer presenter_destroy(&p)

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
	defer memory.framebuffer_destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFF336699
	}

	p := presenter_init()
	defer presenter_destroy(&p)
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
	width, height := presenter_render_size(100, 41, 2)
	testing.expect_value(t, width, 400)
	testing.expect_value(t, height, 320)

	big_w, big_h := presenter_render_size(400, 101, 2)
	testing.expect(
		t,
		big_w * big_h <= MAX_RENDER_PIXELS + MAX_RENDER_PIXELS / 20,
		"pixel cap respected",
	)
	ratio := f32(big_w) / f32(big_h)
	testing.expect(t, ratio > 1.97 && ratio < 2.03, "aspect preserved under cap")

	tiny_w, tiny_h := presenter_render_size(1, 1, 2)
	testing.expect(t, tiny_w >= 32 && tiny_h >= 24, "minimum size enforced")
}

@(test)
test_encode_frame_reduced_size_keeps_layout :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 400, 320)
	defer memory.framebuffer_destroy(&fb)
	for &pixel in fb.color {
		pixel = 0xFF336699
	}

	view := memory.framebuffer_view(&fb, 200, 160)
	for mode in Glyph_Mode {
		full, reduced := presenter_init(), presenter_init()
		defer presenter_destroy(&full)
		defer presenter_destroy(&reduced)
		full_builder, reduced_builder := strings.builder_make(), strings.builder_make()
		defer strings.builder_destroy(&full_builder)
		defer strings.builder_destroy(&reduced_builder)
		encode_frame(&full, &fb, 100, 41, 2, mode, &full_builder)
		encode_frame(&reduced, &view, 100, 41, 2, mode, &reduced_builder, nil, 400, 320)
		testing.expect(t, strings.builder_len(full_builder) > 0, "frame encoded")
		testing.expectf(
			t,
			strings.to_string(full_builder) == strings.to_string(reduced_builder),
			"%v layout differs",
			mode,
		)
	}
}

@(test)
test_encode_frame_braille_full_block :: proc(t: ^testing.T) {
	fb := make_test_fb(t, 2, 4)
	defer memory.framebuffer_destroy(&fb)
	for index in 0 ..< len(fb.color) {
		fb.color[index] = 0xFFFF0000
	}

	p := presenter_init()
	defer presenter_destroy(&p)
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	encode_frame(&p, &fb, 1, 2, 2, .Braille, &builder)
	encoded := strings.to_string(builder)
	// Single effective cell, all subpixels red: full braille block.
	testing.expect(t, strings.contains(encoded, "⣿"), "full braille glyph emitted")
	testing.expect(t, strings.contains(encoded, "\x1b[38;2;255;0;0m"), "red fg emitted")
}
